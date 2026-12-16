#if LAA_BUILD
import BackgroundAssets
import Foundation
#if canImport(Security)
import Security
#endif
import System

/// Managed (Apple-hosted) Background Assets are delivered through TestFlight
/// or the App Store. A Developer ID Mac Catalyst build has no App Store
/// receipt, and touching AssetPackManager.shared there traps the process in
/// `AssetPackManager` validation ("The app couldn't be validated: Underlying
/// connection interrupted"). Keep Mac Catalyst on the bundled asset path
/// unless a real App Store receipt is present.
enum LAAAssetPackHost {
    static var supportsManagedAssetPacks: Bool {
        #if targetEnvironment(macCatalyst)
        guard let receipt = Bundle.main.appStoreReceiptURL else { return false }
        return FileManager.default.fileExists(atPath: receipt.path)
        #else
        return true
        #endif
    }
}

/// Opts the process into Background Assets management as early as possible.
/// Referencing AssetPackManager.shared activates automatic handling of
/// Apple-hosted essential and prefetch packs (iOS/macOS 26+).
enum LAAAssetPackBootstrap {
    static func activateIfNeeded() {
        guard LAAAssetPackHost.supportsManagedAssetPacks,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil,
              hasTeamIdentifier() else { return }
        if #available(iOS 26.0, macOS 26.0, *) {
            _ = AssetPackManager.shared
        }
    }

    private static func hasTeamIdentifier() -> Bool {
        #if canImport(Security) && (os(macOS) || targetEnvironment(macCatalyst))
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else { return false }
        return true
        #else
        // iOS device builds are always signed; unsigned test/CI hosts skip
        // AssetPackManager through the XCTest guards before this check.
        return true
        #endif
    }
}

/// App-side client for Apple-hosted Background Assets packs registered in
/// `scripts/laa/asset-packs/`. Delivery stays ability-gated: older OS versions
/// and downloads that have not arrived fall back to the app's bundled assets.
@available(iOS 26.4, macOS 26.4, *)
actor LAAAssetPackClient {
    static let shared = LAAAssetPackClient()

    enum ClientError: Error, Equatable {
        case packNotInManifest(String)
        case unsupportedHost
    }

    func activate() {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { return }
        _ = AssetPackManager.shared
    }

    /// Every Apple-hosted pack currently known to the App Store manifest.
    func availablePacks() async throws -> [AssetPack] {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { throw ClientError.unsupportedHost }
        let manager = AssetPackManager.shared
        if #available(iOS 27.0, macOS 27.0, *) {
            return Array(try await manager.manifest.assetPacks)
        }
        return Array(try await manager.allAssetPacks)
    }

    func isLocallyAvailable(_ pack: LAAHostedAssetPackID) -> Bool {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { return false }
        return AssetPackManager.shared.assetPackIsAvailableLocally(withID: pack.rawValue)
    }

    /// Requests an on-demand pack download and returns whether it is now
    /// locally usable. Essential/prefetch packs are scheduled by the system.
    @discardableResult
    func ensureLocalAvailability(of pack: LAAHostedAssetPackID, requireLatestVersion: Bool = false) async throws -> Bool {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { throw ClientError.unsupportedHost }
        let manager = AssetPackManager.shared
        guard let assetPack = try await availablePacks().first(where: { $0.id == pack.rawValue }) else {
            throw ClientError.packNotInManifest(pack.rawValue)
        }
        try await manager.ensureLocalAvailability(of: assetPack, requireLatestVersion: requireLatestVersion)
        return manager.assetPackIsAvailableLocally(withID: pack.rawValue)
    }

    /// Reads a file inside a downloaded pack at its destination path.
    nonisolated func contents(at path: String, in pack: LAAHostedAssetPackID) -> Data? {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { return nil }
        return try? AssetPackManager.shared.contents(
            at: FilePath(path),
            searchingInAssetPackWithID: pack.rawValue
        )
    }

    /// Returns the local file URL for a downloaded pack file.
    nonisolated func url(at path: String, in pack: LAAHostedAssetPackID) -> URL? {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { return nil }
        guard let url = try? AssetPackManager.shared.url(for: FilePath(path)),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// Writes a small App Group report of the Background Assets state and a
/// pack-scoped read. The report lets a TestFlight device proof distinguish the
/// Apple-hosted pack from the bundled fallback without Console access.
@available(iOS 26.4, macOS 26.4, *)
enum LAAAssetPackDiagnostics {
    static let groupIdentifier = "group.com.laa-inc.laa.launcher"
    static let relativePath = "Library/Caches/laa-asset-pack-runtime.json"
    static let samplePath = "staff/monet/monet-idle-512.mov"
    /// Compact proof line shown in the weather detail sheet for the internal
    /// TestFlight build so the pack state and a pack-scoped read are visible
    /// through accessibility even when the device is away from the Mac.
    nonisolated(unsafe) static var lastProofText: String?

    static func runIfNeeded() async {
        guard LAAAssetPackHost.supportsManagedAssetPacks else { return }
        var report: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
            "bundleVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        write(report)

        let pack = LAAHostedAssetPackID.hortensiaStaffMotion
        let client = LAAAssetPackClient.shared
        report["packID"] = pack.rawValue
        report["availableBefore"] = await client.isLocallyAvailable(pack)
        do {
            report["manifestPackIDs"] = try await client.availablePacks().map(\.id).sorted()
        } catch {
            report["manifestError"] = String(describing: error)
        }
        let bundleRoot = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).standardizedFileURL
        let bundledSample = bundleRoot.appendingPathComponent(samplePath)
        report["bundledSampleExists"] = FileManager.default.fileExists(atPath: bundledSample.path)
        write(report)

        if !(await client.isLocallyAvailable(pack)) {
            do {
                report["ensureResult"] = try await client.ensureLocalAvailability(of: pack, requireLatestVersion: true)
            } catch {
                report["ensureError"] = String(describing: error)
            }
        }
        report["availableAfter"] = await client.isLocallyAvailable(pack)
        report["samplePath"] = samplePath
        if let data = client.contents(at: samplePath, in: pack) {
            report["packContentsBytes"] = data.count
            report["packContentsPrefixHex"] = data.prefix(16).map { String(format: "%02x", $0) }.joined()
        } else {
            report["packContentsBytes"] = 0
            report["packContentsError"] = "noData"
        }
        if let url = client.url(at: samplePath, in: pack) {
            let standardized = url.standardizedFileURL
            report["packURL"] = standardized.path
            report["isInsideBundle"] = standardized.path.hasPrefix(bundleRoot.path + "/")
            report["packFileExists"] = FileManager.default.fileExists(atPath: standardized.path)
        } else {
            report["packURLFound"] = false
        }
        write(report)
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            lastProofText = text
        }
    }

    private static func write(_ report: [String: Any]) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else { return }
        let url = container.appendingPathComponent(relativePath)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
        } catch {
            // Diagnostics must never affect app startup.
        }
    }
}
#endif
