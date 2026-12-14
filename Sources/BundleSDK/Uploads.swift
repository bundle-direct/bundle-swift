import Foundation
import HTTPTypes
import OpenAPIRuntime

/// One file for `filesUploadV2`.
public struct FileUpload: Sendable {
    public var data: Data
    public var filename: String
    /// Shown instead of the name.
    public var title: String?
    /// A description of an image.
    public var altText: String?

    public init(data: Data, filename: String, title: String? = nil, altText: String? = nil) {
        self.data = data
        self.filename = filename
        self.title = title
        self.altText = altText
    }
}

extension BundleClient {
    /// files upload v2, as Slack's `filesUploadV2`: for each file, files.getUploadURLExternal → POST the bytes to
    /// `upload_url` (no token: the URL is the credential) → one files.completeUploadExternal that shares them in a
    /// channel or a thread.
    ///
    ///     try await bundle.filesUploadV2(channelID: "C123", files: [.init(data: pdf, filename: "report.pdf")], initialComment: "Q3")
    public func filesUploadV2(channelID: String, files: [FileUpload], initialComment: String? = nil, threadTs: String? = nil) async throws -> Schemas.FilesCompleteUploadExternalResponse {
        precondition((1...10).contains(files.count), "filesUploadV2: 1 to 10 files")
        var ids: [Schemas.FilesCompleteUploadExternalRequest.FilesPayloadPayload] = []
        for file in files {
            let target = try await self.files.getUploadURLExternal(.init(filename: file.filename, length: file.data.count, altTxt: file.altText))
            try await upload(file.data, to: target.uploadUrl)
            ids.append(.init(id: target.fileId, title: file.title))
        }
        return try await self.files.completeUploadExternal(.init(files: ids, channelId: channelID, initialComment: initialComment, threadTs: threadTs))
    }

    private func upload(_ data: Data, to urlString: String) async throws {
        guard let url = URL(string: urlString), let scheme = url.scheme, let host = url.host else { throw URLError(.badURL) }
        let origin = URL(string: "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")")!
        let path = url.path + (url.query.map { "?\($0)" } ?? "")
        let request = HTTPRequest(method: .post, scheme: nil, authority: nil, path: path, headerFields: [.contentType: "application/octet-stream", .userAgent: "bundle-sdk-swift/\(BundleClient.version)"])
        let transport = self.transport
        let (response, body) = try await RetryMiddleware(config: retry).intercept(request, body: HTTPBody(data), baseURL: origin, operationID: "filesUploadV2") { r, b, u in
            try await transport.send(r, body: b, baseURL: u, operationID: "filesUploadV2")
        }
        guard (200..<300).contains(response.status.code) else {
            var text: String?
            if let body { text = try? await String(collecting: body, upTo: 1 << 16) }
            throw HTTPStatusError(status: response.status.code, body: text)
        }
    }
}
