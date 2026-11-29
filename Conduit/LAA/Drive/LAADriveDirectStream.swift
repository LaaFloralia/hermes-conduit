#if LAA_BUILD
import Foundation

/// A Bridge grant to play one Drive audio or video file straight from Google:
/// the Drive API media URL and a token limited to drive.readonly (about an
/// hour). Playback bytes then never pass through the Mac running the Bridge.
struct LAADriveStreamGrant: Decodable, Equatable, Sendable {
    let url: URL
    let token: String
    let expiresIn: Int
    let size: Int64
    let mimeType: String
    let version: String?

    private static let allowedHosts: Set<String> = ["www.googleapis.com"]

    func isValid(for id: String) -> Bool {
        guard url.scheme == "https", let host = url.host, Self.allowedHosts.contains(host), url.port == nil,
              url.user == nil, url.password == nil, url.path == "/drive/v3/files/\(id)",
              !token.isEmpty, token.utf8.count <= 4096, !token.contains(where: \.isWhitespace),
              (60...4000).contains(expiresIn), size > 0,
              mimeType.hasPrefix("video/") || mimeType.hasPrefix("audio/") else { return false }
        return version.map(LAADrivePaths.validVersion) ?? true
    }
}

enum LAADriveDirectError: Error, Equatable {
    /// Google refused the token (expired or revoked): ask the Bridge again.
    case unauthorized
    /// A dropped connection or a server error: resume from the current offset.
    case transient
    /// Anything else: let the Bridge serve the rest.
    case unavailable
}

extension LAABridgeClient {
    func driveStreamGrant(id: String, account: LAADriveAccountID, credentials: LAABridgeCredentials) async throws -> LAADriveStreamGrant {
        let path = try LAADrivePaths.stream(id, account: account)
        let response: LAABridgeResponse<LAADriveStreamGrant> = try await request(method: "GET", path: path,
                                                                                credentials: credentials, timeout: 15)
        guard response.data.isValid(for: id) else { throw LAABridgeError.invalidResponse }
        return response.data
    }
}

enum LAADriveDirectStream {
    /// No cache, no cookies: the token travels only in this request's header.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    private enum Event: Sendable { case response(HTTPURLResponse), data(Data) }

    /// Hands bytes over in batches so the main queue (the resource loader's)
    /// wakes a few times a second, not for every network packet.
    private final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let continuation: AsyncThrowingStream<Event, Error>.Continuation
        private let flushSize: Int
        private var buffer = Data()

        init(_ continuation: AsyncThrowingStream<Event, Error>.Continuation, flushSize: Int) {
            self.continuation = continuation
            self.flushSize = flushSize
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                continuation.finish(throwing: LAADriveDirectError.unavailable)
                completionHandler(.cancel)
                return
            }
            continuation.yield(.response(http))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            buffer.append(data)
            guard buffer.count >= flushSize else { return }
            continuation.yield(.data(buffer))
            buffer = Data()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if !buffer.isEmpty { continuation.yield(.data(buffer)); buffer = Data() }
            if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        }

        /// Google may hand the download to its content host; never carry the
        /// token anywhere else.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.port == nil, url.user == nil,
                  let host = url.host, ["www.googleapis.com", "content.googleapis.com", "drive.usercontent.google.com"].contains(host),
                  let original = task.originalRequest else {
                completionHandler(nil)
                return
            }
            var next = request
            next.setValue(original.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
            next.setValue(original.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
            completionHandler(next)
        }
    }

    /// Streams bytes `from..<to` of the grant's media into `deliver`, in order.
    /// Returns early, without throwing, when the caller's task is cancelled.
    @MainActor
    static func stream(grant: LAADriveStreamGrant, from: Int64, to: Int64, deliver: (Data) -> Void) async throws {
        guard from >= 0, from < to, to <= grant.size else { throw LAADriveDirectError.unavailable }
        var request = URLRequest(url: grant.url)
        request.setValue("Bearer \(grant.token)", forHTTPHeaderField: "Authorization")
        request.setValue("bytes=\(from)-\(to - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let flushSize = to - from <= 64 * 1024 ? Int(to - from) : 256 * 1024
        let events = AsyncThrowingStream<Event, Error> { continuation in
            let loader = Loader(continuation, flushSize: flushSize)
            let task = session.dataTask(with: request)
            task.delegate = loader
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
        var expected = from
        var validated = false
        do {
            for try await event in events {
                if Task.isCancelled { return }
                switch event {
                case .response(let http):
                    switch http.statusCode {
                    case 206:
                        guard let header = http.value(forHTTPHeaderField: "Content-Range"),
                              let range = LAABridgeClient.parseDriveRange(header), range.start == from,
                              range.total == grant.size, range.end < to else { throw LAADriveDirectError.unavailable }
                    case 200 where from == 0 && to == grant.size:
                        break
                    case 401, 403:
                        throw LAADriveDirectError.unauthorized
                    case 408, 429, 500...599:
                        throw LAADriveDirectError.transient
                    default:
                        throw LAADriveDirectError.unavailable
                    }
                    validated = true
                case .data(let chunk):
                    guard validated else { throw LAADriveDirectError.unavailable }
                    let room = to - expected
                    let piece = Int64(chunk.count) > room ? chunk.prefix(Int(room)) : chunk
                    if !piece.isEmpty { deliver(piece) }
                    expected += Int64(piece.count)
                    if expected >= to { return }
                }
            }
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { return }
            throw LAADriveDirectError.transient
        }
        if Task.isCancelled { return }
        guard validated else { throw LAADriveDirectError.unavailable }
    }
}
#endif
