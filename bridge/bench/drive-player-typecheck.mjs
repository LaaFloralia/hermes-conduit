// Typecheck the real player, ownership and native surface against the iOS SDK.
// This is not an app build or a simulator/device test.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

function walkSwift(dir) {
  const out = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walkSwift(full));
    else if (entry.isFile() && entry.name.endsWith('.swift')) out.push(full);
  }
  return out;
}

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '../..');
const temporary = mkdtempSync(join(tmpdir(), 'laa-player-typecheck-'));
try {
  const developer = process.env.DEVELOPER_DIR ?? '/Applications/Xcode.app/Contents/Developer';
  const swift = join(developer, 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc');
  const sdk = join(developer, 'Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk');
  const bundleShim = join(temporary, 'BundleModule.swift');
  writeFileSync(bundleShim, 'import Foundation\nextension Bundle { static let module = Bundle.main }\n');
  const kitRoot = join(root, 'Vendor/LAAKit/Sources');
  execFileSync(swift, ['-swift-version', '5', '-target', 'arm64-apple-ios17.0', '-sdk', sdk,
    '-parse-as-library', '-emit-module', '-emit-module-path', join(temporary, 'LAATokens.swiftmodule'),
    '-module-name', 'LAATokens', ...walkSwift(join(kitRoot, 'LAATokens'))], { stdio: 'inherit' });
  execFileSync(swift, ['-swift-version', '5', '-target', 'arm64-apple-ios17.0', '-sdk', sdk, '-I', temporary,
    '-parse-as-library', '-emit-module', '-emit-module-path', join(temporary, 'LAAFonts.swiftmodule'),
    '-module-name', 'LAAFonts', join(kitRoot, 'LAAFonts/LAAFonts.swift'), bundleShim], { stdio: 'inherit' });
  execFileSync(swift, ['-swift-version', '5', '-enable-upcoming-feature', 'BareSlashRegexLiterals',
    '-target', 'arm64-apple-ios17.0', '-sdk', sdk, '-I', temporary,
    '-parse-as-library', '-emit-module', '-emit-module-path', join(temporary, 'LAAKit.swiftmodule'),
    '-module-name', 'LAAKit', ...walkSwift(join(kitRoot, 'LAAKit')), bundleShim], { stdio: 'inherit' });

  const source = (...parts) => join(root, 'Conduit/LAA', ...parts);
  const assets = readFileSync(source('Assets/LAAAssetsData.swift'), 'utf8');
  const first = assets.indexOf('struct LAADriveItem:');
  const last = assets.indexOf('\nstruct LAADrivePage:', first);
  if (first < 0 || last <= first) throw new Error('Drive item model missing');
  const stubs = join(temporary, 'Stubs.swift');
  writeFileSync(stubs, `import Foundation\nimport SwiftUI\nimport Combine\nimport AVFAudio\n` +
    `struct LAALoadingDots: View { var body: some View { EmptyView() } }\n` +
    `enum LAACopy { enum Assets { static let folder = "Folder", image = "Image", document = "Document", file = "File" }; enum Drive { static let invalidPreview = "Invalid" } }\n` +
    assets.slice(first, last) + `\n` +
    `enum LAABridgeError: Error { case invalidResponse, unavailable; var japaneseText: String { "Error" } }\n` +
    `enum LAADriveRangeError: Error { case invalidRange, versionChanged }\n` +
    `struct LAADriveRangeResponse { let data: Data; let total: Int64; let mimeType: String?; let version: String? }\n` +
    `enum LAADriveAccountID: String, CaseIterable, Codable, Hashable, Sendable { case workspace, ultra; var accountName: String { self == .workspace ? "Workspace" : "Ultra" } }\n` +
    `enum LAADrivePaths { static func content(_ id: String, account: LAADriveAccountID = .workspace) throws -> String { account == .workspace ? id : "\\(id)?account=\\(account.rawValue)" }; static func validVersion(_ value: String) -> Bool { true } }\n` +
    `enum LAAStudioMedia { static func bridgePathIsValid(_ path: String) -> Bool { true } }\n` +
    `enum LAADrivePresentation { static func message(_ error: Error) -> String { "Error" } }\n` +
    `@MainActor final class LAABridgeSession: ObservableObject { var deviceID: String?; @Published var revision = 0; func driveRange(path: String, offset: Int64, length: Int) async throws -> LAADriveRangeResponse { throw LAABridgeError.unavailable } }\n` +
    `enum LAADriveContent { static let chunkSize = 256 * 1024; @MainActor static func range(_ item: LAADriveItem, offset: Int64, length: Int, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession, expectedVersion: String?) async throws -> LAADriveRangeResponse { throw LAABridgeError.unavailable } }\n` +
    `struct VoiceAudioLease {}\nenum VoiceAudioIntent { case standalonePlayback }\n` +
    `@MainActor final class VoiceAudioSessionCoordinator: ObservableObject { static let shared = VoiceAudioSessionCoordinator(); @Published var isInNativeCall = false; var hasOwnersOtherThanWakeListening = false; func acquire(_ intent: VoiceAudioIntent, onTakenOver: (@MainActor () -> Void)? = nil) throws -> VoiceAudioLease { VoiceAudioLease() }; func release(_ lease: VoiceAudioLease) {} }\n`);
  execFileSync(swift, ['-swift-version', '5', '-D', 'LAA_BUILD', '-I', temporary, '-target', 'arm64-apple-ios17.0', '-sdk', sdk,
    '-typecheck', stubs, source('LAAColors.swift'), source('Design/LAAColorValues.swift'), source('Design/LAATokens.swift'),
    source('Drive/LAADrivePlaybackState.swift'), source('Drive/LAADrivePlaybackCoordinator.swift'), source('Drive/LAADriveOfflineStore.swift'),
    source('Drive/LAADriveNativePlayerSurface.swift'), source('Drive/LAADrivePlayerOwner.swift'),
    source('Drive/LAADrivePlayer.swift')], { stdio: 'inherit' });
  console.log('Shared native player iOS typecheck passed');
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
