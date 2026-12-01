// Check the Drive-only views against the real shared models and iOS SDK without
// invoking xcodebuild, a simulator, or any network/Drive account.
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
const temporary = mkdtempSync(join(tmpdir(), 'laa-drive-browser-'));
try {
  const developer = process.env.DEVELOPER_DIR ?? '/Applications/Xcode.app/Contents/Developer';
  const sdk = join(developer, 'Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk');
  const swift = join(developer, 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc');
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

  const transport = readFileSync(join(root, 'Conduit/LAA/Drive/LAADriveTransport.swift'), 'utf8');
  const assets = readFileSync(join(root, 'Conduit/LAA/Assets/LAAAssetsData.swift'), 'utf8');
  const between = (source, first, last) => {
    const start = source.indexOf(first), end = source.indexOf(last, start);
    if (start < 0 || end <= start) throw new Error(`Missing actual model: ${first}`);
    return source.slice(start, end);
  };
  const models = join(temporary, 'ActualModels.swift');
  writeFileSync(models, `import Foundation\nimport SwiftUI\nimport Combine\n` +
    `enum LAABridgeError: Error { case invalidResponse }\n` +
    `struct LAABridgeHTTPError: Error { let status: Int; let code: String? }\n` +
    `@MainActor final class LAABridgeSession: ObservableObject { var deviceID: String?; @Published var revision = 0 }\n` +
    `enum AppLocalization { static func string(_ key: String) -> String { key } }\n` +
    `@MainActor final class AppLanguageStore: ObservableObject { static let shared = AppLanguageStore() }\n` +
    `enum LAACopy { static let chatsSearch = "Search"; enum Assets { static let folder = "Folder", image = "Image", document = "Document", file = "File" } }\n` +
    `struct LAASearchField: View { let placeholder: String; @Binding var text: String; let identifier: String; var focus: FocusState<Bool>.Binding? = nil; var glass = true; var body: some View { EmptyView() } }\n` +
    `enum LAADeviceCopy { static let isMac = false; static func shown(_ text: String) -> String { text } }\n` +
    `enum LAADateText { enum Format { case dayTime }; static func relative(_ date: Date) -> String { "" }; static func string(_ date: Date, _ format: Format) -> String { "" } }\n` +
    `struct LAALoadingDots: View { var body: some View { EmptyView() } }\n` +
    `struct LAAListRowStyle: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }\n` +
    `struct LAAMacSectionCommands { var newTitle: String = ""; var canCreate = true; var canSearch = false; var focusSearch: () -> Void = {}; var canReload = false; var reload: () -> Void = {} }\n` +
    `enum LAASheetSize { case form }\n` +
    `extension View {\n` +
    `    func laaMacSectionCommands(_ commands: LAAMacSectionCommands, enabled: Bool = true) -> some View { self }\n` +
    `    func laaSheetSize(_ size: LAASheetSize) -> some View { self }\n` +
    `    func laaHidesTabBar() -> some View { self }\n` +
    `}\n` +
    between(transport, 'enum LAADrivePaths {', '\nenum LAADriveRangeError') + '\n' +
    between(assets, 'struct LAADriveItem:', '\nstruct LAADrivePage:') + '\n' +
    `enum LAADrivePresentation { static func reason(_ item: LAADriveItem) -> String? { nil } }\n` +
    `struct LAADriveOperatingRulesView: View { enum Surface: String { case drive, studio }; let surface: Surface; var account: LAADriveAccountID = .workspace; var body: some View { EmptyView() } }\n` +
    `struct LAADriveUpload: View { var folderId: String? = nil; var account: LAADriveAccountID = .workspace; var droppedFile: URL? = nil; var ownsDroppedFile = false; var onUploaded: () -> Void = {}; var body: some View { EmptyView() } }\n` +
    `struct LAADriveOfflineScreen: View { var account: LAADriveAccountID = .workspace; var body: some View { EmptyView() } }\n`);
  const source = (...parts) => join(root, 'Conduit/LAA', ...parts);
  execFileSync(swift, ['-swift-version', '5', '-D', 'LAA_BUILD', '-I', temporary, '-target', 'arm64-apple-ios17.0',
    '-sdk', sdk, '-typecheck', models, source('LAAColors.swift'), source('Design/LAAColorValues.swift'), source('Design/LAATokens.swift'),
    source('Drive/LAADriveBrowseModels.swift'), source('Drive/LAADriveBrowseController.swift'),
    source('Drive/LAADriveShortcutResolver.swift'), source('Drive/LAADriveBrowserView.swift'),
    source('Drive/LAADriveOfflineStore.swift'),
    source('Drive/LAADriveOfflineAccess.swift'), source('Drive/LAADriveOfflineList.swift'),
    source('Drive/LAADriveShareFiles.swift'), source('Drive/LAADriveShareSheet.swift')], { stdio: 'inherit' });
  const browserSource = readFileSync(source('Drive/LAADriveBrowserView.swift'), 'utf8');
  for (const field of ['account', 'revision']) {
    const match = new RegExp(`\\.onChange\\(of:\\s*${field}\\)[\\s\\S]*?\\n\\s*\\}`).exec(browserSource);
    if (!match) throw new Error(`Missing .onChange(of: ${field}) in LAADriveBrowserView.swift`);
    if (match[0].includes('controller.invalidate()')) {
      throw new Error(`Regression: .onChange(of: ${field}) must not call controller.invalidate() (runs after .task(id: key) and drops in-flight loads)`);
    }
  }
  console.log('Drive browser and offline list iOS typecheck passed');
} finally {
  rmSync(temporary, { recursive: true, force: true });
}
