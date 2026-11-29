import Foundation

private func expect(_ value: Bool, _ message: String) {
    guard value else { fatalError(message) }
}

private func expectError<T: Error & Equatable>(_ expected: T, _ run: () async throws -> Void) async {
    do { try await run(); fatalError("expected \(expected)") }
    catch let error as T { expect(error == expected, "expected \(expected), got \(error)") }
    catch { fatalError("unexpected error: \(error)") }
}

@main private struct ThumbnailFixture {
    static func main() async throws {
        let credentials = LAABridgeCredentials(baseURL: URL(string: CommandLine.arguments[1])!,
                                               deviceID: "fixture", token: "fixture-token")
        let client = LAABridgeClient()
        let png = try await client.driveThumbnail(id: "file_1", credentials: credentials)
        expect(png.starts(with: [0x89, 0x50, 0x4e, 0x47]), "valid thumbnail")
        let ultraPng = try await client.driveThumbnail(id: "file_1", account: .ultra, credentials: credentials)
        expect(ultraPng.starts(with: [0x89, 0x50, 0x4e, 0x47]), "valid ultra thumbnail")
        let thumbCache = LAADriveThumbnailCache(maximumBytes: 128, maximumEntries: 4)
        let wsKey = LAADriveThumbnailKey(pairingID: "device1", account: .workspace, fileID: "file_1", version: "1")!
        let ultraKey = LAADriveThumbnailKey(pairingID: "device1", account: .ultra, fileID: "file_1", version: "1")!
        await thumbCache.insert(Data([1, 2]), for: wsKey)
        await thumbCache.insert(Data([3, 4]), for: ultraKey)
        let wsVal = await thumbCache.value(for: wsKey)
        let ultraVal = await thumbCache.value(for: ultraKey)
        expect(wsVal == Data([1, 2]) && ultraVal == Data([3, 4]), "thumbnail accounts isolated")
        await thumbCache.invalidate(pairingID: "device1", account: .workspace, fileID: "file_1")
        let wsGone = await thumbCache.value(for: wsKey)
        let ultraKept = await thumbCache.value(for: ultraKey)
        expect(wsGone == nil && ultraKept == Data([3, 4]), "invalidating workspace preserves ultra thumbnail")
        await expectError(LAABridgeError.invalidResponse) { _ = try await client.driveThumbnail(id: "../etc", credentials: credentials) }
        await expectError(LAABridgeError.invalidResponse) { _ = try await client.driveThumbnail(id: "file_bad", credentials: credentials) }
        await expectError(LAABridgeError.invalidResponse) { _ = try await client.driveThumbnail(id: "file_wrongmime", credentials: credentials) }
        await expectError(LAADriveThumbnailError.tooLarge) { _ = try await client.driveThumbnail(id: "file_big", credentials: credentials) }
        await expectError(LAADriveThumbnailError.tooLarge) { _ = try await client.driveThumbnail(id: "file_streambig", credentials: credentials) }
        do {
            _ = try await client.driveThumbnail(id: "file_denied", credentials: credentials)
            fatalError("expected 404")
        } catch let error as LAABridgeHTTPError {
            expect(error.status == 404 && error.code == "thumbnail_unavailable", "HTTP error code preserved")
        }
        do {
            _ = try await client.driveThumbnail(id: "file_redirect", credentials: credentials)
            fatalError("expected redirect refusal")
        } catch let error as LAABridgeHTTPError { expect(error.status == 302, "redirect refused") }
        let slow = Task { try await client.driveThumbnail(id: "file_slow", credentials: credentials) }
        try await Task.sleep(for: .milliseconds(200))
        slow.cancel()
        do { _ = try await slow.value; fatalError("expected cancellation") } catch is CancellationError { }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<20 { group.addTask { _ = try await client.driveThumbnail(id: "file_queue\(i)", credentials: credentials) } }
            try await group.waitForAll()
        }
        let cache = LAADriveThumbnailCache(maximumBytes: 8, maximumEntries: 2)
        let a = LAADriveThumbnailKey(pairingID: "device1", fileID: "file_1", version: "1")!
        let b = LAADriveThumbnailKey(pairingID: "device1", fileID: "file_2", version: "1")!
        let c = LAADriveThumbnailKey(pairingID: "device1", fileID: "file_3", version: "1")!
        let otherDevice = LAADriveThumbnailKey(pairingID: "device2", fileID: "file_1", version: "1")!
        let newer = LAADriveThumbnailKey(pairingID: "device1", fileID: "file_1", version: "2")!
        expect(LAADriveThumbnailKey(pairingID: "device1", fileID: "file_1", version: nil) == nil, "version required")
        expect(LAADriveThumbnailKey(pairingID: "device1", fileID: "../etc", version: "1") == nil, "valid file ID required")
        await cache.insert(Data([1, 2, 3]), for: a)
        await cache.insert(Data([4, 5, 6]), for: b)
        let hitA = await cache.value(for: a)
        let missNew = await cache.value(for: newer)
        let missDevice = await cache.value(for: otherDevice)
        expect(hitA == Data([1, 2, 3]) && missNew == nil && missDevice == nil, "version and device isolation")
        await cache.insert(Data([7, 8, 9]), for: c)
        let hitRecent = await cache.value(for: a)
        let evicted = await cache.value(for: b)
        expect(hitRecent != nil && evicted == nil, "least recently used entry evicted")
        await cache.insert(Data(repeating: 0, count: 9), for: a)
        let oversized = await cache.value(for: a)
        expect(oversized == nil, "oversized replacement not retained")
        await cache.insert(Data([1]), for: a)
        await cache.insert(Data([2]), for: newer)
        await cache.invalidate(pairingID: "device1", fileID: "file_1")
        let revoked = await cache.value(for: a)
        let revokedNew = await cache.value(for: newer)
        expect(revoked == nil && revokedNew == nil, "known revocation invalidates all versions")
        await cache.insert(Data([1]), for: otherDevice)
        await cache.removeAll()
        let cleared = await cache.value(for: otherDevice)
        expect(cleared == nil, "pairing reset clears cache")

        let byteLimited = LAADriveThumbnailCache(maximumBytes: 8, maximumEntries: 4)
        await byteLimited.insert(Data([1, 2, 3]), for: a)
        await byteLimited.insert(Data([4, 5, 6]), for: b)
        await byteLimited.insert(Data([7, 8, 9]), for: c)
        let byteEvicted = await byteLimited.value(for: a)
        let byteKept = await byteLimited.value(for: b)
        expect(byteEvicted == nil && byteKept != nil, "byte limit evicts even below the entry limit")
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("drive-thumbnail-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: disk) }
        let persisted = LAADriveThumbnailCache(maximumBytes: 8, maximumEntries: 2, diskDirectory: disk, maximumDiskBytes: 6)
        await persisted.insert(Data([1, 2, 3]), for: a)
        let restored = LAADriveThumbnailCache(maximumBytes: 8, maximumEntries: 2, diskDirectory: disk, maximumDiskBytes: 6)
        let diskHit = await restored.value(for: a)
        let diskOther = await restored.value(for: otherDevice)
        expect(diskHit == Data([1, 2, 3]) && diskOther == nil, "disk survives actor recreation and isolates devices")
        await persisted.insert(Data([4, 5, 6]), for: b)
        await persisted.insert(Data([7, 8, 9]), for: c)
        let files = try FileManager.default.contentsOfDirectory(at: disk, includingPropertiesForKeys: [.fileSizeKey])
        expect(files.count <= 2 && files.allSatisfy { !$0.lastPathComponent.contains("device1") && !$0.lastPathComponent.contains("file_") }, "disk bounded and names hashed")
        await restored.invalidate(pairingID: "device1", fileID: "file_1")
        let diskRevoked = await LAADriveThumbnailCache(diskDirectory: disk).value(for: a)
        expect(diskRevoked == nil, "disk revocation removes persisted versions")
        await restored.removeAll()
        expect((try FileManager.default.contentsOfDirectory(atPath: disk.path)).isEmpty, "pairing reset clears disk")
        print("Drive thumbnail client and cache fixture passed")
    }
}
