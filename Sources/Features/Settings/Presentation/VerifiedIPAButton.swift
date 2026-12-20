import SwiftUI
import CryptoKit

struct VerifiedIPAButton: View {
    let update: CloudAppUpdateInfo
    @State private var file: URL?
    @State private var job: Task<Void, Never>?
    @State private var error = false

    var body: some View {
        if update.sha256.count == 64, let url = update.primaryActionURL,
           url.absoluteString == update.downloadURL, url.pathExtension.lowercased() == "ipa" {
            VStack(alignment: .leading) {
                if let file {
                    CompatibleFileShareButton(item: file) {
                        Label(L10n.tr("Lưu IPA đã xác minh", "Save verified IPA"), systemImage: "square.and.arrow.up")
                    }
                } else if let job {
                    HStack {
                        ProgressView()
                        Button(L10n.tr("Hủy", "Cancel")) { job.cancel() }
                    }
                } else {
                    Button(L10n.tr("Tải và kiểm tra SHA-256", "Download and verify SHA-256")) {
                        error = false
                        job = Task {
                            defer { job = nil }
                            do {
                                let local = try await Self.download(url, digest: update.sha256)
                                if Task.isCancelled { try? FileManager.default.removeItem(at: local) }
                                else { file = local }
                            } catch { self.error = !Task.isCancelled }
                        }
                    }
                }
                if error {
                    Text(L10n.tr("Không thể tải hoặc xác minh IPA.", "Could not download or verify IPA.")).foregroundColor(.red)
                }
            }.onDisappear {
                job?.cancel()
                if let file { try? FileManager.default.removeItem(at: file) }
                file = nil
            }
        }
    }

    nonisolated private static func download(_ url: URL, digest: String) async throws -> URL {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (tmp, response) = try await session.download(from: url, delegate: IPALimit())
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https" else { throw URLError(.badServerResponse) }
        let handle = try FileHandle(forReadingFrom: tmp)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            if size == 0 && !chunk.starts(with: [0x50,0x4b,3,4]) { throw URLError(.cannotDecodeRawData) }
            size += chunk.count
            guard size <= IPALimit.bytes else { throw URLError(.dataLengthExceedsMaximum) }
            hash.update(data: chunk)
        }
        guard size > 0, hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest.lowercased() else {
            throw URLError(.cannotDecodeRawData)
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("3012-\(UUID().uuidString).ipa")
        try FileManager.default.moveItem(at: tmp, to: target)
        return target
    }
}

private final class IPALimit: NSObject, URLSessionDownloadDelegate {
    static let bytes = 512 * 1024 * 1024
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > Self.bytes || totalBytesExpectedToWrite > Self.bytes { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(CloudBootstrapCore.isStrictPublicHTTPSURL(request.url?.absoluteString ?? "") ? request : nil)
    }
}
