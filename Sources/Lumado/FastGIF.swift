import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Foundation

/// Zero-dependency native Swift + AVFoundation/VideoToolbox parallel GIF89a encoder.
///
/// Designed as a drop-in fast path for `RecordEncoder.finish` when `options.gif == true`.
/// Any ineligible input (e.g. downscale needed, non-identity video transform, >100 MP,
/// >50 fps, HDR/BT.2020/>8-bit color format, or decode failure) returns `.fallback` so
/// `RecordEncoder` transparently uses FFmpeg.
enum FastGIF {
    enum Outcome: Equatable {
        case encoded
        case fallback(String)
    }

    /// Maximum pixel count per frame allowed on the native fast path (100 MP).
    static let maxPixelCount: Int64 = 100_000_000

    /// Maximum number of parallel frame workers.
    static let defaultWorkerCap = 12

    /// Encode one or more video segments into an animated GIF89a file.
    ///
    /// - Parameters:
    ///   - parts: Ordered MP4/MOV segment URLs to stitch in-memory via `AVMutableComposition`.
    ///   - outputURL: Final destination `.gif` URL (written atomically via a sibling temp file).
    ///   - options: Recording options (`fps` and `width` govern sampling and eligibility).
    ///   - maxDuration: Hard clip duration cap (defaults to `RecordOptions.gifLimit` = 60s).
    ///   - maxWorkers: Optional cap on worker parallelism (defaults to `min(activeProcessorCount, 12)`).
    ///   - isCancelled: Thread-safe cancellation predicate checked between stages and batches.
    /// - Returns: `.encoded` on success, or `.fallback(reason)` when FFmpeg should handle the clip.
    /// - Throws: `CancellationError` when cancelled.
    static func encode(
        parts: [URL],
        outputURL: URL,
        options: RecordOptions,
        maxDuration: TimeInterval = RecordOptions.gifLimit,
        maxWorkers: Int? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) async throws -> Outcome {
        guard !parts.isEmpty else { return .fallback("No input segments") }
        guard maxDuration.isFinite, maxDuration > 0 else {
            return .fallback("Invalid GIF timing options")
        }
        guard options.fps > 0, options.fps <= 50 else {
            return .fallback("GIF frame rate \(options.fps) fps outside native 1...50 fps range (2 cs min frame delay)")
        }
        if isCancelled() { throw CancellationError() }

        // 1. Build an in-memory composition across all readable segments (zero disk concat copy).
        let prep: CompositionInfo
        switch try await buildComposition(parts: parts, options: options, maxDuration: maxDuration, isCancelled: isCancelled) {
        case .ready(let info):
            prep = info
        case .fallback(let reason):
            return .fallback(reason)
        }
        if isCancelled() { throw CancellationError() }

        let workers = min(max(1, maxWorkers ?? ProcessInfo.processInfo.activeProcessorCount), defaultWorkerCap)

        // 2. Build a 255-color global palette (+ index 255 reserved for transparency)
        //    and a parallel 32 KB RGB555 -> palette index lookup table.
        let palette: GlobalPalette
        do {
            palette = try await buildGlobalPalette(
                info: prep,
                fps: options.fps,
                workers: workers,
                isCancelled: isCancelled
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .fallback("Palette generation failed: \(error.localizedDescription)")
        }
        if isCancelled() { throw CancellationError() }

        // 3. Stream hardware-decoded NV12 frames overlapped with parallel workers
        //    (NV12 -> Bayer dithered palette index -> dirty-rect diff -> parallel LZW)
        //    and write atomically to a temp sibling file before moving into place.
        let tempURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(outputURL.lastPathComponent).fastgif-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            let outcome = try streamAndEncodeGIF(
                info: prep,
                palette: palette,
                fps: options.fps,
                workers: workers,
                tempURL: tempURL,
                isCancelled: isCancelled
            )
            switch outcome {
            case .fallback(let reason):
                return .fallback(reason)
            case .encoded:
                break
            }
            if isCancelled() { throw CancellationError() }
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: outputURL)
            return .encoded
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: outputURL)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            return .fallback("Native GIF encoding failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Composition & Eligibility

    private struct SegmentInfo {
        let asset: AVURLAsset
        let startTime: Double
        let duration: Double
    }

    private struct CompositionInfo {
        let composition: AVMutableComposition
        let videoTrack: AVMutableCompositionTrack
        let segments: [SegmentInfo]
        let width: Int
        let height: Int
        let effectiveDuration: Double
        let defaultColorMatrix: YCbCrMatrix
        let preferFullRange: Bool
    }

    private enum CompositionResult {
        case ready(CompositionInfo)
        case fallback(String)
    }

    private static func buildComposition(
        parts: [URL],
        options: RecordOptions,
        maxDuration: TimeInterval,
        isCancelled: @Sendable () -> Bool
    ) async throws -> CompositionResult {
        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return .fallback("Unable to create composition track")
        }

        let limitTime = CMTime(seconds: maxDuration, preferredTimescale: 600)
        var cursor = CMTime.zero
        var segments: [SegmentInfo] = []
        segments.reserveCapacity(parts.count)
        var expectedWidth = 0
        var expectedHeight = 0
        var detectedMatrix: YCbCrMatrix?
        var preferFullRange = false

        for url in parts {
            if isCancelled() { throw CancellationError() }
            if CMTimeCompare(cursor, limitTime) >= 0 { break }

            let asset = AVURLAsset(url: url)
            let playable: Bool
            let videoTracks: [AVAssetTrack]
            do {
                playable = try await asset.load(.isPlayable)
                videoTracks = try await asset.loadTracks(withMediaType: .video)
            } catch {
                return .fallback("Unreadable input segment: \(error.localizedDescription)")
            }
            guard playable, let sourceTrack = videoTracks.first else {
                return .fallback("Segment has no playable video track")
            }

            let naturalSize: CGSize
            let transform: CGAffineTransform
            let timeRange: CMTimeRange
            let formats: [CMFormatDescription]
            do {
                (naturalSize, transform, timeRange, formats) = try await sourceTrack.load(
                    .naturalSize, .preferredTransform, .timeRange, .formatDescriptions
                )
            } catch {
                return .fallback("Failed to inspect video track: \(error.localizedDescription)")
            }

            guard isIdentityTransform(transform) else {
                return .fallback("Non-identity video transform requires FFmpeg")
            }

            let w = Int(naturalSize.width.rounded())
            let h = Int(naturalSize.height.rounded())
            guard w > 0, h > 0, w <= 65535, h <= 65535 else {
                return .fallback("Invalid video dimensions \(w)x\(h)")
            }
            guard Int64(w) * Int64(h) <= maxPixelCount else {
                return .fallback("Frame exceeds 100 MP fast-path limit")
            }
            if options.width > 0 && w > options.width {
                return .fallback("Source width \(w) exceeds target width \(options.width); downscale via FFmpeg")
            }

            for format in formats {
                switch colorFormatEligibility(formatDescription: format) {
                case .eligible(let matrix, let fullRange):
                    if expectedWidth == 0 {
                        if detectedMatrix == nil { detectedMatrix = matrix }
                        if fullRange { preferFullRange = true }
                    }
                case .fallback(let reason):
                    return .fallback(reason)
                }
            }

            if expectedWidth == 0 {
                expectedWidth = w
                expectedHeight = h
            } else if w != expectedWidth || h != expectedHeight {
                return .fallback("Mismatched segment dimensions")
            }

            let segmentDuration = timeRange.duration
            guard segmentDuration.isValid, segmentDuration.seconds.isFinite, segmentDuration.seconds > 0 else {
                continue
            }

            let remaining = CMTimeSubtract(limitTime, cursor)
            let takeDuration = CMTimeMinimum(segmentDuration, remaining)
            guard takeDuration.seconds > 0 else { break }

            let insertRange = CMTimeRange(start: timeRange.start, duration: takeDuration)
            do {
                try compTrack.insertTimeRange(insertRange, of: sourceTrack, at: cursor)
            } catch {
                return .fallback("Composition insert failed: \(error.localizedDescription)")
            }
            segments.append(SegmentInfo(
                asset: asset,
                startTime: timeRange.start.seconds,
                duration: takeDuration.seconds
            ))
            cursor = CMTimeAdd(cursor, takeDuration)
        }

        let totalSeconds = cursor.seconds
        guard expectedWidth > 0, expectedHeight > 0, totalSeconds.isFinite, totalSeconds > 0 else {
            return .fallback("Empty video composition")
        }

        return .ready(CompositionInfo(
            composition: composition,
            videoTrack: compTrack,
            segments: segments,
            width: expectedWidth,
            height: expectedHeight,
            effectiveDuration: min(totalSeconds, maxDuration),
            defaultColorMatrix: detectedMatrix ?? .bt601,
            preferFullRange: preferFullRange
        ))
    }

    private static func isIdentityTransform(_ t: CGAffineTransform) -> Bool {
        let eps: CGFloat = 1e-4
        return abs(t.a - 1) < eps && abs(t.b) < eps && abs(t.c) < eps && abs(t.d - 1) < eps
    }

    // MARK: - Color Space & YCbCr -> RGB Tables

    enum YCbCrMatrix: Equatable {
        case bt709
        case bt601
    }

    enum ColorFormatEligibility: Equatable {
        case eligible(matrix: YCbCrMatrix?, fullRange: Bool)
        case fallback(String)
    }

    /// Evaluates whether a track's `CMFormatDescription` is standard 8-bit SDR supported
    /// by `FastGIF`'s YCbCr -> RGB tables, or requires FFmpeg color conversion / tone-mapping.
    static func colorFormatEligibility(formatDescription: CMFormatDescription) -> ColorFormatEligibility {
        guard let ext = CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any] else {
            return .eligible(matrix: nil, fullRange: false)
        }
        var matrix: YCbCrMatrix?
        if let rawMatrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix] as? String {
            if rawMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
                return .fallback("BT.2020 YCbCr matrix requires FFmpeg color conversion")
            }
            guard let parsed = parseMatrix(rawMatrix) else {
                return .fallback("Unsupported YCbCr matrix (\(rawMatrix)) requires FFmpeg")
            }
            matrix = parsed
        }
        if let primaries = ext[kCMFormatDescriptionExtension_ColorPrimaries] as? String,
           primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
            return .fallback("BT.2020 color primaries require FFmpeg color conversion")
        }
        if let transfer = ext[kCMFormatDescriptionExtension_TransferFunction] as? String,
           transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) ||
           transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) ||
           transfer == (kCVImageBufferTransferFunction_ITU_R_2020 as String) {
            return .fallback("HDR/BT.2020 transfer function (\(transfer)) requires FFmpeg tone-mapping")
        }
        if let bpc = (ext[kCMFormatDescriptionExtension_BitsPerComponent] as? NSNumber)?.intValue, bpc > 8 {
            return .fallback("\(bpc)-bit video requires FFmpeg tone-mapping")
        }
        let fullRange = (ext[kCMFormatDescriptionExtension_FullRangeVideo] as? Bool) ?? false
        return .eligible(matrix: matrix, fullRange: fullRange)
    }

    private static func parseMatrix(_ value: String) -> YCbCrMatrix? {
        if value == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) {
            return .bt709
        }
        if value == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ||
           value == (kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String) {
            return .bt601
        }
        return nil
    }

    private static func resolveColorConverter(
        pixelBuffer: CVPixelBuffer,
        fallbackMatrix: YCbCrMatrix
    ) -> YCbCrConverter {
        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let fullRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        var matrix = fallbackMatrix
        if let attachment = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil) as? String,
           let parsed = parseMatrix(attachment) {
            matrix = parsed
        }
        return YCbCrConverter(matrix: matrix, fullRange: fullRange)
    }

    /// Precomputed 16-bit fixed-point lookup tables for exact ITU-R BT.709 / BT.601
    /// video-range and full-range NV12 -> RGB conversion (5 KB total, fits in L1 cache).
    struct YCbCrConverter: Sendable {
        let yTab: [Int32]
        let crToR: [Int32]
        let cbToG: [Int32]
        let crToG: [Int32]
        let cbToB: [Int32]

        init(matrix: YCbCrMatrix, fullRange: Bool) {
            let scale = Double(1 << 16)
            let half = Int32(1 << 15)

            let yMul: Double = fullRange ? 1.0 : (255.0 / 219.0)
            let yOff: Double = fullRange ? 0.0 : 16.0
            let cMul: Double = fullRange ? 1.0 : (255.0 / 224.0)

            let kCrR: Double
            let kCbG: Double
            let kCrG: Double
            let kCbB: Double
            switch matrix {
            case .bt709:
                kCrR = 1.5748 * cMul
                kCbG = -0.187324 * cMul
                kCrG = -0.468124 * cMul
                kCbB = 1.8556 * cMul
            case .bt601:
                kCrR = 1.402 * cMul
                kCbG = -0.344136 * cMul
                kCrG = -0.714136 * cMul
                kCbB = 1.772 * cMul
            }

            var yt = [Int32](repeating: 0, count: 256)
            var crr = [Int32](repeating: 0, count: 256)
            var cbg = [Int32](repeating: 0, count: 256)
            var crg = [Int32](repeating: 0, count: 256)
            var cbb = [Int32](repeating: 0, count: 256)

            for i in 0..<256 {
                yt[i] = Int32(((Double(i) - yOff) * yMul * scale).rounded()) + half
                let c = Double(i) - 128.0
                crr[i] = Int32((c * kCrR * scale).rounded())
                cbg[i] = Int32((c * kCbG * scale).rounded())
                crg[i] = Int32((c * kCrG * scale).rounded())
                cbb[i] = Int32((c * kCbB * scale).rounded())
            }

            self.yTab = yt
            self.crToR = crr
            self.cbToG = cbg
            self.crToG = crg
            self.cbToB = cbb
        }
    }

    // MARK: - Keyframe-Sampled Global Palette & 32 KB RGB555 LUT

    private struct GlobalPalette {
        /// 256 * 3 RGB bytes (entries 0..<255 are opaque palette colors, 255 is transparent).
        let colorTable: [UInt8]
        /// 32,768-entry RGB555 -> palette index (0..<255) lookup table.
        let lut: [UInt8]
    }

    private final class HistogramAccumulator: @unchecked Sendable {
        var counts = [UInt64](repeating: 0, count: 32768)
        var sumR = [UInt64](repeating: 0, count: 32768)
        var sumG = [UInt64](repeating: 0, count: 32768)
        var sumB = [UInt64](repeating: 0, count: 32768)

        func merge(_ other: HistogramAccumulator) {
            counts.withUnsafeMutableBufferPointer { dstC in
                sumR.withUnsafeMutableBufferPointer { dstR in
                    sumG.withUnsafeMutableBufferPointer { dstG in
                        sumB.withUnsafeMutableBufferPointer { dstB in
                            other.counts.withUnsafeBufferPointer { srcC in
                                other.sumR.withUnsafeBufferPointer { srcR in
                                    other.sumG.withUnsafeBufferPointer { srcG in
                                        other.sumB.withUnsafeBufferPointer { srcB in
                                            for i in 0..<32768 {
                                                let c = srcC[i]
                                                if c != 0 {
                                                    dstC[i] &+= c
                                                    dstR[i] &+= srcR[i]
                                                    dstG[i] &+= srcG[i]
                                                    dstB[i] &+= srcB[i]
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func buildGlobalPalette(
        info: CompositionInfo,
        fps: Int,
        workers: Int,
        isCancelled: @Sendable () -> Bool
    ) async throws -> GlobalPalette {
        let targetSamples = min(24, max(1, Int((info.effectiveDuration * Double(fps)).rounded(.up))))
        let merged = HistogramAccumulator()

        // Fast keyframe-only sampling via AVAssetImageGenerator (streams one CGImage at a time
        // to keep peak RAM tiny and avoid decoding full GOPs on random seeks).
        let uniqueKeyframes = await sampleKeyframesIntoHistogram(
            info: info,
            count: targetSamples,
            into: merged,
            isCancelled: isCancelled
        )
        if isCancelled() { throw CancellationError() }

        // Fallback for very short clips (< 1s) or single-keyframe multi-second clips (e.g. black
        // frame at t=0 followed by new content in the same GOP): sample via AVAssetReader NV12.
        if uniqueKeyframes == 0 || (uniqueKeyframes < 2 && info.effectiveDuration >= 2.0) {
            try sampleHistogramViaReader(
                info: info,
                maxFrames: min(16, targetSamples),
                into: merged,
                isCancelled: isCancelled
            )
            if isCancelled() { throw CancellationError() }
        }

        let colors = buildMedianCutPalette(histogram: merged, maxColors: 255)
        let lut = buildRGB555LUT(palette: colors, workers: workers)

        var colorTable = [UInt8](repeating: 0, count: 256 * 3)
        for (i, rgb) in colors.enumerated() where i < 255 {
            colorTable[i * 3] = rgb.r
            colorTable[i * 3 + 1] = rgb.g
            colorTable[i * 3 + 2] = rgb.b
        }
        return GlobalPalette(colorTable: colorTable, lut: lut)
    }

    private static func sampleKeyframesIntoHistogram(
        info: CompositionInfo,
        count: Int,
        into hist: HistogramAccumulator,
        isCancelled: @Sendable () -> Bool
    ) async -> Int {
        // For very short clips (< 1.0s), sequential AVAssetReader sampling is faster and exact.
        guard info.effectiveDuration >= 1.0, !info.segments.isEmpty else { return 0 }

        // Query AVAssetImageGenerator directly on the underlying AVURLAssets rather than
        // AVMutableComposition — AVAssetImageGenerator on a composition ignores keyframe
        // tolerance and decodes full GOPs (~65x slower).
        let totalDur = max(1e-6, info.segments.reduce(0.0) { $0 + $1.duration })
        var uniqueCount = 0

        for seg in info.segments {
            if isCancelled() { return uniqueCount }
            guard seg.duration > 0 else { continue }
            let segSamples = max(1, Int((Double(count) * (seg.duration / totalDur)).rounded()))

            let generator = AVAssetImageGenerator(asset: seg.asset)
            generator.appliesPreferredTrackTransform = true
            // Snap directly to nearest sync/keyframe so VideoToolbox decodes only I-frames.
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity

            let maxLocal = max(0, seg.duration - 0.001)
            var times: [CMTime] = []
            times.reserveCapacity(segSamples)
            for i in 0..<segSamples {
                let localT = segSamples == 1 ? 0.0 : (Double(i) / Double(segSamples - 1)) * maxLocal
                times.append(CMTime(seconds: seg.startTime + localT, preferredTimescale: 600))
            }

            var seenTimes = Set<Int64>()
            for await result in generator.images(for: times) {
                if isCancelled() {
                    generator.cancelAllCGImageGeneration()
                    return uniqueCount
                }
                if case .success(requestedTime: _, image: let img, actualTime: let actual) = result {
                    let bucketMs = Int64((actual.seconds * 1000.0).rounded())
                    if seenTimes.insert(bucketMs).inserted {
                        autoreleasepool {
                            accumulateCGImage(img, into: hist)
                        }
                        uniqueCount += 1
                    }
                }
            }
        }
        return uniqueCount
    }

    private static func accumulateCGImage(_ image: CGImage, into hist: HistogramAccumulator) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return }

        // Stride by 2 on large frames (> 500 KP) during palette sampling: 4x faster histogram
        // with virtually identical color distribution.
        let stridePixels = (width * height > 500_000) ? 2 : 1

        // Zero-copy fast path when CGImage backing store is already 8-bit 32bpp RGBA/BGRA.
        if image.bitsPerComponent == 8,
           image.bitsPerPixel == 32,
           let cfData = image.dataProvider?.data,
           let rawPtr = CFDataGetBytePtr(cfData) {
            let bytesPerRow = image.bytesPerRow
            let totalLen = CFDataGetLength(cfData)
            if bytesPerRow >= width * 4 && totalLen >= bytesPerRow * height {
                let alpha = image.alphaInfo
                let little = image.bitmapInfo.contains(.byteOrder32Little)
                let offsets: (Int, Int, Int)? = {
                    if little {
                        switch alpha {
                        case .premultipliedFirst, .first, .noneSkipFirst:
                            return (2, 1, 0) // BGRA
                        case .premultipliedLast, .last, .noneSkipLast:
                            return (3, 2, 1) // ABGR
                        default:
                            return nil
                        }
                    } else {
                        switch alpha {
                        case .premultipliedLast, .last, .noneSkipLast:
                            return (0, 1, 2) // RGBA
                        case .premultipliedFirst, .first, .noneSkipFirst:
                            return (1, 2, 3) // ARGB
                        default:
                            return nil
                        }
                    }
                }()
                if let (rO, gO, bO) = offsets {
                    let byteStep = stridePixels * 4
                    hist.counts.withUnsafeMutableBufferPointer { cBuf in
                        hist.sumR.withUnsafeMutableBufferPointer { rBuf in
                            hist.sumG.withUnsafeMutableBufferPointer { gBuf in
                                hist.sumB.withUnsafeMutableBufferPointer { bBuf in
                                    var y = 0
                                    while y < height {
                                        let row = rawPtr + y * bytesPerRow
                                        var xOff = 0
                                        let rowEnd = width * 4
                                        while xOff < rowEnd {
                                            let r = Int(row[xOff + rO])
                                            let g = Int(row[xOff + gO])
                                            let b = Int(row[xOff + bO])
                                            let bin = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
                                            cBuf[bin] &+= 1
                                            rBuf[bin] &+= UInt64(r)
                                            gBuf[bin] &+= UInt64(g)
                                            bBuf[bin] &+= UInt64(b)
                                            xOff += byteStep
                                        }
                                        y += stridePixels
                                    }
                                }
                            }
                        }
                    }
                    return
                }
            }
        }

        // Fallback: render into tight 8-bit RGBA buffer preserving the image's RGB color space.
        let colorSpace: CGColorSpace
        if let cs = image.colorSpace, cs.model == .rgb {
            colorSpace = cs
        } else {
            colorSpace = CGColorSpaceCreateDeviceRGB()
        }

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let byteStep = stridePixels * 4
        let totalBytes = bytesPerRow * height

        rgba.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            hist.counts.withUnsafeMutableBufferPointer { cBuf in
                hist.sumR.withUnsafeMutableBufferPointer { rBuf in
                    hist.sumG.withUnsafeMutableBufferPointer { gBuf in
                        hist.sumB.withUnsafeMutableBufferPointer { bBuf in
                            var off = 0
                            while off + 2 < totalBytes {
                                let r = Int(base[off])
                                let g = Int(base[off + 1])
                                let b = Int(base[off + 2])
                                let bin = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
                                cBuf[bin] &+= 1
                                rBuf[bin] &+= UInt64(r)
                                gBuf[bin] &+= UInt64(g)
                                bBuf[bin] &+= UInt64(b)
                                off += byteStep
                            }
                        }
                    }
                }
            }
        }
    }

    private static func sampleHistogramViaReader(
        info: CompositionInfo,
        maxFrames: Int,
        into hist: HistogramAccumulator,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let reader = try AVAssetReader(asset: info.composition)
        let pixelFormat = info.preferFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(track: info.videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RecordProblem("Cannot add reader output for palette") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? RecordProblem("Reader failed to start for palette")
        }
        defer { reader.cancelReading() }

        var sampled = 0
        var nextTime = 0.0
        let step = info.effectiveDuration / Double(max(1, maxFrames))
        var converter: YCbCrConverter?

        while sampled < maxFrames {
            if isCancelled() { throw CancellationError() }
            guard let sb = output.copyNextSampleBuffer() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            if sampled > 0 && pts < nextTime - 1e-4 { continue }
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            if converter == nil {
                converter = resolveColorConverter(pixelBuffer: pb, fallbackMatrix: info.defaultColorMatrix)
            }
            if let conv = converter {
                accumulateNV12(pixelBuffer: pb, width: info.width, height: info.height, converter: conv, into: hist)
                sampled += 1
                nextTime = Double(sampled) * step
            }
        }
    }

    private static func accumulateNV12(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        converter: YCbCrConverter,
        into hist: HistogramAccumulator
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) else {
            return
        }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let availW = min(width, CVPixelBufferGetWidthOfPlane(pixelBuffer, 0))
        let availH = min(height, CVPixelBufferGetHeightOfPlane(pixelBuffer, 0))
        let uvH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        converter.yTab.withUnsafeBufferPointer { yTab in
            converter.crToR.withUnsafeBufferPointer { crR in
                converter.cbToG.withUnsafeBufferPointer { cbG in
                    converter.crToG.withUnsafeBufferPointer { crG in
                        converter.cbToB.withUnsafeBufferPointer { cbB in
                            hist.counts.withUnsafeMutableBufferPointer { cBuf in
                                hist.sumR.withUnsafeMutableBufferPointer { rBuf in
                                    hist.sumG.withUnsafeMutableBufferPointer { gBuf in
                                        hist.sumB.withUnsafeMutableBufferPointer { bBuf in
                                            for y in 0..<availH {
                                                let yRow = yBase + y * yStride
                                                let uvRow = uvBase + min(y >> 1, max(0, uvH - 1)) * uvStride
                                                for x in 0..<availW {
                                                    let uvOff = (x >> 1) << 1
                                                    let cb = Int(uvRow[uvOff])
                                                    let cr = Int(uvRow[uvOff + 1])
                                                    let yv = yTab[Int(yRow[x])]
                                                    let r = clampByte((yv &+ crR[cr]) >> 16)
                                                    let g = clampByte((yv &+ cbG[cb] &+ crG[cr]) >> 16)
                                                    let b = clampByte((yv &+ cbB[cb]) >> 16)
                                                    let bin = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)
                                                    cBuf[bin] &+= 1
                                                    rBuf[bin] &+= UInt64(r)
                                                    gBuf[bin] &+= UInt64(g)
                                                    bBuf[bin] &+= UInt64(b)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Variance-Guided Weighted Median-Cut Quantizer

    private struct RGBColor {
        let r: UInt8
        let g: UInt8
        let b: UInt8
    }

    private struct ColorBin {
        let count: UInt64
        let sumR: UInt64
        let sumG: UInt64
        let sumB: UInt64
        let r: UInt8
        let g: UInt8
        let b: UInt8
    }

    private struct ColorBox {
        let start: Int
        let end: Int
        let totalCount: UInt64
        let variance: Double
        let splitAxis: Int // 0 = R, 1 = G, 2 = B
    }

    private static func makeBox(bins: [ColorBin], start: Int, end: Int) -> ColorBox {
        var totalCount: UInt64 = 0
        var sumR: UInt64 = 0
        var sumG: UInt64 = 0
        var sumB: UInt64 = 0
        for i in start..<end {
            let b = bins[i]
            totalCount &+= b.count
            sumR &+= b.sumR
            sumG &+= b.sumG
            sumB &+= b.sumB
        }
        guard totalCount > 0, end - start > 1 else {
            return ColorBox(start: start, end: end, totalCount: totalCount, variance: 0, splitAxis: 0)
        }
        let invN = 1.0 / Double(totalCount)
        let meanR = Double(sumR) * invN
        let meanG = Double(sumG) * invN
        let meanB = Double(sumB) * invN

        var varR = 0.0
        var varG = 0.0
        var varB = 0.0
        for i in start..<end {
            let b = bins[i]
            let w = Double(b.count)
            let dr = Double(b.r) - meanR
            let dg = Double(b.g) - meanG
            let db = Double(b.b) - meanB
            varR += w * dr * dr
            varG += w * dg * dg
            varB += w * db * db
        }

        let axis: Int
        if varG >= varR && varG >= varB {
            axis = 1
        } else if varR >= varB {
            axis = 0
        } else {
            axis = 2
        }
        return ColorBox(start: start, end: end, totalCount: totalCount, variance: varR + varG + varB, splitAxis: axis)
    }

    private static func buildMedianCutPalette(histogram: HistogramAccumulator, maxColors: Int) -> [RGBColor] {
        var bins: [ColorBin] = []
        bins.reserveCapacity(4096)
        for i in 0..<32768 {
            let c = histogram.counts[i]
            if c > 0 {
                let r = UInt8(min(255, (histogram.sumR[i] + c / 2) / c))
                let g = UInt8(min(255, (histogram.sumG[i] + c / 2) / c))
                let b = UInt8(min(255, (histogram.sumB[i] + c / 2) / c))
                bins.append(ColorBin(count: c, sumR: histogram.sumR[i], sumG: histogram.sumG[i], sumB: histogram.sumB[i], r: r, g: g, b: b))
            }
        }

        guard !bins.isEmpty else {
            return [RGBColor(r: 0, g: 0, b: 0)]
        }

        if bins.count <= maxColors {
            return bins.map { RGBColor(r: $0.r, g: $0.g, b: $0.b) }
        }

        var boxes: [ColorBox] = [makeBox(bins: bins, start: 0, end: bins.count)]
        boxes.reserveCapacity(maxColors)

        while boxes.count < maxColors {
            var bestIdx = -1
            var bestVar = 0.0
            for i in 0..<boxes.count {
                let box = boxes[i]
                if box.end - box.start > 1 && box.variance > bestVar {
                    bestVar = box.variance
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }

            let box = boxes[bestIdx]
            let axis = box.splitAxis

            bins[box.start..<box.end].sort { a, b in
                switch axis {
                case 0: return a.r < b.r
                case 1: return a.g < b.g
                default: return a.b < b.b
                }
            }

            // Optimal 1D variance-minimizing split (exact Otsu / minimum within-group SSE).
            var totalW = 0.0
            var totalVal = 0.0
            for i in box.start..<box.end {
                let b = bins[i]
                let w = Double(b.count)
                let v = Double(axis == 0 ? b.r : (axis == 1 ? b.g : b.b))
                totalW += w
                totalVal += w * v
            }

            var leftW = 0.0
            var leftVal = 0.0
            var split = box.start + 1
            var bestScore = -1.0
            for i in box.start..<(box.end - 1) {
                let b = bins[i]
                let w = Double(b.count)
                let v = Double(axis == 0 ? b.r : (axis == 1 ? b.g : b.b))
                leftW += w
                leftVal += w * v
                let rightW = totalW - leftW
                if leftW > 0 && rightW > 0 {
                    let rightVal = totalVal - leftVal
                    let score = (leftVal * leftVal) / leftW + (rightVal * rightVal) / rightW
                    if score > bestScore {
                        bestScore = score
                        split = i + 1
                    }
                }
            }

            let leftBox = makeBox(bins: bins, start: box.start, end: split)
            let rightBox = makeBox(bins: bins, start: split, end: box.end)
            boxes[bestIdx] = leftBox
            boxes.append(rightBox)
        }

        var result: [RGBColor] = []
        result.reserveCapacity(boxes.count)
        for box in boxes {
            var count: UInt64 = 0
            var sr: UInt64 = 0
            var sg: UInt64 = 0
            var sb: UInt64 = 0
            for i in box.start..<box.end {
                let b = bins[i]
                count &+= b.count
                sr &+= b.sumR
                sg &+= b.sumG
                sb &+= b.sumB
            }
            if count > 0 {
                result.append(RGBColor(
                    r: UInt8(min(255, (sr + count / 2) / count)),
                    g: UInt8(min(255, (sg + count / 2) / count)),
                    b: UInt8(min(255, (sb + count / 2) / count))
                ))
            }
        }
        return result.isEmpty ? [RGBColor(r: 0, g: 0, b: 0)] : result
    }

    private static func buildRGB555LUT(palette: [RGBColor], workers: Int) -> [UInt8] {
        let count = palette.count
        var palR = [Int32](repeating: 0, count: count)
        var palG = [Int32](repeating: 0, count: count)
        var palB = [Int32](repeating: 0, count: count)
        for i in 0..<count {
            palR[i] = Int32(palette[i].r)
            palG[i] = Int32(palette[i].g)
            palB[i] = Int32(palette[i].b)
        }

        let lut = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32768)
        defer { lut.deallocate() }
        let lutAddr = UnsafeSendableBox(lut.baseAddress!)

        palR.withUnsafeBufferPointer { pr in
            palG.withUnsafeBufferPointer { pg in
                palB.withUnsafeBufferPointer { pb in
                    let rPtr = UnsafeSendableBox(pr.baseAddress!)
                    let gPtr = UnsafeSendableBox(pg.baseAddress!)
                    let bPtr = UnsafeSendableBox(pb.baseAddress!)
                    let slices = min(32, max(1, workers))
                    DispatchQueue.concurrentPerform(iterations: slices) { slice in
                        let rStart = (slice * 32) / slices
                        let rEnd = ((slice + 1) * 32) / slices
                        let dst = lutAddr.value
                        let pR = rPtr.value
                        let pG = gPtr.value
                        let pB = bPtr.value
                        for r5 in rStart..<rEnd {
                            let r = Int32((r5 << 3) | (r5 >> 2))
                            let rBase = r5 << 10
                            for g5 in 0..<32 {
                                let g = Int32((g5 << 3) | (g5 >> 2))
                                let rgBase = rBase | (g5 << 5)
                                for b5 in 0..<32 {
                                    let b = Int32((b5 << 3) | (b5 >> 2))
                                    var bestDist = Int32.max
                                    var bestIdx = 0
                                    for i in 0..<count {
                                        let dr = r &- pR[i]
                                        let dg = g &- pG[i]
                                        let db = b &- pB[i]
                                        let dist = dr &* dr &+ dg &* dg &+ db &* db
                                        if dist < bestDist {
                                            bestDist = dist
                                            bestIdx = i
                                            if dist == 0 { break }
                                        }
                                    }
                                    dst[rgBase | b5] = UInt8(bestIdx)
                                }
                            }
                        }
                    }
                }
            }
        }
        return Array(lut)
    }

    // MARK: - Pipelined NV12 Decode + Parallel Quantize / Diff / LZW

    private final class NV12Buffer: @unchecked Sendable {
        let width: Int
        let height: Int
        let uvRowBytes: Int
        let uvHeight: Int
        var yPlane: [UInt8]
        var uvPlane: [UInt8]
        var converter: YCbCrConverter?
        var endTime: Double = 0

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
            self.uvRowBytes = ((width + 1) >> 1) << 1
            self.uvHeight = (height + 1) >> 1
            self.yPlane = [UInt8](repeating: 0, count: width * height)
            self.uvPlane = [UInt8](repeating: 0, count: uvRowBytes * uvHeight)
        }
    }

    /// Lock-protected recycling pool for NV12 frame buffers to eliminate per-frame
    /// kernel mmap/page-fault churn on long high-resolution recordings.
    private final class NV12BufferPool: @unchecked Sendable {
        private let lock = NSLock()
        private var free: [NV12Buffer] = []
        private let width: Int
        private let height: Int
        private let maxPooled: Int

        init(width: Int, height: Int, maxPooled: Int) {
            self.width = width
            self.height = height
            self.maxPooled = maxPooled
        }

        func acquire() -> NV12Buffer {
            lock.lock()
            if let reused = free.popLast() {
                lock.unlock()
                return reused
            }
            lock.unlock()
            return NV12Buffer(width: width, height: height)
        }

        func recycle(_ buffers: [NV12Buffer]) {
            lock.lock()
            for buf in buffers {
                if free.count < maxPooled {
                    free.append(buf)
                }
            }
            lock.unlock()
        }
    }

    private struct EncodedFrame {
        let isIdentical: Bool
        let left: Int
        let top: Int
        let width: Int
        let height: Int
        let hasTransparency: Bool
        let lzwData: [UInt8]
        var endTime: Double
    }

    /// Independent per-worker storage so `concurrentPerform` workers never mutate a shared Array.
    private final class WorkerSlot: @unchecked Sendable {
        var indexed: [UInt8]
        var lzw: LZWEncoder
        var encoded: EncodedFrame?

        init(pixelCount: Int) {
            self.indexed = [UInt8](repeating: 0, count: pixelCount)
            self.lzw = LZWEncoder()
        }
    }

    private final class BoundedChannel<T>: @unchecked Sendable {
        private let condition = NSCondition()
        private let capacity: Int
        private var queue: [T] = []
        private var closed = false
        private var failure: Error?

        init(capacity: Int) {
            self.capacity = max(1, capacity)
        }

        @discardableResult
        func push(_ item: T) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            while !closed && queue.count >= capacity {
                condition.wait()
            }
            if closed { return false }
            queue.append(item)
            condition.signal()
            return true
        }

        func pop() -> T? {
            condition.lock()
            defer { condition.unlock() }
            while !closed && queue.isEmpty {
                condition.wait()
            }
            if queue.isEmpty { return nil }
            let item = queue.removeFirst()
            condition.signal()
            return item
        }

        func close(error: Error? = nil) {
            condition.lock()
            if let error, failure == nil { failure = error }
            closed = true
            condition.broadcast()
            condition.unlock()
        }

        var error: Error? {
            condition.lock()
            defer { condition.unlock() }
            return failure
        }
    }

    private static func fillNV12Buffer(
        _ buffer: NV12Buffer,
        from pixelBuffer: CVPixelBuffer,
        converter: YCbCrConverter,
        endTime: Double
    ) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard CVPixelBufferGetPlaneCount(pixelBuffer) >= 2,
              let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
            return false
        }

        let width = buffer.width
        let height = buffer.height
        let actualW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let actualH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        guard actualW >= width, actualH >= height else { return false }

        let yStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let uvH = buffer.uvHeight
        let uvRowBytes = buffer.uvRowBytes
        guard CVPixelBufferGetHeightOfPlane(pixelBuffer, 1) >= uvH,
              uvStride >= uvRowBytes else { return false }

        buffer.yPlane.withUnsafeMutableBufferPointer { dst in
            let dstPtr = dst.baseAddress!
            if yStride == width {
                memcpy(dstPtr, yBase, width * height)
            } else {
                for row in 0..<height {
                    memcpy(dstPtr + row * width, yBase.advanced(by: row * yStride), width)
                }
            }
        }

        buffer.uvPlane.withUnsafeMutableBufferPointer { dst in
            let dstPtr = dst.baseAddress!
            if uvStride == uvRowBytes {
                memcpy(dstPtr, uvBase, uvRowBytes * uvH)
            } else {
                for row in 0..<uvH {
                    memcpy(dstPtr + row * uvRowBytes, uvBase.advanced(by: row * uvStride), uvRowBytes)
                }
            }
        }

        buffer.converter = converter
        buffer.endTime = endTime
        return true
    }

    private static func streamAndEncodeGIF(
        info: CompositionInfo,
        palette: GlobalPalette,
        fps: Int,
        workers: Int,
        tempURL: URL,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> Outcome {
        let width = info.width
        let height = info.height
        let pixelCount = width * height
        // Bound in-flight frame buffers by resolution so peak physical footprint stays well
        // below FFmpeg while keeping hardware NV12 decode overlapped with parallel workers.
        let batchCap = pixelCount > 1_200_000 ? 6 : 8
        let batchSize = min(max(4, workers), batchCap)
        let frameInterval = 1.0 / Double(fps)
        let effectiveDuration = info.effectiveDuration

        // Prepare buffered file writer and emit GIF89a header + GCT + Netscape 2.0 loop.
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tempURL)
        defer { try? handle.close() }
        var writer = BufferedGIFWriter(handle: handle)
        try writer.writeHeader(width: width, height: height, colorTable: palette.colorTable)

        // Start overlapped hardware NV12 decoder producer thread (capacity 1 = double-buffered).
        let channel = BoundedChannel<[NV12Buffer]>(capacity: 1)
        let pool = NV12BufferPool(width: width, height: height, maxPooled: batchSize * 2)
        let decoderGroup = DispatchGroup()
        decoderGroup.enter()

        let composition = info.composition
        let videoTrack = info.videoTrack
        let defaultMatrix = info.defaultColorMatrix
        let preferFullRange = info.preferFullRange

        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                channel.close()
                decoderGroup.leave()
            }
            do {
                try decodeSampledBatches(
                    composition: composition,
                    videoTrack: videoTrack,
                    effectiveDuration: effectiveDuration,
                    frameInterval: frameInterval,
                    defaultMatrix: defaultMatrix,
                    preferFullRange: preferFullRange,
                    batchSize: batchSize,
                    pool: pool,
                    channel: channel,
                    isCancelled: isCancelled
                )
            } catch {
                channel.close(error: error)
            }
        }

        defer {
            channel.close()
            decoderGroup.wait()
        }

        // Fixed per-worker slots (bounded RAM regardless of clip duration, zero concurrent Array mutation).
        let workerSlots = (0..<batchSize).map { _ in WorkerSlot(pixelCount: pixelCount) }
        var prevBatchLast = [UInt8](repeating: 0, count: pixelCount)
        var hasPrevBatchLast = false

        var pendingFrame: EncodedFrame?
        var emittedCentiseconds = 0
        var framesWritten = 0

        let flushPending: (EncodedFrame) throws -> Void = { frame in
            let targetCS = Int((frame.endTime * 100.0).rounded())
            var remainingCS = max(2, targetCS - emittedCentiseconds)
            // GIF delay is 16-bit centiseconds (max 65535 = 655.35s).
            if remainingCS > 65535 { remainingCS = 65535 }
            emittedCentiseconds += remainingCS
            try writer.writeFrame(frame, delayCS: remainingCS)
            framesWritten += 1
        }

        let lut = palette.lut

        while let batch = channel.pop() {
            if isCancelled() {
                pool.recycle(batch)
                channel.close(error: CancellationError())
                throw CancellationError()
            }
            let count = batch.count
            guard count > 0 else {
                pool.recycle(batch)
                continue
            }

            // Capture frame end times so NV12 buffers can be recycled immediately after Pass 1.
            var endTimes = [Double](repeating: 0, count: count)
            for i in 0..<count { endTimes[i] = batch[i].endTime }

            // Pass 1: Parallel NV12 -> Bayer dithered palette index conversion.
            DispatchQueue.concurrentPerform(iterations: count) { i in
                if isCancelled() { return }
                let frame = batch[i]
                let slot = workerSlots[i]
                quantizeNV12ToIndexed(
                    frame: frame,
                    lut: lut,
                    into: &slot.indexed
                )
            }
            // Recycle NV12 buffers right away so the decoder can refill them while Pass 2 runs.
            pool.recycle(batch)

            if isCancelled() {
                channel.close(error: CancellationError())
                throw CancellationError()
            }

            // Pass 2: Parallel dirty-rect bounding box + fused transparent-mask GIF89a LZW compression.
            let hadPrev = hasPrevBatchLast
            let timesSnapshot = endTimes
            prevBatchLast.withUnsafeBufferPointer { prevBuf in
                let prevAddr = UnsafeSendableBox(prevBuf.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: count) { i in
                    if isCancelled() { return }
                    let slot = workerSlots[i]
                    let endTime = timesSnapshot[i]
                    let isFirstOverall = (!hadPrev && i == 0)

                    if isFirstOverall {
                        let lzw = slot.lzw.encode(pixels: slot.indexed, count: pixelCount)
                        slot.encoded = EncodedFrame(
                            isIdentical: false,
                            left: 0,
                            top: 0,
                            width: width,
                            height: height,
                            hasTransparency: false,
                            lzwData: lzw,
                            endTime: endTime
                        )
                    } else {
                        let rect: DirtyRect?
                        let lzwData: [UInt8]
                        if i == 0 {
                            rect = findDirtyRect(prevBase: prevAddr.value, cur: slot.indexed, width: width, height: height)
                            if let rect {
                                lzwData = slot.lzw.encodeMaskedRect(
                                    prevBase: prevAddr.value,
                                    cur: slot.indexed,
                                    stride: width,
                                    left: rect.left,
                                    top: rect.top,
                                    subW: rect.w,
                                    subH: rect.h
                                )
                            } else {
                                lzwData = []
                            }
                        } else {
                            let prevIndexed = workerSlots[i - 1].indexed
                            (rect, lzwData) = prevIndexed.withUnsafeBufferPointer { pBuf in
                                let pBase = pBuf.baseAddress!
                                let r = findDirtyRect(prevBase: pBase, cur: slot.indexed, width: width, height: height)
                                guard let r else { return (nil, []) }
                                let data = slot.lzw.encodeMaskedRect(
                                    prevBase: pBase,
                                    cur: slot.indexed,
                                    stride: width,
                                    left: r.left,
                                    top: r.top,
                                    subW: r.w,
                                    subH: r.h
                                )
                                return (r, data)
                            }
                        }

                        if let rect {
                            slot.encoded = EncodedFrame(
                                isIdentical: false,
                                left: rect.left,
                                top: rect.top,
                                width: rect.w,
                                height: rect.h,
                                hasTransparency: true,
                                lzwData: lzwData,
                                endTime: endTime
                            )
                        } else {
                            slot.encoded = EncodedFrame(
                                isIdentical: true,
                                left: 0,
                                top: 0,
                                width: 0,
                                height: 0,
                                hasTransparency: false,
                                lzwData: [],
                                endTime: endTime
                            )
                        }
                    }
                }
            }

            if isCancelled() {
                channel.close(error: CancellationError())
                throw CancellationError()
            }

            // Pass 3: Sequential coalesce & buffered stream flush.
            for i in 0..<count {
                guard let encoded = workerSlots[i].encoded else { continue }
                workerSlots[i].encoded = nil
                if encoded.isIdentical {
                    if pendingFrame != nil {
                        pendingFrame!.endTime = encoded.endTime
                    }
                } else {
                    if let pending = pendingFrame {
                        try flushPending(pending)
                    }
                    pendingFrame = encoded
                }
            }

            // Preserve the last frame of this batch for next batch's frame-0 diff (O(1) swap).
            swap(&prevBatchLast, &workerSlots[count - 1].indexed)
            hasPrevBatchLast = true
        }

        decoderGroup.wait()

        if let err = channel.error {
            if err is CancellationError { throw CancellationError() }
            return .fallback("Decode pipeline error: \(err.localizedDescription)")
        }
        if isCancelled() { throw CancellationError() }

        if let pending = pendingFrame {
            try flushPending(pending)
        }

        guard framesWritten > 0 else {
            return .fallback("No video frames decoded")
        }

        try writer.writeTrailerAndFlush()
        return .encoded
    }

    private static func decodeSampledBatches(
        composition: AVMutableComposition,
        videoTrack: AVMutableCompositionTrack,
        effectiveDuration: Double,
        frameInterval: Double,
        defaultMatrix: YCbCrMatrix,
        preferFullRange: Bool,
        batchSize: Int,
        pool: NV12BufferPool,
        channel: BoundedChannel<[NV12Buffer]>,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let reader = try AVAssetReader(asset: composition)
        let pixelFormat = preferFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw RecordProblem("Unable to attach video reader output")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? RecordProblem("AVAssetReader failed to start")
        }
        defer { reader.cancelReading() }

        var converter: YCbCrConverter?
        var batch: [NV12Buffer] = []
        batch.reserveCapacity(batchSize)

        var nextSampleTime = 0.0
        var candidateBuffer: CMSampleBuffer?
        var emittedAny = false

        func emitCandidate(upToTime endLimit: Double) throws -> Bool {
            guard let sb = candidateBuffer, let pb = CMSampleBufferGetImageBuffer(sb) else {
                return true
            }
            if converter == nil {
                converter = resolveColorConverter(pixelBuffer: pb, fallbackMatrix: defaultMatrix)
            }
            guard let conv = converter else { return true }

            // Advance nextSampleTime across all target ticks covered by this frame.
            var ticks = 0
            while nextSampleTime < endLimit - 1e-6 && nextSampleTime < effectiveDuration - 1e-6 {
                nextSampleTime += frameInterval
                ticks += 1
            }
            if !emittedAny && ticks == 0 {
                // Single-frame or sub-interval clip: still emit at least one frame.
                nextSampleTime = min(effectiveDuration, max(0.02, effectiveDuration))
                ticks = 1
            }
            guard ticks > 0 else { return true }

            let endTime = min(effectiveDuration, nextSampleTime)
            let nv12 = pool.acquire()
            guard fillNV12Buffer(nv12, from: pb, converter: conv, endTime: endTime) else {
                pool.recycle([nv12])
                throw RecordProblem("Unexpected CVPixelBuffer layout")
            }
            emittedAny = true
            batch.append(nv12)
            if batch.count >= batchSize {
                let toSend = batch
                batch = []
                batch.reserveCapacity(batchSize)
                if !channel.push(toSend) {
                    pool.recycle(toSend)
                    return false
                }
            }
            return true
        }

        let epsilon = 1e-4
        while true {
            if isCancelled() { throw CancellationError() }
            guard let sb = output.copyNextSampleBuffer() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            guard pts.isFinite else { continue }

            if candidateBuffer == nil {
                candidateBuffer = sb
                continue
            }

            if pts <= nextSampleTime + epsilon {
                // Newer frame still at or before the current target tick; drop previous uncopied.
                candidateBuffer = sb
                continue
            }

            // `pts` is strictly after `nextSampleTime`: emit the held candidate covering up to `pts`.
            if !(try emitCandidate(upToTime: pts)) { return }
            candidateBuffer = sb

            if nextSampleTime >= effectiveDuration - 1e-6 {
                break
            }
        }

        if isCancelled() { throw CancellationError() }
        if candidateBuffer != nil && (!emittedAny || nextSampleTime < effectiveDuration - 1e-6) {
            _ = try emitCandidate(upToTime: effectiveDuration)
        }
        candidateBuffer = nil

        if reader.status == .failed {
            throw reader.error ?? RecordProblem("AVAssetReader failed mid-stream")
        }
        if !batch.isEmpty {
            if !channel.push(batch) {
                pool.recycle(batch)
            }
        }
    }

    // MARK: - NV12 -> RGB555 + 4x4 Bayer Dithering + 32 KB LUT Quantization

    /// 4x4 Bayer ordered dither offsets in [0...7] for RGB555 (`>> 3`) quantization.
    /// Zero-speckle on pure black/white and exact 5-bit multiples while smoothly dithering gradients.
    private static let bayer4x4Shift: [Int32] = [
        0, 4, 1, 5,
        6, 2, 7, 3,
        1, 5, 0, 4,
        7, 3, 6, 2
    ]

    /// Branchless RGB555 clamp + shift tables indexed by `(value + 384)` (range [-384...639],
    /// covering every possible 8-bit YCbCr BT.601/BT.709 video/full-range sum + Bayer offset).
    private static let clampOffset = 384
    private static let clampR5: [UInt16] = (0..<1024).map { i in
        let v = max(0, min(255, i - 384))
        return UInt16((v >> 3) << 10)
    }
    private static let clampG5: [UInt16] = (0..<1024).map { i in
        let v = max(0, min(255, i - 384))
        return UInt16((v >> 3) << 5)
    }
    private static let clampB5: [UInt16] = (0..<1024).map { i in
        let v = max(0, min(255, i - 384))
        return UInt16(v >> 3)
    }

    private static func quantizeNV12ToIndexed(
        frame: NV12Buffer,
        lut: [UInt8],
        into output: inout [UInt8]
    ) {
        guard let conv = frame.converter else { return }
        let width = frame.width
        let height = frame.height
        let uvRowBytes = frame.uvRowBytes
        let evenW = width & ~1
        let evenH = height & ~1

        frame.yPlane.withUnsafeBufferPointer { yBuf in
            frame.uvPlane.withUnsafeBufferPointer { uvBuf in
                lut.withUnsafeBufferPointer { lutBuf in
                    conv.yTab.withUnsafeBufferPointer { yTab in
                        conv.crToR.withUnsafeBufferPointer { crR in
                            conv.cbToG.withUnsafeBufferPointer { cbG in
                                conv.crToG.withUnsafeBufferPointer { crG in
                                    conv.cbToB.withUnsafeBufferPointer { cbB in
                                        bayer4x4Shift.withUnsafeBufferPointer { bayer in
                                            clampR5.withUnsafeBufferPointer { cRBuf in
                                                clampG5.withUnsafeBufferPointer { cGBuf in
                                                    clampB5.withUnsafeBufferPointer { cBBuf in
                                                        output.withUnsafeMutableBufferPointer { dstBuf in
                                                            let yPtr = yBuf.baseAddress!
                                                            let uvPtr = uvBuf.baseAddress!
                                                            let lutPtr = lutBuf.baseAddress!
                                                            let dst = dstBuf.baseAddress!
                                                            let yt = yTab.baseAddress!
                                                            let crr = crR.baseAddress!
                                                            let cbg = cbG.baseAddress!
                                                            let crg = crG.baseAddress!
                                                            let cbb = cbB.baseAddress!
                                                            let bay = bayer.baseAddress!
                                                            let cR = cRBuf.baseAddress!
                                                            let cG = cGBuf.baseAddress!
                                                            let cB = cBBuf.baseAddress!
                                                            let bias = Int32(clampOffset)

                                                            // Fast branchless 2x2 NV12 block loop (shares chroma across 4 pixels).
                                                            var y = 0
                                                            while y < evenH {
                                                                let yRow0 = yPtr + y * width
                                                                let yRow1 = yRow0 + width
                                                                let uvRow = uvPtr + (y >> 1) * uvRowBytes
                                                                let dRow0 = dst + y * width
                                                                let dRow1 = dRow0 + width
                                                                let bRow0 = (y & 3) << 2
                                                                let bRow1 = ((y + 1) & 3) << 2

                                                                var x = 0
                                                                while x < evenW {
                                                                    let cb = Int(uvRow[x])
                                                                    let cr = Int(uvRow[x + 1])
                                                                    let rOff = crr[cr]
                                                                    let gOff = cbg[cb] &+ crg[cr]
                                                                    let bOff = cbb[cb]

                                                                    let bx0 = x & 3
                                                                    let bx1 = (x + 1) & 3

                                                                    // (x, y)
                                                                    let y00 = yt[Int(yRow0[x])]
                                                                    let d00 = bay[bRow0 | bx0] &+ bias
                                                                    dRow0[x] = lutPtr[Int(
                                                                        cR[Int(((y00 &+ rOff) >> 16) &+ d00)] |
                                                                        cG[Int(((y00 &+ gOff) >> 16) &+ d00)] |
                                                                        cB[Int(((y00 &+ bOff) >> 16) &+ d00)]
                                                                    )]

                                                                    // (x + 1, y)
                                                                    let y01 = yt[Int(yRow0[x + 1])]
                                                                    let d01 = bay[bRow0 | bx1] &+ bias
                                                                    dRow0[x + 1] = lutPtr[Int(
                                                                        cR[Int(((y01 &+ rOff) >> 16) &+ d01)] |
                                                                        cG[Int(((y01 &+ gOff) >> 16) &+ d01)] |
                                                                        cB[Int(((y01 &+ bOff) >> 16) &+ d01)]
                                                                    )]

                                                                    // (x, y + 1)
                                                                    let y10 = yt[Int(yRow1[x])]
                                                                    let d10 = bay[bRow1 | bx0] &+ bias
                                                                    dRow1[x] = lutPtr[Int(
                                                                        cR[Int(((y10 &+ rOff) >> 16) &+ d10)] |
                                                                        cG[Int(((y10 &+ gOff) >> 16) &+ d10)] |
                                                                        cB[Int(((y10 &+ bOff) >> 16) &+ d10)]
                                                                    )]

                                                                    // (x + 1, y + 1)
                                                                    let y11 = yt[Int(yRow1[x + 1])]
                                                                    let d11 = bay[bRow1 | bx1] &+ bias
                                                                    dRow1[x + 1] = lutPtr[Int(
                                                                        cR[Int(((y11 &+ rOff) >> 16) &+ d11)] |
                                                                        cG[Int(((y11 &+ gOff) >> 16) &+ d11)] |
                                                                        cB[Int(((y11 &+ bOff) >> 16) &+ d11)]
                                                                    )]

                                                                    x += 2
                                                                }

                                                                // Odd trailing column, if any.
                                                                if evenW < width {
                                                                    let x = evenW
                                                                    let uvOff = (x >> 1) << 1
                                                                    let cb = Int(uvRow[uvOff])
                                                                    let cr = Int(uvRow[uvOff + 1])
                                                                    let rOff = crr[cr]
                                                                    let gOff = cbg[cb] &+ crg[cr]
                                                                    let bOff = cbb[cb]
                                                                    let bx = x & 3

                                                                    let y00 = yt[Int(yRow0[x])]
                                                                    let d00 = bay[bRow0 | bx] &+ bias
                                                                    dRow0[x] = lutPtr[Int(
                                                                        cR[Int(((y00 &+ rOff) >> 16) &+ d00)] |
                                                                        cG[Int(((y00 &+ gOff) >> 16) &+ d00)] |
                                                                        cB[Int(((y00 &+ bOff) >> 16) &+ d00)]
                                                                    )]

                                                                    let y10 = yt[Int(yRow1[x])]
                                                                    let d10 = bay[bRow1 | bx] &+ bias
                                                                    dRow1[x] = lutPtr[Int(
                                                                        cR[Int(((y10 &+ rOff) >> 16) &+ d10)] |
                                                                        cG[Int(((y10 &+ gOff) >> 16) &+ d10)] |
                                                                        cB[Int(((y10 &+ bOff) >> 16) &+ d10)]
                                                                    )]
                                                                }
                                                                y += 2
                                                            }

                                                            // Odd trailing row, if any.
                                                            if evenH < height {
                                                                let y = evenH
                                                                let yRow = yPtr + y * width
                                                                let uvRow = uvPtr + (y >> 1) * uvRowBytes
                                                                let dRow = dst + y * width
                                                                let bRow = (y & 3) << 2
                                                                for x in 0..<width {
                                                                    let uvOff = (x >> 1) << 1
                                                                    let cb = Int(uvRow[uvOff])
                                                                    let cr = Int(uvRow[uvOff + 1])
                                                                    let yv = yt[Int(yRow[x])]
                                                                    let d = bay[bRow | (x & 3)] &+ bias
                                                                    dRow[x] = lutPtr[Int(
                                                                        cR[Int(((yv &+ crr[cr]) >> 16) &+ d)] |
                                                                        cG[Int(((yv &+ cbg[cb] &+ crg[cr]) >> 16) &+ d)] |
                                                                        cB[Int(((yv &+ cbb[cb]) >> 16) &+ d)]
                                                                    )]
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func clampByte(_ v: Int32) -> Int {
        if v <= 0 { return 0 }
        if v >= 255 { return 255 }
        return Int(v)
    }

    // MARK: - Dirty-Rect Bounding Box & Transparent Masking

    private struct DirtyRect {
        let left: Int
        let top: Int
        let w: Int
        let h: Int
    }

    /// Finds the tight bounding box of pixels differing between `prevBase` and `cur`.
    /// Returns `nil` when frames are 100% identical (enabling frame-delay coalescing).
    private static func findDirtyRect(
        prevBase: UnsafePointer<UInt8>,
        cur: [UInt8],
        width: Int,
        height: Int
    ) -> DirtyRect? {
        var minY = height
        var maxY = -1
        var minX = width
        var maxX = -1

        cur.withUnsafeBufferPointer { cBuf in
            let cBase = cBuf.baseAddress!

            for y in 0..<height {
                let rowOff = y * width
                let pRow = prevBase + rowOff
                let cRow = cBase + rowOff
                // Fast memcmp skips identical rows in SIMD/vectorized libc.
                if memcmp(pRow, cRow, width) == 0 { continue }

                if y < minY { minY = y }
                maxY = y

                var left = 0
                while left < minX && pRow[left] == cRow[left] { left += 1 }
                if left < minX { minX = left }

                var right = width - 1
                while right > maxX && pRow[right] == cRow[right] { right -= 1 }
                if right > maxX { maxX = right }
            }
        }

        guard maxY >= minY, maxX >= minX else { return nil }
        return DirtyRect(left: minX, top: minY, w: maxX - minX + 1, h: maxY - minY + 1)
    }

    // MARK: - Generation-Stamped Open-Addressing GIF89a LZW Encoder

    /// Fast GIF89a LZW encoder (`minCodeSize = 8`) using an 8192-slot packed `UInt64`
    /// open-addressing hash table (`[gen:32 | key:20 | code:12]`, 64 KB -> L1 cache).
    /// Generation stamping eliminates O(8192) table clears on every LZW reset.
    struct LZWEncoder {
        private static let tableSize = 8192
        private static let tableMask = tableSize - 1
        private static let minCodeSize = 8
        private static let clearCode = 256
        private static let eoiCode = 257
        private static let firstFreeCode = 258
        private static let maxCodes = 4096

        private var table: [UInt64]
        private var generation: UInt32 = 0

        init() {
            self.table = [UInt64](repeating: 0, count: Self.tableSize)
        }

        mutating func encode(pixels: [UInt8], count: Int) -> [UInt8] {
            guard count > 0 else { return [0x08, 0x00] }

            var out: [UInt8] = []
            out.reserveCapacity(min(65536, max(64, count / 4 + 32)))
            out.append(UInt8(Self.minCodeSize))

            var blockLenPos = out.count
            out.append(0)
            var blockCount = 0

            var bitBuf: UInt64 = 0
            var bitCount = 0

            @inline(__always)
            func emit(_ code: Int, bits: Int) {
                bitBuf |= UInt64(code) << bitCount
                bitCount += bits
                while bitCount >= 8 {
                    if blockCount == 255 {
                        out[blockLenPos] = 255
                        blockLenPos = out.count
                        out.append(0)
                        blockCount = 0
                    }
                    out.append(UInt8(bitBuf & 0xFF))
                    blockCount += 1
                    bitBuf >>= 8
                    bitCount -= 8
                }
            }

            var codeSize = Self.minCodeSize + 1
            var codeLimit = 1 << codeSize
            var nextCode = Self.firstFreeCode

            generation &+= 1
            if generation == 0 {
                table.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
                generation = 1
            }

            emit(Self.clearCode, bits: codeSize)

            pixels.withUnsafeBufferPointer { pixBuf in
                table.withUnsafeMutableBufferPointer { tblBuf in
                    let pix = pixBuf.baseAddress!
                    let tbl = tblBuf.baseAddress!
                    var gen = generation
                    var genShift = UInt64(gen) << 32
                    var prefix = Int(pix[0])

                    for i in 1..<count {
                        let k = Int(pix[i])
                        let key = (prefix << 8) | k
                        let tag = genShift | (UInt64(key) << 12)
                        var slot = ((key &* 2654435761) >> 19) & Self.tableMask

                        var hit = false
                        while true {
                            let entry = tbl[slot]
                            if (entry >> 32) != UInt64(gen) {
                                break
                            }
                            if (entry & ~0xFFF) == tag {
                                prefix = Int(entry & 0xFFF)
                                hit = true
                                break
                            }
                            slot = (slot + 1) & Self.tableMask
                        }

                        if !hit {
                            emit(prefix, bits: codeSize)
                            if nextCode < Self.maxCodes {
                                tbl[slot] = tag | UInt64(nextCode)
                                if nextCode == codeLimit {
                                    codeSize += 1
                                    codeLimit <<= 1
                                }
                                nextCode += 1
                            } else {
                                emit(Self.clearCode, bits: codeSize)
                                nextCode = Self.firstFreeCode
                                codeSize = Self.minCodeSize + 1
                                codeLimit = 1 << codeSize
                                gen &+= 1
                                if gen == 0 {
                                    tbl.initialize(repeating: 0, count: Self.tableSize)
                                    gen = 1
                                }
                                genShift = UInt64(gen) << 32
                            }
                            prefix = k
                        }
                    }

                    generation = gen
                    emit(prefix, bits: codeSize)
                    // Decoder adds the deferred entry on reading final `prefix`; if that
                    // brings decoder's nextCode to `codeLimit`, it widens before reading EOI.
                    if nextCode == codeLimit && codeSize < 12 {
                        codeSize += 1
                    }
                    emit(Self.eoiCode, bits: codeSize)
                }
            }

            if bitCount > 0 {
                if blockCount == 255 {
                    out[blockLenPos] = 255
                    blockLenPos = out.count
                    out.append(0)
                    blockCount = 0
                }
                out.append(UInt8(bitBuf & 0xFF))
                blockCount += 1
            }

            if blockCount > 0 {
                out[blockLenPos] = UInt8(blockCount)
                out.append(0x00) // Sub-block terminator
            }
            // If blockCount == 0, out[blockLenPos] is already 0x00.

            return out
        }

        /// Fused dirty-rect transparency masking + GIF89a LZW encoding directly from `prevBase`
        /// and `cur`, avoiding any intermediate masked-rect scratch allocation.
        mutating func encodeMaskedRect(
            prevBase: UnsafePointer<UInt8>,
            cur: [UInt8],
            stride: Int,
            left: Int,
            top: Int,
            subW: Int,
            subH: Int
        ) -> [UInt8] {
            let count = subW * subH
            guard count > 0 else { return [0x08, 0x00] }

            var out: [UInt8] = []
            out.reserveCapacity(min(65536, max(64, count / 4 + 32)))
            out.append(UInt8(Self.minCodeSize))

            var blockLenPos = out.count
            out.append(0)
            var blockCount = 0

            var bitBuf: UInt64 = 0
            var bitCount = 0

            @inline(__always)
            func emit(_ code: Int, bits: Int) {
                bitBuf |= UInt64(code) << bitCount
                bitCount += bits
                while bitCount >= 8 {
                    if blockCount == 255 {
                        out[blockLenPos] = 255
                        blockLenPos = out.count
                        out.append(0)
                        blockCount = 0
                    }
                    out.append(UInt8(bitBuf & 0xFF))
                    blockCount += 1
                    bitBuf >>= 8
                    bitCount -= 8
                }
            }

            var codeSize = Self.minCodeSize + 1
            var codeLimit = 1 << codeSize
            var nextCode = Self.firstFreeCode

            generation &+= 1
            if generation == 0 {
                table.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
                generation = 1
            }

            emit(Self.clearCode, bits: codeSize)

            cur.withUnsafeBufferPointer { curBuf in
                table.withUnsafeMutableBufferPointer { tblBuf in
                    let cBase = curBuf.baseAddress!
                    let tbl = tblBuf.baseAddress!
                    var gen = generation
                    var genShift = UInt64(gen) << 32

                    let firstOff = top * stride + left
                    let firstCur = cBase[firstOff]
                    var prefix = (firstCur == prevBase[firstOff]) ? 255 : Int(firstCur)

                    for row in 0..<subH {
                        let rowOff = (top + row) * stride + left
                        let pRow = prevBase + rowOff
                        let cRow = cBase + rowOff
                        let startX = (row == 0) ? 1 : 0

                        for x in startX..<subW {
                            let cv = cRow[x]
                            let k = (cv == pRow[x]) ? 255 : Int(cv)
                            let key = (prefix << 8) | k
                            let tag = genShift | (UInt64(key) << 12)
                            var slot = ((key &* 2654435761) >> 19) & Self.tableMask

                            var hit = false
                            while true {
                                let entry = tbl[slot]
                                if (entry >> 32) != UInt64(gen) {
                                    break
                                }
                                if (entry & ~0xFFF) == tag {
                                    prefix = Int(entry & 0xFFF)
                                    hit = true
                                    break
                                }
                                slot = (slot + 1) & Self.tableMask
                            }

                            if !hit {
                                emit(prefix, bits: codeSize)
                                if nextCode < Self.maxCodes {
                                    tbl[slot] = tag | UInt64(nextCode)
                                    if nextCode == codeLimit {
                                        codeSize += 1
                                        codeLimit <<= 1
                                    }
                                    nextCode += 1
                                } else {
                                    emit(Self.clearCode, bits: codeSize)
                                    nextCode = Self.firstFreeCode
                                    codeSize = Self.minCodeSize + 1
                                    codeLimit = 1 << codeSize
                                    gen &+= 1
                                    if gen == 0 {
                                        tbl.initialize(repeating: 0, count: Self.tableSize)
                                        gen = 1
                                    }
                                    genShift = UInt64(gen) << 32
                                }
                                prefix = k
                            }
                        }
                    }

                    generation = gen
                    emit(prefix, bits: codeSize)
                    if nextCode == codeLimit && codeSize < 12 {
                        codeSize += 1
                    }
                    emit(Self.eoiCode, bits: codeSize)
                }
            }

            if bitCount > 0 {
                if blockCount == 255 {
                    out[blockLenPos] = 255
                    blockLenPos = out.count
                    out.append(0)
                    blockCount = 0
                }
                out.append(UInt8(bitBuf & 0xFF))
                blockCount += 1
            }

            if blockCount > 0 {
                out[blockLenPos] = UInt8(blockCount)
                out.append(0x00)
            }

            return out
        }
    }

    // MARK: - Buffered GIF89a Stream Writer

    private struct BufferedGIFWriter {
        private let handle: FileHandle
        private var buffer: [UInt8] = []
        private let flushThreshold = 256 * 1024

        init(handle: FileHandle) {
            self.handle = handle
            self.buffer.reserveCapacity(flushThreshold + 65536)
        }

        mutating func writeHeader(width: Int, height: Int, colorTable: [UInt8]) throws {
            // "GIF89a"
            buffer.append(contentsOf: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
            // Logical Screen Descriptor: 256-entry Global Color Table (packed = 0xF7)
            buffer.append(UInt8(width & 0xFF))
            buffer.append(UInt8((width >> 8) & 0xFF))
            buffer.append(UInt8(height & 0xFF))
            buffer.append(UInt8((height >> 8) & 0xFF))
            buffer.append(0xF7)
            buffer.append(0x00)
            buffer.append(0x00)
            // Global Color Table (768 bytes)
            buffer.append(contentsOf: colorTable)
            // Netscape 2.0 Application Extension (infinite loop = 0)
            buffer.append(contentsOf: [
                0x21, 0xFF, 0x0B,
                0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
                0x03, 0x01, 0x00, 0x00,
                0x00
            ])
        }

        mutating func writeFrame(_ frame: EncodedFrame, delayCS: Int) throws {
            // Graphic Control Extension (disposal = 1 "Do not dispose", transparent index = 255)
            let packed: UInt8 = frame.hasTransparency ? 0x05 : 0x04
            buffer.append(contentsOf: [
                0x21, 0xF9, 0x04,
                packed,
                UInt8(delayCS & 0xFF),
                UInt8((delayCS >> 8) & 0xFF),
                255,
                0x00
            ])
            // Image Descriptor
            buffer.append(contentsOf: [
                0x2C,
                UInt8(frame.left & 0xFF), UInt8((frame.left >> 8) & 0xFF),
                UInt8(frame.top & 0xFF), UInt8((frame.top >> 8) & 0xFF),
                UInt8(frame.width & 0xFF), UInt8((frame.width >> 8) & 0xFF),
                UInt8(frame.height & 0xFF), UInt8((frame.height >> 8) & 0xFF),
                0x00
            ])
            // LZW Image Data (includes minCodeSize + sub-blocks + 0x00 terminator)
            buffer.append(contentsOf: frame.lzwData)

            if buffer.count >= flushThreshold {
                try flush()
            }
        }

        mutating func writeTrailerAndFlush() throws {
            buffer.append(0x3B)
            try flush()
        }

        private mutating func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }

    private final class UnsafeSendableBox<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }
}
