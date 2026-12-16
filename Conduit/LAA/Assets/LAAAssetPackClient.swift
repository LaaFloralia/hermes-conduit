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
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    static var supportsManagedAssetPacks: Bool {
        #if targetEnvironment(simulator)
        return false
        #elseif targetEnvironment(macCatalyst)
        guard let receipt = Bundle.main.appStoreReceiptURL else { return false }
        return FileManager.default.fileExists(atPath: receipt.path)
        #else
        return true
        #endif
    }

    static func hasTeamIdentifier() -> Bool {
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
        // iOS device builds are always signed; unsigned test/CI hosts and
        // simulators skip AssetPackManager through the guards in `canAccessManager`.
        return true
        #endif
    }

    /// Pure eligibility gate shared by bootstrap, client, and diagnostics so
    /// unsigned hosts, simulators, XCTest bundles, and receipt-less Mac Catalyst
    /// builds never touch `AssetPackManager.shared`.
    static func canAccessManager(
        supportsHost: Bool = supportsManagedAssetPacks,
        simulator: Bool = isSimulator,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hasTeamID: () -> Bool = hasTeamIdentifier
    ) -> Bool {
        guard supportsHost,
              !simulator,
              environment["XCTestConfigurationFilePath"] == nil,
              environment["XCTestBundlePath"] == nil else { return false }
        return hasTeamID()
    }
}

/// Opts the process into Background Assets management as early as possible.
/// Referencing AssetPackManager.shared activates automatic handling of
/// Apple-hosted essential and prefetch packs (iOS/macOS 26+).
enum LAAAssetPackBootstrap {
    static func activateIfNeeded() {
        guard LAAAssetPackHost.canAccessManager() else { return }
        if #available(iOS 26.0, macOS 26.0, *) {
            _ = AssetPackManager.shared
        }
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
        guard LAAAssetPackHost.canAccessManager() else { return }
        _ = AssetPackManager.shared
    }

    /// Every Apple-hosted pack currently known to the App Store manifest.
    func availablePacks() async throws -> [AssetPack] {
        guard LAAAssetPackHost.canAccessManager() else { throw ClientError.unsupportedHost }
        let manager = AssetPackManager.shared
        if #available(iOS 27.0, macOS 27.0, *) {
            return Array(try await manager.manifest.assetPacks)
        }
        return Array(try await manager.allAssetPacks)
    }

    func isLocallyAvailable(_ pack: LAAHostedAssetPackID) -> Bool {
        guard LAAAssetPackHost.canAccessManager() else { return false }
        return AssetPackManager.shared.assetPackIsAvailableLocally(withID: pack.rawValue)
    }

    /// Requests an on-demand pack download and returns whether it is now
    /// locally usable. Essential/prefetch packs are scheduled by the system.
    @discardableResult
    func ensureLocalAvailability(of pack: LAAHostedAssetPackID, requireLatestVersion: Bool = false) async throws -> Bool {
        guard LAAAssetPackHost.canAccessManager() else { throw ClientError.unsupportedHost }
        let manager = AssetPackManager.shared
        guard let assetPack = try await availablePacks().first(where: { $0.id == pack.rawValue }) else {
            throw ClientError.packNotInManifest(pack.rawValue)
        }
        try await manager.ensureLocalAvailability(of: assetPack, requireLatestVersion: requireLatestVersion)
        return manager.assetPackIsAvailableLocally(withID: pack.rawValue)
    }

    /// Reads a file inside a downloaded pack at its destination path.
    nonisolated func contents(at path: String, in pack: LAAHostedAssetPackID) -> Data? {
        guard LAAAssetPackHost.canAccessManager() else { return nil }
        return try? AssetPackManager.shared.contents(
            at: FilePath(path),
            searchingInAssetPackWithID: pack.rawValue
        )
    }

    /// Returns the local file URL for a downloaded pack file.
    nonisolated func url(at path: String, in pack: LAAHostedAssetPackID) -> URL? {
        guard LAAAssetPackHost.canAccessManager() else { return nil }
        guard let url = try? AssetPackManager.shared.url(for: FilePath(path)),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// Writes a small App Group report of the Background Assets state and a
/// pack-scoped header read. Runs at most once per process, skips re-probing a
/// build whose pack file was already verified, and skips on-demand downloads on
/// offline, metered, Low Data, or Low Power paths.
@available(iOS 26.4, macOS 26.4, *)
enum LAAAssetPackDiagnostics {
    static let groupIdentifier = "group.com.laa-inc.laa.launcher"
    static let relativePath = "Library/Caches/laa-asset-pack-runtime.json"
    static let samplePath = "staff/monet/monet-idle-512.mov"
    /// Compact proof line shown in the weather detail sheet for the internal
    /// TestFlight build so the pack state and a pack-scoped read are visible
    /// through accessibility even when the device is away from the Mac.
    nonisolated(unsafe) static var lastProofText: String?
    static let completedVersionKey = "laa.assetPackDiagnostics.completedBuildVersion"
    static let headerByteCount = 16

    actor LaunchGate {
        private var hasRun = false
        func claim() -> Bool {
            guard !hasRun else { return false }
            hasRun = true
            return true
        }
    }

    private static let launchGate = LaunchGate()

    static func shouldRunForBuild(
        _ bundleVersion: String,
        completedVersion: String?
    ) -> Bool {
        guard !bundleVersion.isEmpty else { return true }
        return completedVersion != bundleVersion
    }

    static func ensureDownloadSkipReason(for conditions: DeviceConditions) -> String? {
        if !conditions.pathSatisfied { return "offline" }
        if conditions.lowPowerMode { return "lowPower" }
        if conditions.lowDataMode { return "lowData" }
        if conditions.expensivePath { return "metered" }
        return nil
    }

    static func sampleFileHeader(at url: URL) -> (size: Int, prefixHex: String)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: headerByteCount)) ?? Data()
        let hex = prefix.map { String(format: "%02x", $0) }.joined()
        return (size, hex)
    }

    private static func loadCachedProofTextIfNeeded() {
        guard lastProofText == nil,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else { return }
        let url = container.appendingPathComponent(relativePath)
        guard let raw = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: raw),
              let compact = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let text = String(data: compact, encoding: .utf8) else { return }
        lastProofText = text
    }

    static func runIfNeeded(defaults: UserDefaults = .standard) async {
        guard LAAAssetPackHost.canAccessManager() else { return }
        let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        guard shouldRunForBuild(bundleVersion, completedVersion: defaults.string(forKey: completedVersionKey)) else {
            loadCachedProofTextIfNeeded()
            return
        }
        guard await launchGate.claim() else { return }

        var report: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
            "bundleVersion": bundleVersion,
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        write(report)

        let pack = LAAHostedAssetPackID.hortensiaStaffMotion
        let client = LAAAssetPackClient.shared
        report["packID"] = pack.rawValue
        let availableBefore = await client.isLocallyAvailable(pack)
        report["availableBefore"] = availableBefore
        do {
            report["manifestPackIDs"] = try await client.availablePacks().map(\.id).sorted()
        } catch {
            report["manifestError"] = String(describing: error)
        }
        let bundleRoot = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).standardizedFileURL
        let bundledSample = bundleRoot.appendingPathComponent(samplePath)
        report["bundledSampleExists"] = FileManager.default.fileExists(atPath: bundledSample.path)
        write(report)

        if !availableBefore {
            let conditions = await MainActor.run { DeviceConditionsMonitor.shared.current }
            if let skipReason = ensureDownloadSkipReason(for: conditions) {
                report["ensureSkippedReason"] = skipReason
            } else {
                do {
                    report["ensureResult"] = try await client.ensureLocalAvailability(of: pack, requireLatestVersion: true)
                } catch {
                    report["ensureError"] = String(describing: error)
                }
            }
        }
        let availableAfter = await client.isLocallyAvailable(pack)
        report["availableAfter"] = availableAfter
        report["samplePath"] = samplePath
        var verifiedPackRead = false
        if availableAfter, let url = client.url(at: samplePath, in: pack) {
            let standardized = url.standardizedFileURL
            let exists = FileManager.default.fileExists(atPath: standardized.path)
            report["packURL"] = standardized.path
            report["isInsideBundle"] = standardized.path.hasPrefix(bundleRoot.path + "/")
            report["packFileExists"] = exists
            if exists, let header = sampleFileHeader(at: standardized) {
                report["packContentsBytes"] = header.size
                report["packContentsPrefixHex"] = header.prefixHex
                report["packReadMode"] = "header"
                verifiedPackRead = header.size > 0
            } else {
                report["packContentsBytes"] = 0
                report["packContentsError"] = "headerReadFailed"
            }
        } else if availableAfter, let data = client.contents(at: samplePath, in: pack) {
            report["packURLFound"] = false
            report["packContentsBytes"] = data.count
            report["packContentsPrefixHex"] = data.prefix(headerByteCount).map { String(format: "%02x", $0) }.joined()
            report["packReadMode"] = "contentsFallback"
            verifiedPackRead = !data.isEmpty
        } else {
            report["packURLFound"] = false
            report["packContentsBytes"] = 0
            report["packContentsError"] = availableAfter ? "noData" : "notLocallyAvailable"
        }
        if verifiedPackRead, !bundleVersion.isEmpty {
            defaults.set(bundleVersion, forKey: completedVersionKey)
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
