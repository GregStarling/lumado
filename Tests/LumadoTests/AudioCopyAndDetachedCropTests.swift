import AVFoundation
import CoreGraphics
import Darwin.Mach
import Foundation
import XCTest

@testable import Lumado

final class AudioCopyAndDetachedCropTests: XCTestCase {
  private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  @discardableResult
  private func ffmpeg(_ arguments: [String]) throws -> String {
    let path = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
    guard let path else {
      throw XCTSkip("Install a full FFmpeg with lavfi for synthetic recording tests.")
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = ["-loglevel", "error", "-nostdin"] + arguments
    let pipe = Pipe()
    task.standardOutput = pipe
    try task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    XCTAssertEqual(task.terminationStatus, 0)
    return String(decoding: data, as: UTF8.self)
  }

  // MARK: - Lossless AAC Stream-Copy Fast-Path

  func testSingleTakeAlignedAACUsesFastCopyWithZeroDriftFastStartAndNoMetadata() async throws {
    let root = try folder()
    let session = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
    let video =
      "color=black:s=320x180:r=30,drawbox=color=white:t=fill:enable='eq(n,15)+eq(n,45)+eq(n,105)+eq(n,135)'"
    let audio =
      "aevalsrc='if(between(t,0.5,0.58)+between(t,1.5,1.58)+between(t,3.5,3.58)+between(t,4.5,4.58),0.5*sin(2*PI*800*t),0)':s=48000"
    try ffmpeg([
      "-f", "lavfi", "-i", video,
      "-f", "lavfi", "-i", audio,
      "-map", "0:v", "-map", "1:a",
      "-t", "5", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac", "-b:a", "192k",
      "-metadata", "title=SecretTitle",
      "-metadata", "comment=PrivateNote",
      session.part(0).path,
    ])

    let encoder = try RecordEncoder()
    let validation = try await encoder.validateParts(session.parts, options: session.options)
    XCTAssertEqual(validation, RecordEncoder.PartValidation(audioCount: 1, canCopyAudio: true))

    let output = try await encoder.finish(session, parts: session.parts)
    let bytes = try Data(contentsOf: output)
    let moov = try XCTUnwrap(bytes.range(of: Data("moov".utf8)))
    let mdat = try XCTUnwrap(bytes.range(of: Data("mdat".utf8)))
    XCTAssertLessThan(moov.lowerBound, mdat.lowerBound, "Output must have +faststart (moov < mdat)")
    XCTAssertNil(bytes.range(of: Data("SecretTitle".utf8)), "Metadata must be stripped")
    XCTAssertNil(bytes.range(of: Data("PrivateNote".utf8)), "Metadata must be stripped")

    let asset = AVURLAsset(url: output)
    let duration = try await asset.load(.duration).seconds
    XCTAssertEqual(duration, 5.0, accuracy: 0.1)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(audioTracks.count, 1)
    let audioFmt = try await XCTUnwrap(audioTracks.first).load(.formatDescriptions).first
    XCTAssertEqual(audioFmt?.mediaSubType.rawValue, kAudioFormatMPEG4AAC)

    // Verify A/V sync across all 4 flash/tone cues.
    let white =
      "signalstats,metadata=mode=select:key=lavfi.signalstats.YAVG:value=128:function=greater,"
      + "metadata=mode=print:key=lavfi.signalstats.YAVG:file=-"
    let tones = "silencedetect=n=-30dB:d=0.12,ametadata=mode=print:key=lavfi.silence_end:file=-"
    let frames = try ffmpeg(["-i", output.path, "-an", "-vf", white, "-f", "null", "-"])
    let sound = try ffmpeg(["-i", output.path, "-vn", "-af", tones, "-f", "null", "-"])
    let flashes = frames.split(separator: "\n").filter { $0.hasPrefix("frame:") }
      .compactMap { Double($0.split(separator: ":").last ?? "") }
    let beeps = sound.split(separator: "\n").filter { $0.hasPrefix("lavfi.silence_end=") }
      .compactMap { Double($0.dropFirst("lavfi.silence_end=".count)) }
    XCTAssertEqual(flashes.count, 4)
    XCTAssertEqual(beeps.count, 4)
    let worst = try XCTUnwrap(zip(flashes, beeps).map { abs($0 - $1) }.max())
    XCTAssertLessThanOrEqual(worst, 1.0 / 30.0)
  }

  func testLateStartAudioFallsBackCleanlyAndPreservesSync() async throws {
    let root = try folder()
    let session = try RecordSession.create(in: root, options: RecordOptions(microphone: true))
    let video =
      "color=black:s=320x180:r=30,drawbox=color=white:t=fill:enable='eq(n,45)+eq(n,105)'"
    // Audio starts 250ms late via -itsoffset 0.25, so tones at media t=1.25 and t=3.25 align with t=1.50 and t=3.50.
    let mic =
      "aevalsrc='if(between(t,1.25,1.33)+between(t,3.25,3.33),0.5*sin(2*PI*660*t),0)':s=48000"
    try ffmpeg([
      "-f", "lavfi", "-i", video,
      "-itsoffset", "0.25", "-f", "lavfi", "-i", mic,
      "-map", "0:v", "-map", "1:a",
      "-t", "5", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac",
      session.part(0).path,
    ])

    let encoder = try RecordEncoder()
    let validation = try await encoder.validateParts(session.parts, options: session.options)
    XCTAssertEqual(validation, RecordEncoder.PartValidation(audioCount: 1, canCopyAudio: false))

    let output = try await encoder.finish(session, parts: session.parts)
    let white =
      "signalstats,metadata=mode=select:key=lavfi.signalstats.YAVG:value=128:function=greater,"
      + "metadata=mode=print:key=lavfi.signalstats.YAVG:file=-"
    let tones = "silencedetect=n=-30dB:d=0.12,ametadata=mode=print:key=lavfi.silence_end:file=-"
    let frames = try ffmpeg(["-i", output.path, "-an", "-vf", white, "-f", "null", "-"])
    let sound = try ffmpeg(["-i", output.path, "-vn", "-af", tones, "-f", "null", "-"])
    let flashes = frames.split(separator: "\n").filter { $0.hasPrefix("frame:") }
      .compactMap { Double($0.split(separator: ":").last ?? "") }
    let beeps = sound.split(separator: "\n").filter { $0.hasPrefix("lavfi.silence_end=") }
      .compactMap { Double($0.dropFirst("lavfi.silence_end=".count)) }
    XCTAssertEqual(flashes.count, 2)
    XCTAssertEqual(beeps.count, 2)
    let worst = try XCTUnwrap(zip(flashes, beeps).map { abs($0 - $1) }.max())
    XCTAssertLessThanOrEqual(worst, 1.0 / 30.0)
  }

  func testNonAACAudioFallsBackCleanly() async throws {
    let root = try folder()
    let session = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
    try ffmpeg([
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
      "-map", "0:v", "-map", "1:a",
      "-t", "2", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "alac",
      session.part(0).path,
    ])

    let encoder = try RecordEncoder()
    let validation = try await encoder.validateParts(session.parts, options: session.options)
    XCTAssertEqual(validation, RecordEncoder.PartValidation(audioCount: 1, canCopyAudio: false))

    let output = try await encoder.finish(session, parts: session.parts)
    let asset = AVURLAsset(url: output)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    XCTAssertEqual(audioTracks.count, 1)
    let fmt = try await XCTUnwrap(audioTracks.first).load(.formatDescriptions).first
    XCTAssertEqual(fmt?.mediaSubType.rawValue, kAudioFormatMPEG4AAC)
  }

  func testMultiPartDualTrackAndDurationMismatchNeverCopyAudio() async throws {
    let root = try folder()
    let encoder = try RecordEncoder()

    // 1. Multi-part 1-audio recording must never use audio stream-copy.
    let multi = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
    try ffmpeg([
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=500:sample_rate=48000",
      "-t", "2", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac", multi.part(0).path,
    ])
    try FileManager.default.copyItem(at: multi.part(0), to: multi.part(1))
    let multiVal = try await encoder.validateParts(multi.parts, options: multi.options)
    XCTAssertEqual(multiVal, RecordEncoder.PartValidation(audioCount: 1, canCopyAudio: false))
    let multiOut = try await encoder.finish(multi, parts: multi.parts)
    let multiDur = try await AVURLAsset(url: multiOut).load(.duration).seconds
    XCTAssertEqual(multiDur, 4.0, accuracy: 0.15)

    // 2. Single-part 2-track audio recording must mix rather than copy.
    let dual = try RecordSession.create(
      in: root, options: RecordOptions(systemAudio: true, microphone: true))
    try ffmpeg([
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=500:sample_rate=48000",
      "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=48000",
      "-map", "0:v", "-map", "1:a", "-map", "2:a",
      "-t", "2", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac", dual.part(0).path,
    ])
    let dualVal = try await encoder.validateParts(dual.parts, options: dual.options)
    XCTAssertEqual(dualVal, RecordEncoder.PartValidation(audioCount: 2, canCopyAudio: false))
    let dualOut = try await encoder.finish(dual, parts: dual.parts)
    let dualAudio = try await AVURLAsset(url: dualOut).loadTracks(withMediaType: .audio)
    XCTAssertEqual(dualAudio.count, 1)

    // 3. Duration mismatch (> 0.05s) must fall back cleanly.
    let shortAudio = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
    try ffmpeg([
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30:duration=2",
      "-f", "lavfi", "-i", "sine=frequency=500:sample_rate=48000:duration=1.4",
      "-map", "0:v", "-map", "1:a",
      "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac", shortAudio.part(0).path,
    ])
    let shortVal = try await encoder.validateParts(shortAudio.parts, options: shortAudio.options)
    XCTAssertEqual(shortVal, RecordEncoder.PartValidation(audioCount: 1, canCopyAudio: false))
    let shortOut = try await encoder.finish(shortAudio, parts: shortAudio.parts)
    let shortPlayable = try await AVURLAsset(url: shortOut).load(.isPlayable)
    XCTAssertTrue(shortPlayable)
  }

  func testFastCopyErrorFallsBackTransparentlyToResamplePipeline() async throws {
    let root = try folder()
    let session = try RecordSession.create(in: root, options: RecordOptions(systemAudio: true))
    try ffmpeg([
      "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=30",
      "-f", "lavfi", "-i", "sine=frequency=600:sample_rate=48000",
      "-t", "2", "-c:v", "libx264", "-preset", "ultrafast", "-threads", "2",
      "-c:a", "aac", session.part(0).path,
    ])

    let realHelper = try XCTUnwrap(RecordEncoder.availableHelper)
    let wrapper = root.appendingPathComponent("fail-copy-ffmpeg.sh")
    let logFile = root.appendingPathComponent("invocations.log")
    let script = """
      #!/bin/sh
      echo "$@" >> "\(logFile.path)"
      for arg in "$@"; do
        last="$arg"
      done
      case " $* " in
        *" -c:a copy "*)
          # Simulate a partial output left behind before exiting non-zero.
          printf 'partial' > "$last"
          exit 1
          ;;
      esac
      exec "\(realHelper.path)" "$@"
      """
    try script.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

    let encoder = try RecordEncoder(executable: wrapper)
    let validation = try await encoder.validateParts(session.parts, options: session.options)
    XCTAssertTrue(validation.canCopyAudio)

    let output = try await encoder.finish(session, parts: session.parts)
    let asset = AVURLAsset(url: output)
    let playable = try await asset.load(.isPlayable)
    XCTAssertTrue(playable)
    let dur = try await asset.load(.duration).seconds
    XCTAssertEqual(dur, 2.0, accuracy: 0.15)

    let calls = try String(contentsOf: logFile, encoding: .utf8)
      .split(separator: "\n")
    XCTAssertEqual(calls.count, 2, "Expected fast-copy attempt followed by resample fallback")
    XCTAssertTrue(calls[0].contains("-c:a copy"))
    XCTAssertTrue(calls[1].contains("aresample="))
  }

  // MARK: - Detached CGImage.croppedDetached(to:)

  private func makePatternImage(
    width: Int,
    height: Int,
    bitsPerComponent: Int = 8,
    bitsPerPixel: Int = 32,
    space: CGColorSpace,
    bitmapInfo: CGBitmapInfo,
    decode: [CGFloat]? = nil
  ) throws -> CGImage {
    let bytesPerPixel = bitsPerPixel / 8
    let bpr = width * bytesPerPixel
    var bytes = [UInt8](repeating: 0, count: bpr * height)
    for y in 0..<height {
      for x in 0..<width {
        let base = y * bpr + x * bytesPerPixel
        for c in 0..<bytesPerPixel {
          bytes[base + c] = UInt8((x &* 31 &+ y &* 17 &+ c &* 53) & 0xFF)
        }
      }
    }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
    return try XCTUnwrap(
      CGImage(
        width: width,
        height: height,
        bitsPerComponent: bitsPerComponent,
        bitsPerPixel: bitsPerPixel,
        bytesPerRow: bpr,
        space: space,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: decode,
        shouldInterpolate: true,
        intent: .defaultIntent
      ))
  }

  private func renderRGBA(_ image: CGImage) throws -> [UInt8] {
    let bpr = image.width * 4
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: bpr, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.interpolationQuality = .none
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: ptr, count: bpr * image.height))
  }

  private func maxByteDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
    XCTAssertEqual(a.count, b.count)
    var worst = 0
    for i in 0..<min(a.count, b.count) {
      let d = abs(Int(a[i]) - Int(b[i]))
      if d > worst { worst = d }
    }
    return worst
  }

  func testCroppedDetachedPixelParityAcrossColorSpacesFormatsAndEdgeCases() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let gray = CGColorSpaceCreateDeviceGray()

    let formats: [(String, Int, Int, CGColorSpace, CGBitmapInfo)] = [
      ("sRGB RGBA", 8, 32, srgb, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)),
      (
        "Display P3 BGRA", 8, 32, p3,
        CGBitmapInfo(
          rawValue: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue)
      ),
      ("Grayscale 8-bit", 8, 8, gray, CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)),
      (
        "sRGB 16-bit RGBA", 16, 64, srgb,
        CGBitmapInfo(
          rawValue: CGBitmapInfo.byteOrder16Little.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue)
      ),
    ]

    let rect = CGRect(x: 37, y: 53, width: 111, height: 89)
    for (name, bpc, bpp, space, info) in formats {
      let src = try makePatternImage(
        width: 512, height: 384, bitsPerComponent: bpc, bitsPerPixel: bpp, space: space,
        bitmapInfo: info)
      let ref = try XCTUnwrap(src.cropping(to: rect))
      let detached = try XCTUnwrap(src.croppedDetached(to: rect))

      XCTAssertEqual(detached.width, ref.width, name)
      XCTAssertEqual(detached.height, ref.height, name)
      XCTAssertEqual(detached.bitsPerComponent, ref.bitsPerComponent, name)
      XCTAssertEqual(detached.bitsPerPixel, ref.bitsPerPixel, name)
      XCTAssertEqual(detached.bitmapInfo, ref.bitmapInfo, name)
      XCTAssertEqual(detached.colorSpace?.name, ref.colorSpace?.name, name)
      XCTAssertEqual(detached.bytesPerRow, ref.width * (bpp / 8), "\(name) must have tight row stride")

      let detachedData = try XCTUnwrap(detached.dataProvider?.data) as Data
      XCTAssertEqual(detachedData.count, detached.height * detached.bytesPerRow, name)
      XCTAssertEqual(maxByteDiff(try renderRGBA(detached), try renderRGBA(ref)), 0, name)
    }

    // Odd coordinates and out-of-bounds clamping match CGImage.cropping(to:) exactly.
    let src = try makePatternImage(
      width: 512, height: 384, space: srgb,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
    let oddRect = CGRect(x: -13.4, y: 311.7, width: 123.6, height: 150.2)
    let oddRef = try XCTUnwrap(src.cropping(to: oddRect))
    let oddDetached = try XCTUnwrap(src.croppedDetached(to: oddRect))
    XCTAssertEqual(oddDetached.width, oddRef.width)
    XCTAssertEqual(oddDetached.height, oddRef.height)
    XCTAssertEqual(maxByteDiff(try renderRGBA(oddDetached), try renderRGBA(oddRef)), 0)

    // Cropped-of-cropped detaches cleanly even when the second crop is >75% of the first crop.
    let firstCrop = try XCTUnwrap(src.cropping(to: CGRect(x: 40, y: 40, width: 120, height: 100)))
    let secondRect = CGRect(x: 5, y: 5, width: 110, height: 90)
    let nestedRef = try XCTUnwrap(firstCrop.cropping(to: secondRect))
    let nestedDetached = try XCTUnwrap(firstCrop.croppedDetached(to: secondRect))
    XCTAssertEqual(nestedDetached.bytesPerRow, 110 * 4)
    XCTAssertEqual(maxByteDiff(try renderRGBA(nestedDetached), try renderRGBA(nestedRef)), 0)

    // Custom decode array exercises context fallback and still detaches cleanly.
    let decodedSrc = try makePatternImage(
      width: 512, height: 384, space: srgb,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      decode: [1, 0, 1, 0, 1, 0, 0, 1])
    let decRef = try XCTUnwrap(decodedSrc.cropping(to: rect))
    let decDetached = try XCTUnwrap(decodedSrc.croppedDetached(to: rect))
    XCTAssertEqual(decDetached.width, decRef.width)
    XCTAssertEqual(decDetached.height, decRef.height)
    XCTAssertLessThan(decDetached.bytesPerRow, decodedSrc.bytesPerRow)
    XCTAssertEqual(maxByteDiff(try renderRGBA(decDetached), try renderRGBA(decRef)), 0)

    // Above threshold (>= 75% of source area) keeps zero-copy fast path.
    let largeRect = CGRect(x: 0, y: 0, width: 480, height: 360)
    let largeCrop = try XCTUnwrap(src.croppedDetached(to: largeRect))
    XCTAssertEqual(largeCrop.bytesPerRow, src.bytesPerRow)
  }

  @MainActor func testRegionCropArtworkRenderAndScrollPreviewStripDetachBackingStore() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let big = try makePatternImage(
      width: 2000, height: 1500, space: srgb,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))

    let box = CGRect(x: 0.1, y: 0.2, width: 0.15, height: 0.12)
    let regionCrop = try Region(display: 1, rect: box).crop(big)
    let refCrop = try XCTUnwrap(big.cropping(to: box.imagePixels(in: big)))
    XCTAssertEqual(regionCrop.width, refCrop.width)
    XCTAssertEqual(regionCrop.height, refCrop.height)
    XCTAssertEqual(regionCrop.bytesPerRow, regionCrop.width * 4)
    XCTAssertEqual(maxByteDiff(try renderRGBA(regionCrop), try renderRGBA(refCrop)), 0)

    let artworkCrop = try Artwork(crop: box).render(big)
    XCTAssertEqual(artworkCrop.bytesPerRow, artworkCrop.width * 4)
    XCTAssertEqual(maxByteDiff(try renderRGBA(artworkCrop), try renderRGBA(refCrop)), 0)

    let tallScroll = try makePatternImage(
      width: 400, height: 4000, space: srgb,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
    let strip = ScrollSession.previewStrip(from: tallScroll)
    let stripData = try XCTUnwrap(strip.dataProvider?.data) as Data
    XCTAssertEqual(strip.width, 400)
    XCTAssertLessThan(strip.height, 600)
    XCTAssertEqual(stripData.count, strip.height * strip.width * 4)
  }

  private func physFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.phys_footprint) / (1024 * 1024)
  }

  func testCroppedDetachedReleasesLargeParentBuffers() throws {
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let w = 4096
    let h = 2304
    let bpr = w * 4
    var crops = [CGImage]()
    let beforeMB = physFootprintMB()

    for idx in 0..<6 {
      autoreleasepool {
        // Fill with non-compressible pseudo-random bytes so macOS memory compression cannot hide retention.
        let total = bpr * h
        let raw = malloc(total)!
        let u64 = raw.assumingMemoryBound(to: UInt64.self)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15 ^ UInt64(idx &+ 1)
        for i in 0..<(total / 8) {
          state ^= state << 13
          state ^= state >> 7
          state ^= state << 17
          u64[i] = state
        }
        let provider = CGDataProvider(
          dataInfo: nil, data: raw, size: total,
          releaseData: { _, ptr, _ in free(UnsafeMutableRawPointer(mutating: ptr)) })!
        let parent = CGImage(
          width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
          space: srgb,
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        if let crop = parent.croppedDetached(to: CGRect(x: 100, y: 100, width: 400, height: 300)) {
          crops.append(crop)
        }
      }
    }

    let afterMB = physFootprintMB()
    XCTAssertEqual(crops.count, 6)
    for crop in crops {
      XCTAssertEqual(crop.bytesPerRow, 400 * 4)
      let data = try XCTUnwrap(crop.dataProvider?.data) as Data
      XCTAssertEqual(data.count, 400 * 300 * 4)
    }
    // 6 raw parents would retain ~216 MB; detached crops are ~2.7 MB total.
    XCTAssertLessThan(afterMB - beforeMB, 40.0)
  }
}
