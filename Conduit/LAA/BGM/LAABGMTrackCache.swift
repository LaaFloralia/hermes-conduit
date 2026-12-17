#if LAA_BUILD
import CryptoKit
import Foundation
import OSLog

private let bgmCacheLogger = Logger(subsystem: "com.laa.hortensia", category: "BGMCache")

enum LAABGMCacheError: Error, Equatable {
    case bridgeUnavailable
    case invalidTrackID
    case checksumMismatch
    case emptyPayload
}

/// Persistence & Bridge download seam behind `LAABGMPlayer` for LAA official Work BGM tracks.
@MainActor
protocol LAABGMTrackRepository: AnyObject {
    func loadCachedManifest() -> [LAABGMOfficialTrack]
    func fetchManifest(bridge: LAABridgeSession) async throws -> [LAABGMOfficialTrack]
    func cachedFileURL(for track: LAABGMOfficialTrack) -> URL?
    func resolvePlayableFileURL(for track: LAABGMOfficialTrack, bridge: LAABridgeSession?) async throws -> URL
}

extension LAABridgeClient {
    func fetchWorkBGMManifest(credentials: LAABridgeCredentials) async throws -> LAABGMManifestResponse {
        try await get("/v1/bgm/manifest", credentials: credentials)
    }

    /// Downloads one Work BGM audio track directly to a temporary file via the authenticated
    /// Bridge session (never following redirects, never buffering full audio in RAM).
    func downloadWorkBGMTrack(
        path: String,
        credentials: LAABridgeCredentials
    ) async throws -> URL {
        try Task.checkCancellation()
        guard path.hasPrefix("/v1/bgm/tracks/"), !path.hasPrefix("//"),
              let url = URL(string: path, relativeTo: credentials.baseURL)?.absoluteURL,
              url.scheme == credentials.baseURL.scheme,
              url.host == credentials.baseURL.host,
              url.port == credentials.baseURL.port else {
            throw LAABridgeError.invalidAddress
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("audio/mp4, audio/wav, audio/mpeg, application/octet-stream", forHTTPHeaderField: "Accept")
        #if DEBUG
        request = try await prepareLabRequest(request)
        #endif
        let (tempURL, response) = try await rangeSession.download(for: request)
        #if DEBUG
        do {
            try LAALabNetworkPolicy.current.verifyBridgeResponse(response)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
        #endif
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: tempURL)
            throw LAABridgeError.invalidResponse
        }
        guard http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw LAABridgeHTTPError(
                status: http.statusCode,
                code: nil,
                message: nil,
                retryable: http.statusCode >= 500,
                details: nil,
                requestId: http.value(forHTTPHeaderField: "X-Request-Id"),
                currentETag: nil
            )
        }
        return tempURL
    }
}

/// Disk-backed Work BGM repository storing the latest Bridge manifest and `.m4a` tracks
/// under `Caches/laa-work-bgm` for instant, gapless, offline-resilient playback.
@MainActor
final class LAADiskBGMTrackRepository: LAABGMTrackRepository {
    static let shared = LAADiskBGMTrackRepository()

    private let directory: URL
    private let fileManager: FileManager
    private var inFlightDownloads: [String: Task<URL, Error>] = [:]

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directory {
            self.directory = directory
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = caches.appendingPathComponent("laa-work-bgm", isDirectory: true)
        }
    }

    func loadCachedManifest() -> [LAABGMOfficialTrack] {
        let url = manifestURL
        guard let data = try? Data(contentsOf: url),
              let response = try? JSONDecoder().decode(LAABGMManifestResponse.self, from: data) else {
            return []
        }
        return response.tracks
    }

    func fetchManifest(bridge: LAABridgeSession) async throws -> [LAABGMOfficialTrack] {
        guard bridge.status == .paired else { throw LAABGMCacheError.bridgeUnavailable }
        let response: LAABGMManifestResponse = try await bridge.withAuthenticatedClient { client, credentials in
            try await client.fetchWorkBGMManifest(credentials: credentials)
        }
        persistManifest(response)
        return response.tracks
    }

    func cachedFileURL(for track: LAABGMOfficialTrack) -> URL? {
        guard let fileURL = trackFileURL(for: track) else { return nil }
        guard fileManager.fileExists(atPath: fileURL.path),
              let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 0 else {
            return nil
        }
        if let expected = track.sha256?.lowercased(), !expected.isEmpty {
            let recorded = (try? String(contentsOf: checksumURL(for: track), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if recorded != expected {
                return nil
            }
        }
        return fileURL
    }

    func resolvePlayableFileURL(for track: LAABGMOfficialTrack, bridge: LAABridgeSession?) async throws -> URL {
        if let cached = cachedFileURL(for: track) {
            return cached
        }
        guard let bridge, bridge.status == .paired else {
            throw LAABGMCacheError.bridgeUnavailable
        }
        guard let destinationURL = trackFileURL(for: track) else {
            throw LAABGMCacheError.invalidTrackID
        }

        if let existing = inFlightDownloads[track.id] {
            return try await existing.value
        }

        let task = Task<URL, Error> { @MainActor in
            let tempURL = try await bridge.withAuthenticatedClient { client, credentials in
                try await client.downloadWorkBGMTrack(path: track.streamPath, credentials: credentials)
            }
            defer {
                if fileManager.fileExists(atPath: tempURL.path) {
                    try? fileManager.removeItem(at: tempURL)
                }
            }
            try Task.checkCancellation()
            let digest = try await Task.detached(priority: .utility) {
                try Self.sha256AndValidateNonEmpty(url: tempURL)
            }.value
            if let expected = track.sha256?.lowercased(), !expected.isEmpty, digest != expected {
                throw LAABGMCacheError.checksumMismatch
            }
            try ensureDirectory()
            if fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.removeItem(at: destinationURL)
            }
            try fileManager.moveItem(at: tempURL, to: destinationURL)
            if let expected = track.sha256?.lowercased(), !expected.isEmpty {
                try? expected.write(to: checksumURL(for: track), atomically: true, encoding: .utf8)
            }
            return destinationURL
        }
        inFlightDownloads[track.id] = task
        do {
            let resolved = try await task.value
            inFlightDownloads.removeValue(forKey: track.id)
            return resolved
        } catch {
            inFlightDownloads.removeValue(forKey: track.id)
            throw error
        }
    }

    // MARK: - Helpers

    private var manifestURL: URL {
        directory.appendingPathComponent("manifest.json", isDirectory: false)
    }

    private func sanitizedTrackID(_ id: String) -> String? {
        guard !id.isEmpty, id.count <= 80 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        guard id.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !id.hasPrefix(".") else { return nil }
        return id
    }

    private func trackFileURL(for track: LAABGMOfficialTrack) -> URL? {
        guard let safeID = sanitizedTrackID(track.id) else { return nil }
        let ext: String
        switch track.contentType?.lowercased() {
        case "audio/wav": ext = "wav"
        case "audio/mpeg": ext = "mp3"
        default: ext = "m4a"
        }
        return directory.appendingPathComponent("\(safeID).\(ext)", isDirectory: false)
    }

    private func checksumURL(for track: LAABGMOfficialTrack) -> URL {
        let safeID = sanitizedTrackID(track.id) ?? "invalid"
        return directory.appendingPathComponent("\(safeID).sha256", isDirectory: false)
    }

    private func ensureDirectory() throws {
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var dirURL = directory
            try? dirURL.setResourceValues(values)
        }
    }

    private func persistManifest(_ manifest: LAABGMManifestResponse) {
        do {
            try ensureDirectory()
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            bgmCacheLogger.notice("Failed to persist Work BGM manifest cache: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static func sha256AndValidateNonEmpty(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var totalBytes = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            totalBytes += chunk.count
            hasher.update(data: chunk)
        }
        guard totalBytes > 0 else { throw LAABGMCacheError.emptyPayload }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif
