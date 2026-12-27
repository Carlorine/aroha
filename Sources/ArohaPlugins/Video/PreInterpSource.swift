import ArohaCore
import ArohaPlayer
import Foundation

/// The film as a file for `PreInterpWorker`. That one is the engine's own file and knows nothing of sign-ins, so what
/// isn't on this Mac is downloaded here.
enum PreInterpSource {
    /// `progress`: 0 … 1, at most once per percent.
    static func file(_ source: PlaybackSource, in folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if source.url.isFileURL { return source.url }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var request = URLRequest(url: source.url)
        for (name, value) in source.headers { request.setValue(value, forHTTPHeaderField: name) }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60

        let (files, done) = AsyncThrowingStream.makeStream(of: URL.self)
        let session = URLSession(configuration: configuration, delegate: Download(folder, FilmAccess(source), done, progress), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: request).resume()
        for try await file in files { return file }
        throw CancellationError()
    }

    /// The session calls it on one serial queue.
    private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let folder: URL, access: FilmAccess, done: AsyncThrowingStream<URL, Error>.Continuation
        private let progress: @Sendable (Double) -> Void
        private var shown = 0.0

        init(_ folder: URL, _ access: FilmAccess, _ done: AsyncThrowingStream<URL, Error>.Continuation, _ progress: @escaping @Sendable (Double) -> Void) {
            (self.folder, self.access, self.done, self.progress) = (folder, access, done, progress)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let answer = access.answer(challenge)
            completionHandler(answer.0, answer.1)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let part = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            guard part - shown >= 0.01 else { return }
            shown = part
            progress(part)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let response = downloadTask.response, status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                return done.finish(throwing: PreInterpWorker.PipelineError.message("下载失败（HTTP \(status)）"))
            }
            // The worker goes by the name first, then by what is inside.
            let type = URL(fileURLWithPath: response?.suggestedFilename ?? "").pathExtension
            let file = folder.appendingPathComponent("source.\(type.isEmpty ? "bin" : type)")
            do {
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: location, to: file)
                done.yield(file)
            } catch {
                done.finish(throwing: error)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            done.finish(throwing: error)
        }
    }
}
