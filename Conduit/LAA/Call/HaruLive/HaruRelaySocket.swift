#if LAA_BUILD
import Foundation

@MainActor
protocol HaruRelaySocket: AnyObject {
    var onOpen: (@MainActor () -> Void)? { get set }
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
    func serverClose(within timeout: Duration) async -> GeminiLiveServerClose?
}

extension HaruRelaySocket {
    var onOpen: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    func serverClose(within timeout: Duration) async -> GeminiLiveServerClose? { nil }
}

private final class HaruRelaySocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedClose: GeminiLiveServerClose?
    private var refusedRedirectStatus: Int?
    var onDidOpen: (@Sendable () -> Void)?

    var serverClose: GeminiLiveServerClose? {
        lock.lock()
        defer { lock.unlock() }
        return recordedClose
    }

    var redirectStatus: Int? {
        lock.lock()
        defer { lock.unlock() }
        return refusedRedirectStatus
    }

    // Refuse redirects so Authorization: Bearer is never forwarded to another origin.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        refusedRedirectStatus = response.statusCode
        lock.unlock()
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        onDidOpen?()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        lock.lock()
        recordedClose = GeminiLiveServerClose(code: closeCode.rawValue, reason: text, isHTTPStatus: false)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let http = task.response as? HTTPURLResponse, http.statusCode != 101 else { return }
        lock.lock()
        if recordedClose == nil {
            recordedClose = GeminiLiveServerClose(code: http.statusCode, reason: "", isHTTPStatus: true)
        }
        lock.unlock()
    }
}

/// Hardened ephemeral binary WebSocket to the Haru Cloudflare relay (`/v1/client`).
/// Sends `Authorization: Bearer <token>` in headers only; disables caches, cookies, credentials, and redirects.
@MainActor
final class URLSessionHaruRelaySocket: HaruRelaySocket {
    var onOpen: (@MainActor () -> Void)?
    private let delegate = HaruRelaySocketDelegate()
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private var closed = false
    private var didNotifyOpen = false

    init(url: URL, token: String) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("laa-hortensia-haru/1.0", forHTTPHeaderField: "User-Agent")
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        delegate.onDidOpen = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.closed, !self.didNotifyOpen else { return }
                self.didNotifyOpen = true
                self.onOpen?()
            }
        }
        task.resume()
    }

    deinit {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    func send(_ data: Data) async throws {
        guard !closed else { throw CancellationError() }
        try await task.send(.data(data))
    }

    func receive() async throws -> Data {
        while !closed {
            let message = try await task.receive()
            switch message {
            case .data(let data):
                return data
            case .string:
                // Binary protocol only; ignore unexpected text frames.
                continue
            @unknown default:
                continue
            }
        }
        throw CancellationError()
    }

    func close() {
        guard !closed else { return }
        closed = true
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    func serverClose(within timeout: Duration) async -> GeminiLiveServerClose? {
        if let close = currentClose() { return close }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
            if let close = currentClose() { return close }
        }
        return currentClose()
    }

    private func currentClose() -> GeminiLiveServerClose? {
        if let status = delegate.redirectStatus {
            return GeminiLiveServerClose(code: status, reason: "redirect refused", isHTTPStatus: true)
        }
        if let close = delegate.serverClose { return close }
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return GeminiLiveServerClose(code: http.statusCode, reason: "", isHTTPStatus: true)
        }
        if task.closeCode != .invalid {
            let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return GeminiLiveServerClose(code: task.closeCode.rawValue, reason: reason, isHTTPStatus: false)
        }
        return nil
    }
}
#endif
