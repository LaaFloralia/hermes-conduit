// Typecheck the assembled Assets, Drive, Bridge and audio code with the iOS
// SDK. UI shell and unrelated Studio dependencies are stubs; no build or simulator.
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

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const temporary = mkdtempSync(join(tmpdir(), 'laa-drive-integration-'));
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

  const stub = join(temporary, 'Stubs.swift');
  writeFileSync(stub, `import Foundation\nimport SwiftUI\n` +
    `enum LAAPhoneUsePhase { case denied, stopped, expired, ended, ask, operating }\n` +
    `enum LAAStaffCallPhase { case connecting, listening, thinking, speaking, muted, ended }\n` +
    `extension EnvironmentValues { @Entry var laaBehindSettingsCard = false; @Entry var laaRichContentStyle = false }\n` +
    `extension View { func laaHiddenBehindSettingsCard() -> some View { self }; func laaDocPaper() -> some View { self }; func macTooltip(_ label: String) -> some View { self }; func laaHidesTabBar() -> some View { self } }\n` +
    `struct LAASettingsToolbar: ToolbarContent { let action: () -> Void; var body: some ToolbarContent { ToolbarItem(placement: .topBarLeading) { EmptyView() } } }\n` +
    `struct LAASegmentedControl<Value: Hashable>: View { let values: [Value]; @Binding var selection: Value; let title: (Value) -> String; var identifier: (Value) -> String = { _ in "" }; var count: (Value) -> Int? = { _ in nil }; var compact: Bool = false; var body: some View { EmptyView() } }\n` +
    `struct LAACloseButton: View { var label = "Close"; var glass = false; let action: () -> Void; var body: some View { EmptyView() } }\n` +
    `struct MarkdownText: View { let source: String; var foregroundStyle: Color = .primary; var body: some View { EmptyView() } }\n` +
    `struct LAALoadingDots: View { var body: some View { EmptyView() } }\n` +
    `struct LAAListRowStyle: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }\n` +
    `enum LAADateText { enum Format { case dayTime }; static func relative(_ date: Date) -> String { "" }; static func string(_ date: Date, _ format: Format) -> String { "" } }\n` +
    `enum AppLocalization { static func string(_ key: String) -> String { key } }\n` +
    `@MainActor final class AppLanguageStore: ObservableObject { static let shared = AppLanguageStore() }\n` +
    `enum LAAStudioMedia { static func bridgePathIsValid(_ path: String) -> Bool { true } }\n` +
    `struct LAAStudioAsset { let kind: String; let name: String }\n` +
    `enum VoicePhoneCalls { static let isOn = false }\n` +
    `enum LogRedaction { static func describing(_ error: Error) -> String { "redacted" } }\n` +
    `@MainActor final class LAAWorkLinkRequest: ObservableObject { static let shared = LAAWorkLinkRequest(); @Published var generation = 0; var url: URL? }\n` +
    `struct LAAStudioHomeView: View { let initialSection: Int; var body: some View { EmptyView() } }\n` +
    `struct LAAPairingView: View { var body: some View { EmptyView() } }\n` +
    `struct LAASettingsButton: View { let action: () -> Void; var body: some View { Button("Settings", action: action) } }\n` +
    `struct LAAScreenHeader: View { let title: String; var identifier = ""; var body: some View { EmptyView() } }\n` +
    `extension LAACopy { static let chatsSearch = "Search"; enum Brain { static let connect = "Connect", retry = "Retry" }; enum Studio { static let unsupported = "Unsupported" } }\n`);
  const source = (...parts) => join(root, 'Conduit/LAA', ...parts);
  const studioWork = readFileSync(source('Studio/LAAStudioWork.swift'), 'utf8');
  const studioStart = studioWork.indexOf('struct LAAStudioPlayerView:');
  const studioEnd = studioWork.lastIndexOf('#endif');
  if (studioStart < 0 || studioEnd <= studioStart) throw new Error('Studio player call site missing');
  const studioPlayer = join(temporary, 'StudioPlayer.swift');
  writeFileSync(studioPlayer, `import SwiftUI\n` + studioWork.slice(studioStart, studioEnd));
  const drive = ['LAADriveUpload', 'LAADriveBrowseModels', 'LAADriveBrowseController', 'LAADriveShortcutResolver',
    'LAADriveBrowserView', 'LAADriveThumbnails', 'LAADriveDocumentExport', 'LAADriveOperatingRulesView', 'LAADriveTransport',
    'LAADrivePlayer', 'LAADrivePlayerOwner', 'LAADrivePlaybackState', 'LAADrivePlaybackCoordinator',
    'LAADriveNativePlayerSurface', 'LAADriveViews', 'LAADriveImagePager', 'LAADriveOfflineStore', 'LAADriveOfflineAccess',
    'LAADriveOfflineList', 'LAADriveOfflineFolder', 'LAADriveOfflineOperations', 'LAADriveOfflineScreen',
    'LAADriveShareFiles', 'LAADriveShareSheet'];
  const sources = [stub, studioPlayer, source('LAATab.swift'), source('LAACopy.swift'), source('LAAColors.swift'),
    source('Design/LAAColorValues.swift'), source('Design/LAAGlass.swift'), source('Design/LAASearchField.swift'), source('Mac/LAADesktopLayout.swift'), source('Mac/LAAMacSection.swift'), source('Design/LAATokens.swift'), source('Settings/LAADeviceCopy.swift'), source('Google/LAAGoogleCache.swift'), source('Lab/LAALabNetworkPolicy.swift'), source('LAABridgeClient.swift'), source('LAABridgeStatus.swift'),
    source('Assets/LAAAssetsData.swift'), source('Assets/LAAAssetsView.swift'),
    ...drive.map(name => source(`Drive/${name}.swift`)),
    join(root, 'Conduit/Voice/VoiceAudioSessionCoordinator.swift'),
    join(root, 'Conduit/Voice/VoiceAudioSessionConfiguration.swift')];
  execFileSync(swift, ['-swift-version', '5', '-D', 'LAA_BUILD', '-D', 'DEBUG', '-I', temporary, '-target', 'arm64-apple-ios17.0',
    '-sdk', sdk, '-typecheck', ...sources], { stdio: 'inherit' });
  console.log('Assets, Drive, Bridge and actual audio coordinator iOS typecheck passed');
} finally { rmSync(temporary, { recursive: true, force: true }); }
