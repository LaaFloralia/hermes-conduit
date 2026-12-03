#if LAA_BUILD
import Foundation
import CryptoKit

/// Scope cached content to the paired Mac and device; never use an auth token as a cache key.
enum LAAStudioCache {
    @MainActor static func scope(_ bridge: LAABridgeSession) -> String {
        scope(address: bridge.address, deviceID: bridge.deviceID)
    }
    static func scope(address: String, deviceID: String?) -> String {
        SHA256.hash(data: Data((address + "|" + (deviceID ?? "unpaired")).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func file(scope: String, item: String, directory: URL?) -> URL {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Studio/Cache")
        let name = SHA256.hash(data: Data((scope + "|" + item).utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(name + ".json")
    }
    static func loadSnapshot(scope: String, directory: URL? = nil) -> LAAStudioSnapshot? {
        load(LAAStudioSnapshot.self, scope: scope, item: "snapshot", directory: directory)
    }
    static func saveSnapshot(_ snapshot: LAAStudioSnapshot, scope: String, directory: URL? = nil) {
        save(snapshot, scope: scope, item: "snapshot", directory: directory)
    }
    static func invalidateDisplay(scope: String, directory: URL? = nil) {
        let projectIDs = loadSnapshot(scope: scope, directory: directory)?.projects.map(\.id) ?? []
        for item in ["snapshot", "reviewed"] + projectIDs where item != LAAAtelierReceiptStore.item {
            _ = clear(scope: scope, item: item, directory: directory)
        }
    }
    static func clear(scope: String, item: String, directory: URL? = nil) -> Bool {
        do { try FileManager.default.removeItem(at: file(scope: scope, item: item, directory: directory)); return true }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return true }
        catch { return false }
    }
    static func exists(scope: String, item: String, directory: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: file(scope: scope, item: item, directory: directory).path)
    }
    static func load<T: Decodable>(_ type: T.Type, scope: String, item: String, directory: URL? = nil) -> T? {
        guard let data = try? Data(contentsOf: file(scope: scope, item: item, directory: directory)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    @discardableResult static func save<T: Encodable>(_ value: T, scope: String, item: String, directory: URL? = nil) -> Bool {
        let url = file(scope: scope, item: item, directory: directory)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var folder = url.deletingLastPathComponent(); try? folder.setResourceValues(values)
            return true
        } catch { return false }
    }
}

/// A device-scoped write-ahead receipt, not part of the display cache's lifecycle.
struct LAAAtelierReceipt: Codable {
    let request: LAAStudioRequest
    let key: String
    let body: Data

    var valid: Bool {
        request.generate != nil && LAABridgeIdempotencyKey(restoring: key) != nil &&
            (try? JSONDecoder().decode(LAAStudioRequest.self, from: body)) == request
    }
    func rotatingHTTPKey() -> Self { .init(request: request, key: LAABridgeIdempotencyKey().value, body: body) }
}

struct LAAAtelierReceiptStore {
    enum LoadResult { case missing, loaded(LAAAtelierReceipt), unreadable }
    static let item = "atelier-pending"
    var directory: URL? = nil
    var clearOverride: ((String) -> Bool)? = nil

    private var receiptDirectory: URL {
        let root = directory ?? LAAStudioDraftStore.directory()
        return root.appendingPathComponent("Receipts", isDirectory: true)
    }
    func file(scope: String) -> URL {
        LAAStudioCache.file(scope: scope, item: Self.item, directory: receiptDirectory)
    }
    func load(scope: String) -> LoadResult {
        let current = read(file(scope: scope), legacy: false)
        if case .missing = current {
            let legacy = LAAStudioCache.file(scope: scope, item: Self.item, directory: directory)
            return read(legacy, legacy: true)
        }
        return current
    }
    private func read(_ file: URL, legacy: Bool) -> LoadResult {
        do {
            let data = try Data(contentsOf: file)
            if legacy, Data("null".utf8) == data { return .missing }
            let receipt = try JSONDecoder().decode(LAAAtelierReceipt.self, from: data)
            return receipt.valid ? .loaded(receipt) : .unreadable
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .missing }
        catch { return .unreadable }
    }
    func save(_ receipt: LAAAtelierReceipt, scope: String) -> Bool {
        LAAStudioCache.save(receipt, scope: scope, item: Self.item, directory: receiptDirectory)
    }
    func clear(scope: String) -> Bool {
        if let clearOverride { return clearOverride(scope) }
        // Remove the legacy copy first so it cannot reappear after a clear.
        return LAAStudioCache.clear(scope: scope, item: Self.item, directory: directory) &&
            LAAStudioCache.clear(scope: scope, item: Self.item, directory: receiptDirectory)
    }
}
#endif
