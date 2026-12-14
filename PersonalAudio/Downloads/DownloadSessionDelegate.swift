import Foundation

/// Receives background URLSession callbacks (on URLSession's own queue) and forwards them to
/// the main-actor DownloadManager. Finished files are moved into place here, synchronously,
/// because the temporary file is deleted as soon as the callback returns.
nonisolated final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: (@Sendable (DownloadTaskInfo, Int64, Int64) -> Void)?
    var onFinished: (@Sendable (DownloadTaskInfo, _ statusCode: Int?, _ error: String?, _ cancelled: Bool) -> Void)?
    var onBackgroundEventsFinished: (@Sendable () -> Void)?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let info = DownloadTaskInfo(encoded: downloadTask.taskDescription) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode
        var failure: String?
        if let status, (200..<300).contains(status) {
            let destination = DownloadPaths.directory(for: info.itemId).appending(path: info.fileName)
            do {
                let fileManager = FileManager.default
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if DownloadPaths.fileExists(destination) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.moveItem(at: location, to: destination)
            } catch {
                failure = error.localizedDescription
            }
        }
        onFinished?(info, status, failure, false)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let info = DownloadTaskInfo(encoded: task.taskDescription) else { return }
        let cancelled = (error as? URLError)?.code == .cancelled
        onFinished?(info, nil, error.localizedDescription, cancelled)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let info = DownloadTaskInfo(encoded: downloadTask.taskDescription) else { return }
        onProgress?(info, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onBackgroundEventsFinished?()
    }
}

/// Holds the completion handler iOS gives us when it relaunches the app for background
/// download events.
enum BackgroundDownloadEvents {
    static var completionHandler: (() -> Void)?
}
