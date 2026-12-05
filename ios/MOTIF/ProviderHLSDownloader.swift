import AVFoundation
import Foundation

/// Bridges AVFoundation's delegate-based HLS download into async/await.
/// The downloaded `.movpkg` is intentionally left where AVFoundation put it;
/// `MediaCache` stores that location instead of moving it.
final class ProviderHLSDownloader: NSObject {
    static let shared = ProviderHLSDownloader()

    private struct Pending {
        let continuation: CheckedContinuation<URL, Error>
        var location: URL?
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var session: AVAssetDownloadURLSession?

    func download(url: URL, title: String) async throws -> URL {
        let session = makeSession()
        let asset = AVURLAsset(url: url)
        guard let task = session.makeAssetDownloadTask(
            asset: asset,
            assetTitle: title,
            assetArtworkData: nil,
            options: nil
        ) else {
            throw ProviderError.unavailable("Could not start the HLS download.")
        }

        return try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    lock.lock()
                    pending[task.taskIdentifier] = Pending(
                        continuation: continuation,
                        location: nil
                    )
                    lock.unlock()
                    task.resume()
                }
            },
            onCancel: {
                task.cancel()
            }
        )
    }

    private func makeSession() -> AVAssetDownloadURLSession {
        if let session { return session }

        let configuration = URLSessionConfiguration.background(
            withIdentifier: "com.example.motif.provider-hls"
        )
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        configuration.isDiscretionary = false

        let session = AVAssetDownloadURLSession(
            configuration: configuration,
            assetDownloadDelegate: self,
            delegateQueue: .main
        )
        self.session = session
        return session
    }

    private func finish(taskIdentifier: Int, error: Error?) {
        lock.lock()
        let item = pending.removeValue(forKey: taskIdentifier)
        lock.unlock()

        guard let item else { return }

        if let error {
            if let location = item.location {
                try? FileManager.default.removeItem(at: location)
            }
            item.continuation.resume(throwing: error)
            return
        }

        guard let location = item.location else {
            item.continuation.resume(
                throwing: ProviderError.unavailable("The HLS download finished without a file.")
            )
            return
        }
        item.continuation.resume(returning: location)
    }
}

extension ProviderHLSDownloader: AVAssetDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        if var item = pending[assetDownloadTask.taskIdentifier] {
            item.location = location
            pending[assetDownloadTask.taskIdentifier] = item
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        finish(taskIdentifier: task.taskIdentifier, error: error)
    }
}
