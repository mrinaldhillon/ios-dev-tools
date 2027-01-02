public import Foundation
import ToolKit

/// What came back: the HTTP status, and the body unless it went to a file.
public struct Reply: Sendable {
    public let status: Int, body: Data
    public init(status: Int, body: Data = Data()) { self.status = status; self.body = body }
}

/// Sends one request and answers with what came back, of at most `most` bytes and within `seconds`; into `file` when one is named.
/// Tests pass a stand-in.
public typealias Fetch = @Sendable (_ request: URLRequest, _ most: Int, _ seconds: TimeInterval, _ file: URL?) throws -> Reply

public enum Web {
    public static func fetch(_ request: URLRequest, most: Int, seconds: TimeInterval, into file: URL?) throws -> Reply {
        try fetch(request, most: most, seconds: seconds, into: file, settings: .ephemeral)
    }

    static func fetch(_ request: URLRequest, most: Int, seconds: TimeInterval, into file: URL?, settings: URLSessionConfiguration) throws -> Reply {
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = seconds
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.httpAdditionalHeaders = ["User-Agent": "ios-cloud"]
        var request = request
        request.timeoutInterval = min(30, seconds)
        let transfer = Transfer(most: most, into: try file.map(FileHandle.init(forWritingTo:)))
        let session = URLSession(configuration: settings, delegate: transfer, delegateQueue: nil)
        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()
        transfer.done.wait()
        // The host alone: a download link lets whoever holds it download.
        if let refusal = transfer.refusal { throw Refusal("\(request.url?.host() ?? "")\(refusal)") }
        return Reply(status: transfer.status, body: transfer.body)
    }

    /// Its delegate's calls come one after another, and `done` is signalled after the last.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let most: Int, file: FileHandle?, done = DispatchSemaphore(value: 0)
        var status = 0, body = Data(), got = 0, refusal: String?

        init(most: Int, into file: FileHandle?) { self.most = most; self.file = file }

        /// A request that carries a token is never sent on. One without goes on, over https only.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            if task.originalRequest?.value(forHTTPHeaderField: "Authorization") == nil, request.url?.scheme == "https" { return completionHandler(request) }
            refusal = " sends on to another address, which is not followed"
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if response.expectedContentLength > most { refusal = refusal ?? tooLong }
            completionHandler(refusal == nil ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            got += data.count
            if got > most { refusal = refusal ?? tooLong }
            if refusal == nil {
                do { if let file { try file.write(contentsOf: data) } else { body += data } } catch { refusal = ": \(error.localizedDescription)" }
            }
            if refusal != nil { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error { refusal = refusal ?? ": \(error.localizedDescription)" }
            try? file?.close()
            done.signal()
        }

        private var tooLong: String { ": the answer is over the limit of \(size(most))" }
    }
}

/// A number of bytes, for a person.
func size(_ bytes: Int) -> String {
    bytes < 1 << 10 ? "\(bytes) bytes" : bytes < 1 << 20 ? "\(bytes >> 10) KB" : "\(bytes >> 20) MB"
}
