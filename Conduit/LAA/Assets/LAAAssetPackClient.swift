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
#endif
