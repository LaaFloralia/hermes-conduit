#if LAA_BUILD
import Foundation
#if DEBUG
import UIKit
#endif

enum LAADrivePaths {
    private static func baseMetadata(_ id: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard (5...2048).contains(id.utf8.count), id.unicodeScalars.allSatisfy(allowed.contains) else {
            throw LAABridgeError.invalidResponse
        }
        return "/v1/drive/files/\(id)"
    }
    static func metadata(_ id: String, account: LAADriveAccountID = .workspace) throws -> String {
        let base = try baseMetadata(id)
        return account == .workspace ? base : "\(base)?account=\(account.rawValue)"
    }
    static func content(_ id: String, account: LAADriveAccountID = .workspace) throws -> String {
        let base = try baseMetadata(id) + "/content"
        return account == .workspace ? base : "\(base)?account=\(account.rawValue)"
    }
    static func stream(_ id: String, account: LAADriveAccountID = .workspace) throws -> String {
        let base = try baseMetadata(id) + "/stream"
        return account == .workspace ? base : "\(base)?account=\(account.rawValue)"
    }
    static func thumbnail(_ id: String, account: LAADriveAccountID = .workspace) throws -> String {
        let base = try baseMetadata(id) + "/thumbnail"
        return account == .workspace ? base : "\(base)?account=\(account.rawValue)"
    }
    static func exportPDF(_ id: String, account: LAADriveAccountID = .workspace) throws -> String {
        let base = try baseMetadata(id) + "/export?mimeType=application%2Fpdf"
        return account == .workspace ? base : "\(base)&account=\(account.rawValue)"
    }
    static func rules(_ surface: String, account: LAADriveAccountID = .workspace) -> String {
        let base = "/v1/drive/rules/\(surface)"
        return account == .workspace ? base : "\(base)?account=\(account.rawValue)"
    }
    static func validVersion(_ value: String) -> Bool {
        (1...30).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
    }
}

/// Extensible Drive account identifier (supports Workspace, Ultra, and future drives
/// dynamically returned by `/v1/drive/accounts` such as Ultra 2 or removed accounts).
struct LAADriveAccountID: RawRepresentable, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    let rawValue: String
    var id: String { rawValue }

    static let workspace = LAADriveAccountID(unchecked: "workspace")
    static let ultra = LAADriveAccountID(unchecked: "ultra")
    static let allCases: [LAADriveAccountID] = [.workspace, .ultra]

    private init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    init?(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (1...40).contains(normalized.utf8.count),
              let first = normalized.unicodeScalars.first,
              Self.startScalars.contains(first),
              normalized.unicodeScalars.allSatisfy(Self.allowedScalars.contains) else {
            return nil
        }
        self.rawValue = normalized
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = LAADriveAccountID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Drive account id: \(raw)")
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var accountName: String {
        switch rawValue {
        case "workspace": return "Workspace"
        case "ultra": return "Ultra"
        default:
            return rawValue
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
        }
    }

    private static let startScalars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
    private static let allowedScalars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-")
}

enum LAADriveRangeError: Error, Equatable {
    case rangeUnsupported, unsatisfiable, invalidRange, tooLarge, versionChanged
}

struct LAADriveRangeResponse {
    let data: Data
    let total: Int64
    let mimeType: String?
    let version: String?

    init(data: Data, total: Int64, mimeType: String?, version: String? = nil) {
        self.data = data; self.total = total; self.mimeType = mimeType; self.version = version
    }
}

private struct LAADriveErrorEnvelope: Decodable {
    struct Detail: Decodable { let code: String?; let message: String?; let retryable: Bool? }
    let error: Detail
    let requestId: String?
}

/// Chunked URLSessionDataDelegate for Bridge Drive ranges. Validates HTTP 206,
/// Content-Range, and x-laa-drive-version in `didReceive response` (cancelling
/// immediately on HTTP 200 or invalid headers so full downloads never occur)
/// and appends whole Data chunks instead of iterating one byte at a time.
private final class LAADriveRangeReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let offset: Int64
    private let length: Int
    private let expectedVersion: String?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<LAADriveRangeResponse, Error>?
    private var finished = false
    private var statusCode = 0
    private var total: Int64 = 0
    private var expectedBytes = 0
    private var mimeType: String?
    private var version: String?
    private var isErrorBody = false
    private var buffer = Data()

    init(offset: Int64, length: Int, expectedVersion: String?) {
        self.offset = offset
        self.length = length
        self.expectedVersion = expectedVersion
    }

    func attach(_ continuation: CheckedContinuation<LAADriveRangeResponse, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    private func finish(_ result: Result<LAADriveRangeResponse, Error>) {
        let cont: CheckedContinuation<LAADriveRangeResponse, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        #if DEBUG
        do {
            try LAALabNetworkPolicy.current.verifyBridgeResponse(response)
        } catch {
            finish(.failure(error))
            completionHandler(.cancel)
            return
        }
        #endif
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(LAABridgeError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 416 {
            finish(.failure(LAADriveRangeError.unsatisfiable))
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 200 {
            finish(.failure(LAADriveRangeError.rangeUnsupported))
            completionHandler(.cancel)
            return
        }
        if http.statusCode != 206 {
            lock.withLock {
                statusCode = http.statusCode
                isErrorBody = true
                buffer.reserveCapacity(1024)
            }
            completionHandler(.allow)
            return
        }
        guard let header = http.value(forHTTPHeaderField: "Content-Range"),
              let range = LAABridgeClient.parseDriveRange(header),
              range.start == offset,
              range.end <= offset + Int64(length - 1),
              range.total > range.end else {
            finish(.failure(LAADriveRangeError.invalidRange))
            completionHandler(.cancel)
            return
        }
        let receivedVersion = http.value(forHTTPHeaderField: "x-laa-drive-version")
        if let receivedVersion, !LAADrivePaths.validVersion(receivedVersion) {
            finish(.failure(LAADriveRangeError.invalidRange))
            completionHandler(.cancel)
            return
        }
        if let expectedVersion, receivedVersion != expectedVersion {
            finish(.failure(LAADriveRangeError.versionChanged))
            completionHandler(.cancel)
            return
        }
        let expected = Int(range.end - range.start + 1)
        lock.withLock {
            statusCode = 206
            total = range.total
            expectedBytes = expected
            mimeType = http.mimeType
            version = receivedVersion
            buffer.reserveCapacity(expected)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var shouldCancel = false
        var failError: Error?
        lock.withLock {
            guard !finished else { shouldCancel = true; return }
            if isErrorBody {
                let remaining = max(0, 8192 - buffer.count)
                if remaining > 0 {
                    buffer.append(data.prefix(remaining))
                }
                if buffer.count >= 8192 {
                    shouldCancel = true
                }
                return
            }
            if buffer.count + data.count > expectedBytes {
                failError = LAADriveRangeError.invalidRange
                shouldCancel = true
                return
            }
            buffer.append(data)
        }
        if let failError {
            finish(.failure(failError))
            dataTask.cancel()
        } else if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let snapshot: (alreadyFinished: Bool, isErrorBody: Bool, statusCode: Int,
                       data: Data, expectedBytes: Int, total: Int64, mimeType: String?, version: String?) = lock.withLock {
            (finished, isErrorBody, statusCode, buffer, expectedBytes, total, mimeType, version)
        }
        guard !snapshot.alreadyFinished else { return }
        if snapshot.isErrorBody {
            let envelope = try? JSONDecoder().decode(LAADriveErrorEnvelope.self, from: snapshot.data)
            finish(.failure(LAABridgeHTTPError(
                status: snapshot.statusCode,
                code: envelope?.error.code,
                message: envelope?.error.message,
                retryable: envelope?.error.retryable,
                details: nil,
                requestId: envelope?.requestId,
                currentETag: nil
            )))
            return
        }
        if let error {
            if let urlError = error as? URLError {
                if urlError.code == .cancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                switch urlError.code {
                case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                     .clientCertificateRequired:
                    finish(.failure(LAABridgeError.tlsFailed))
                default:
                    finish(.failure(LAABridgeError.networkUnreachable))
                }
            } else {
                finish(.failure(error))
            }
            return
        }
        guard snapshot.statusCode == 206, snapshot.data.count == snapshot.expectedBytes else {
            finish(.failure(LAADriveRangeError.invalidRange))
            return
        }
        finish(.success(.init(data: snapshot.data, total: snapshot.total, mimeType: snapshot.mimeType, version: snapshot.version)))
    }
}

extension LAABridgeClient {
    /// Bound every request and inspect its headers before consuming bytes. In
    /// particular, a server ignoring Range must never trigger a whole download.
    func driveRange(path: String, credentials: LAABridgeCredentials, offset: Int64,
                    length: Int, expectedVersion: String? = nil,
                    timeout: TimeInterval? = nil) async throws -> LAADriveRangeResponse {
        guard offset >= 0, length > 0, length <= LAADriveContent.chunkSize,
              expectedVersion.map(LAADrivePaths.validVersion) ?? true,
              expectedVersion == nil || path.hasPrefix("/v1/drive/files/"),
              offset <= Int64.max - Int64(length - 1), (path.hasPrefix("/v1/drive/files/") || LAAStudioMedia.bridgePathIsValid(path)),
              let url = URL(string: path, relativeTo: credentials.baseURL)?.absoluteURL,
              url.scheme == credentials.baseURL.scheme, url.host == credentials.baseURL.host,
              url.port == credentials.baseURL.port else { throw LAABridgeError.invalidAddress }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout ?? 30
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        if let expectedVersion { request.setValue(expectedVersion, forHTTPHeaderField: "x-laa-drive-version") }
        #if DEBUG
        request = try await prepareLabRequest(request)
        #endif
        try Task.checkCancellation()
        let receiver = LAADriveRangeReceiver(offset: offset, length: length, expectedVersion: expectedVersion)
        let dataTask = rangeSession.dataTask(with: request)
        dataTask.delegate = receiver
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.attach(continuation)
                if Task.isCancelled {
                    dataTask.cancel()
                } else {
                    dataTask.resume()
                }
            }
        } onCancel: {
            dataTask.cancel()
        }
    }

    static func parseDriveRange(_ value: String) -> (start: Int64, end: Int64, total: Int64)? {
        guard value.hasPrefix("bytes ") else { return nil }
        let halves = value.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              let total = Int64(halves[1]), start >= 0, end >= start, total > end else { return nil }
        return (start, end, total)
    }
}

enum LAADriveContent {
    static let chunkSize = 512 * 1024

    #if DEBUG
    static func fixtureMediaURL(_ id: String) -> URL? {
        let name: String
        switch id {
        case "video1": name = "monet-idle-512.mov"
        case "image1": name = "monet-avatar-512.png"
        default: return nil
        }
        return Bundle.main.resourceURL?.appendingPathComponent("staff/monet/" + name)
    }
    #endif
    // Images and PDFs are materialized for UIKit/PDFKit; media is never subject to this limit.
    static let previewLimit: Int64 = 64 * 1024 * 1024

    @MainActor static func range(_ item: LAADriveItem, offset: Int64, length: Int,
                                 account: LAADriveAccountID = .workspace,
                                 bridge: LAABridgeSession, expectedVersion: String? = nil) async throws -> LAADriveRangeResponse {
        #if DEBUG
        if LAADriveData.fixture != nil {
            let data: Data
            if let url = fixtureMediaURL(item.id), let file = try? Data(contentsOf: url) {
                data = file
            } else if item.isPDF {
                let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
                data = renderer.pdfData { context in
                    context.beginPage()
                    ("Sample PDF" as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
                }
            } else { throw LAABridgeError.unavailable }
            guard offset < data.count else { throw LAADriveRangeError.unsatisfiable }
            let end = min(Int(offset) + length, data.count)
            return .init(data: data.subdata(in: Int(offset)..<end), total: Int64(data.count), mimeType: item.mimeType,
                         version: item.version ?? expectedVersion)
        }
        #endif
        return try await bridge.driveRange(path: LAADrivePaths.content(item.id, account: account), offset: offset, length: length,
                                           expectedVersion: expectedVersion)
    }

    @MainActor static func preview(_ item: LAADriveItem, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession) async throws -> Data {
        var data = Data()
        var total: Int64?
        var version = item.version
        repeat {
            let part = try await range(item, offset: Int64(data.count), length: chunkSize, account: account, bridge: bridge,
                                       expectedVersion: version)
            guard part.total <= previewLimit, total == nil || total == part.total else { throw LAADriveRangeError.tooLarge }
            if let received = part.version {
                guard version == nil || version == received else { throw LAADriveRangeError.versionChanged }
                version = received
            } else if version != nil { throw LAADriveRangeError.versionChanged }
            total = part.total
            data.append(part.data)
        } while Int64(data.count) < (total ?? 0)
        return data
    }
}
#endif
