import Foundation
import CryptoKit

/// Signature V4 for the small subset of S3 operations used by the direct destination.
/// Both the wire request and canonical request use exactly the same encoded path and query.
struct ShareS3 {
    let settings: ShareSettings
    let credentials: ShareCredentials

    private static func escape(_ string: String) -> String {
        let unreserved = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.~")
        return string.addingPercentEncoding(withAllowedCharacters: unreserved)!
    }

    static func objectURL(root: String, key: String, query: [String: String] = [:]) throws -> URL {
        let base = try ShareSettings.validatedURL(root)
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw ShareProblem("Check the object storage URL.")
        }
        let encodedKey = key.split(separator: "/").map { escape(String($0)) }.joined(separator: "/")
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        parts.percentEncodedPath += encodedKey
        if !query.isEmpty {
            parts.percentEncodedQuery = query.map { escape($0.key) + "=" + escape($0.value) }.sorted().joined(separator: "&")
        }
        guard let result = parts.url else { throw ShareProblem("Check the bucket and object prefix.") }
        return result
    }

    private func mac(_ string: String, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(string.utf8), using: SymmetricKey(data: key)))
    }

    func request(method: String, key: String, query: [String: String], body: Data?,
                 headers: [String: String], date: Date = Date()) throws -> URLRequest {
        let url = try Self.objectURL(root: settings.endpoint, key: settings.bucket + "/" + key, query: query)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: date)
        let day = String(stamp.prefix(8))
        let scope = "\(day)/\(settings.region)/s3/aws4_request"
        let digest = SHA256.hash(data: body ?? Data()).shareHex
        var values = headers
        values["host"] = url.host! + (url.port.map { ":\($0)" } ?? "")
        values["x-amz-date"] = stamp
        values["x-amz-content-sha256"] = digest
        let names = values.keys.sorted()
        let signedHeaders = names.joined(separator: ";")
        let headerBlock = names.map { "\($0):\(values[$0]!)\n" }.joined()
        let canonical = [method, url.path(percentEncoded: true), url.query(percentEncoded: true) ?? "",
                         headerBlock, signedHeaders, digest].joined(separator: "\n")
        let toSign = ["AWS4-HMAC-SHA256", stamp, scope, SHA256.hash(data: Data(canonical.utf8)).shareHex].joined(separator: "\n")
        var signingKey = Data(("AWS4" + credentials.secret).utf8)
        for value in [day, settings.region, "s3", "aws4_request"] {
            signingKey = mac(value, key: signingKey)
        }
        let signature = mac(toSign, key: signingKey).shareHex
        values["authorization"] = "AWS4-HMAC-SHA256 Credential=\(credentials.identifier)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in values { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}

private final class ShareS3Response: NSObject, XMLParserDelegate {
    var root: String?
    var uploadID = ""
    private var readingID = false

    init(_ data: Data, expected: String) throws {
        super.init()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        // S3 can return a 200 status with an embedded error while finalizing.
        guard parser.parse(), root == expected else {
            throw ShareProblem("Object storage could not finalize the upload. Check permissions and retry.", retryable: true)
        }
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if root == nil { root = elementName }
        readingID = elementName == "UploadId"
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingID { uploadID += string }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        readingID = false
    }
}

extension ShareTransfer {
    private func object(_ method: String, _ query: [String: String] = [:],
                        body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        let signer = ShareS3(settings: settings, credentials: credentials)
        let request = try signer.request(method: method, key: job.key, query: query, body: body, headers: headers)
        return try await send(request, body: body)
    }

    func abortObject() async throws {
        guard settings.destination == .s3, let id = job.uploadID else { return }
        _ = try await object("DELETE", ["uploadId": id])
    }

    func uploadObject(_ handle: FileHandle, _ size: Int) async throws {
        let publicLink = try ShareS3.objectURL(root: settings.publicBase, key: job.key)
        if !job.objectStored {
            try await storeObject(handle, size)
            try await update {
                $0.objectStored = true
                $0.uploadID = nil
                $0.etags.removeAll()
            }
        }
        // Never put an unverified or inaccessible public URL on the clipboard.
        // A failed check retries only this unauthenticated request, never the upload.
        var check = URLRequest(url: publicLink)
        check.httpMethod = "HEAD"
        do {
            _ = try await send(check, body: nil)
        } catch let failure as ShareHTTPFailure {
            throw ShareProblem("The file was uploaded but its public URL returned HTTP \(failure.code). Check the public base URL and access policy before retrying.",
                               retryable: failure.code >= 500 || failure.code == 429 || (failure.code == 404 && job.attempts < 3))
        }
        try await finish(url: publicLink, item: nil)
    }

    private func storeObject(_ handle: FileHandle, _ size: Int) async throws {
        var headers = ["content-type": mime, "x-amz-meta-lumado-id": job.id.uuidString]
        if !["image/png", "image/jpeg", "image/gif", "image/webp", "video/mp4", "video/quicktime"].contains(mime) {
            headers["content-disposition"] = "attachment"
        }
        if settings.publicACL { headers["x-amz-acl"] = "public-read" }

        if size < Self.threshold {
            _ = try await object("PUT", body: chunk(1, handle, size), headers: headers)
        } else {
            do {
                try await multipartObject(handle, size, headers)
            } catch let failure as ShareHTTPFailure where failure.code == 404 && job.uploadID != nil {
                // A dropped connection after CompleteMultipartUpload can leave a completed object.
                // Confirm its unique marker instead of guessing that this key's contents are ours.
                let stored = try? await object("HEAD")
                let marker = stored?.1.value(forHTTPHeaderField: "x-amz-meta-lumado-id")
                    ?? stored?.1.value(forHTTPHeaderField: "x-amz-meta-glint-id")
                if marker != job.id.uuidString {
                    try await update { $0.uploadID = nil; $0.etags.removeAll() }
                    throw ShareProblem("Multipart session expired. Restarting the upload.", retryable: true)
                }
            }
        }
    }

    private func multipartObject(_ handle: FileHandle, _ size: Int, _ headers: [String: String]) async throws {
        let count = (size - 1) / job.partSize + 1
        guard count <= 10_000 else { throw ShareProblem("This capture requires more than 10,000 parts.") }
        if job.uploadID == nil {
            let (data, _) = try await object("POST", ["uploads": ""], headers: headers)
            let id = try ShareS3Response(data, expected: "InitiateMultipartUploadResult").uploadID
            guard !id.isEmpty else { throw ShareProblem("Missing multipart identifier.") }
            try await update { $0.uploadID = id }
        }
        guard let id = job.uploadID else { throw ShareProblem("Missing upload session.") }
        let remaining = (1...count).filter { job.etags[$0] == nil }
        if !remaining.isEmpty {
            let concurrency = max(1, min(maxPartConcurrency, remaining.count))
            let signer = ShareS3(settings: settings, credentials: credentials)
            let key = job.key
            try await withThrowingTaskGroup(of: (Int, String).self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard nextIndex < remaining.count else { return }
                    let number = remaining[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        try Task.checkCancellation()
                        let body = try self.chunk(number, handle, size)
                        let request = try signer.request(
                            method: "PUT",
                            key: key,
                            query: ["partNumber": String(number), "uploadId": id],
                            body: body,
                            headers: ["content-type": "application/octet-stream"]
                        )
                        let (_, response) = try await self.send(request, body: body)
                        let tag = try self.extractETag(response, number: number)
                        return (number, tag)
                    }
                }
                for _ in 0..<concurrency {
                    enqueueNext()
                }
                while let (number, tag) = try await group.next() {
                    try await saveETagValue(tag, number: number)
                    enqueueNext()
                }
            }
        }

        var xml = "<CompleteMultipartUpload xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">"
        for number in 1...count {
            guard let etag = job.etags[number] else { throw ShareProblem("An upload part is missing.") }
            let value = etag.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            xml += "<Part><PartNumber>\(number)</PartNumber><ETag>\(value)</ETag></Part>"
        }
        xml += "</CompleteMultipartUpload>"
        let (data, _) = try await object("POST", ["uploadId": id], body: Data(xml.utf8), headers: ["content-type": "application/xml"])
        _ = try ShareS3Response(data, expected: "CompleteMultipartUploadResult")
    }
}
