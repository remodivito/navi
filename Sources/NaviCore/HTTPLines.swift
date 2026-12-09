import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession off Apple platforms (Windows, Linux)
#endif

/// An HTTP response read line by line as it arrives (server-sent events).
///
/// Apple's Foundation has `URLSession.bytes(for:)`; the open-source Foundation
/// on Windows and Linux doesn't, so there a data delegate splits the stream
/// into lines itself. Either way the caller sees the status, then the lines.
public enum HTTPLines {
    public static func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, Error>) {
        #if canImport(Darwin)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let lines = AsyncThrowingStream<String, Error> { out in
            let task = Task {
                do {
                    for try await line in bytes.lines { out.yield(line) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
        return (status, lines)
        #else
        let reader = LineReader()
        let status = try await reader.start(request)
        return (status, reader.lines)
        #endif
    }
}

#if !canImport(Darwin)
/// Splits a streaming response into lines as its data arrives.
private final class LineReader: NSObject, URLSessionDataDelegate {
    private var out: AsyncThrowingStream<String, Error>.Continuation!
    let lines: AsyncThrowingStream<String, Error>
    private var started: CheckedContinuation<Int, Error>?
    private var buffer = Data()
    private var session: URLSession?

    override init() {
        var c: AsyncThrowingStream<String, Error>.Continuation!
        lines = AsyncThrowingStream { c = $0 }
        super.init()
        out = c
    }

    func start(_ request: URLRequest) async throws -> Int {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
        self.session = session
        out.onTermination = { [weak session] _ in session?.invalidateAndCancel() }
        return try await withCheckedThrowingContinuation { c in
            queue.addOperation {
                self.started = c
                session.dataTask(with: request).resume()
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        started?.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0)
        started = nil
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<nl]
            if line.last == 0x0D { line = line.dropLast() }
            out.yield(String(decoding: line, as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            started?.resume(throwing: error)
            started = nil
            out.finish(throwing: error)
        } else {
            if !buffer.isEmpty { out.yield(String(decoding: buffer, as: UTF8.self)) }
            out.finish()
        }
        buffer = Data()
        session.finishTasksAndInvalidate()
    }
}
#endif
