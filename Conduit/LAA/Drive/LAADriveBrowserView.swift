#if LAA_BUILD
import ImageIO
import LAAKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Assets screen supplies the authenticated loaders and opens files. The
/// browser owns only its section, folder path, search and presentation state.
@MainActor
struct LAADriveBrowserView: View {
    @ObservedObject private var appLanguage = AppLanguageStore.shared
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var laaTabActive
    typealias Loader = LAADriveBrowseController.Loader
    typealias ThumbnailLoader = @MainActor (LAADriveListingItem) async throws -> Data?
    typealias ShortcutLoader = @MainActor (LAADriveListingItem, Set<String>) async throws -> LAADriveListingItem

    let revision: Int
    let refreshID: Int
    let account: LAADriveAccountID
    let availableAccounts: [LAADriveAccountSummary]
    let onSelectAccount: ((LAADriveAccountID) -> Void)?
    let cached: (LAADriveBrowseQuery) -> LAADriveListingPage?
    let upload: (String?) -> Void
    let load: Loader
    let loadThumbnail: ThumbnailLoader
    let resolveShortcut: ShortcutLoader
    let errorMessage: (Error) -> String
    let open: (LAADriveListingItem, [LAADriveItem]) -> Void
    let saveFile: (LAADriveListingItem) -> Void
    let saveFolder: (LAADriveListingItem) -> Void
    /// The Mac list shows files as rows with columns and keeps the selection
    /// visible while the detail column shows the file.
    var desktop = false
    var selectedID: String?
    let layoutToggle: Int
    let onLayoutChange: ((Bool) -> Void)?
    let deepLinkTrail: [LAADriveListingItem]?
    let deepLinkToken: UInt64
    let onOpenLibraryItem: ((String) -> Void)?
    let onScrollToItem: ((String) -> Void)?

    init(revision: Int, refreshID: Int = 0, account: LAADriveAccountID = .workspace,
         availableAccounts: [LAADriveAccountSummary] = [],
         onSelectAccount: ((LAADriveAccountID) -> Void)? = nil, cached: @escaping (LAADriveBrowseQuery) -> LAADriveListingPage? = { _ in nil }, upload: @escaping (String?) -> Void = { _ in }, load: @escaping Loader, loadThumbnail: @escaping ThumbnailLoader,
         resolveShortcut: @escaping ShortcutLoader,
         errorMessage: @escaping (Error) -> String, open: @escaping (LAADriveListingItem, [LAADriveItem]) -> Void,
         saveFolder: @escaping (LAADriveListingItem) -> Void = { _ in },
         saveFile: @escaping (LAADriveListingItem) -> Void = { _ in },
         desktop: Bool = false, selectedID: String? = nil, layoutToggle: Int = 0, onLayoutChange: ((Bool) -> Void)? = nil, deepLinkTrail: [LAADriveListingItem]? = nil, deepLinkToken: UInt64 = 0,
         onOpenLibraryItem: ((String) -> Void)? = nil,
         onScrollToItem: ((String) -> Void)? = nil) {
        self.desktop = desktop
        self.selectedID = selectedID
        self.layoutToggle = layoutToggle
        self.onLayoutChange = onLayoutChange
        self.deepLinkTrail = deepLinkTrail
        self.deepLinkToken = deepLinkToken
        self.onOpenLibraryItem = onOpenLibraryItem
        self.onScrollToItem = onScrollToItem
        self.cached = cached; self.upload = upload
        self.revision = revision; self.refreshID = refreshID
        self.account = account
        self.availableAccounts = availableAccounts
        self.onSelectAccount = onSelectAccount
        self.load = load
        self.loadThumbnail = loadThumbnail
        self.resolveShortcut = resolveShortcut
        self.errorMessage = errorMessage
        self.open = open
        self.saveFolder = saveFolder; self.saveFile = saveFile
    }

    @StateObject private var controller = LAADriveBrowseController()
    @State private var section: LAADriveBrowseSection = .my
    @State private var folders: [LAADriveListingItem] = []
    @State private var search = ""
    @State private var layout: Layout = .grid
    @State private var waiting = true
    @State private var displayedKey: LoadKey?
    @State private var navigationError: String?
    @State private var resolvingID: String?
    @State private var resolutionGeneration: UInt64 = 0
    @State private var resolutionTask: Task<Void, Never>?
    @State private var consumedDeepLinkToken: UInt64 = 0
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var keyboardFocusedID: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var dropTargeted = false

    private var canPrefetchMedia: Bool {
        LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: desktop,
            tabActive: laaTabActive
        )
    }
    @State private var droppedFile: DroppedFile?

    @State private var fileType: LAADriveFileFilter = .all
    @State private var availableKinds: Set<LAADriveFileFilter> = []
    @State private var sort: LAADriveBrowseOrder = .name
    @State private var bucket: LAADriveCognitiveBucket = .all
    @State private var showSystemFolders = false
    private enum Layout: String { case grid, list }
    private var accountOptions: [LAADriveAccountOption] {
        LAADriveFolderTaxonomy.accountOptions(from: availableAccounts, selected: account)
    }
    private var currentAccountOption: LAADriveAccountOption {
        accountOptions.first { $0.account == account }
            ?? LAADriveAccountOption(account: account, displayName: account.accountName,
                                     roleHint: LAADriveFolderTaxonomy.storageRoleHint(for: account), configured: true)
    }
    private var preferenceKey: String { "drive.presentation.\(bridge.deviceID ?? "none").\(account.rawValue).\(section.rawValue).\(folders.last?.id ?? "root")" }
    private var taxonomyResult: LAADriveTaxonomyResult {
        let sorted = controller.items.sorted {
            if sort == .recent, $0.item.modifiedAt != $1.item.modifiedAt { return ($0.item.modifiedAt ?? "") > ($1.item.modifiedAt ?? "") }
            return $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending
        }
        return LAADriveFolderTaxonomy.filter(
            sorted,
            bucket: bucket,
            includeSystem: showSystemFolders,
            atRoot: folders.isEmpty && search.isEmpty
        )
    }
    private var visibleItems: [LAADriveListingItem] { taxonomyResult.visible }
    /// A dropped file copied where the upload sheet can read it.
    private struct DroppedFile: Identifiable {
        let id = UUID()
        let url: URL
    }
    private struct LoadKey: Equatable {
        let revision: Int
        let refreshID: Int
        let account: LAADriveAccountID
        let section: LAADriveBrowseSection
        let folderID: String?
        let search: String
        let fileType: LAADriveFileFilter
        let order: LAADriveBrowseOrder
    }
    private var key: LoadKey {
        .init(revision: revision, refreshID: refreshID, account: account, section: section, folderID: folders.last?.id, search: search, fileType: fileType, order: sort)
    }

    private var columns: [GridItem] {
        if desktop {
            return [GridItem(.adaptive(minimum: 180), spacing: LAASpacing.x6)]
        }
        return dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] :
            Array(repeating: GridItem(.flexible(), spacing: LAASpacing.x3), count: 2)
    }

    var body: some View {
        // Inline search inside the Drive body keeps the enclosing NavigationBar
        // height identical across Atelier, Works, and Drive (no navigationBarDrawer shift).
        browser
    }

    private var browser: some View {
        let taxonomy = taxonomyResult
        let partitioned = LAADriveDesktopNavigation.partition(taxonomy.visible, isGrid: layout == .grid)
        let orderedIDs = partitioned.ordered.map(\.id)
        return VStack(alignment: .leading, spacing: LAASpacing.x4) {
            searchField(orderedIDs: orderedIDs)
            driveControlsRow
            if folders.isEmpty && search.isEmpty && bucket != .all {
                Text(verbatim: bucket.caption)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            if !folders.isEmpty || section != .my {
                folderBreadcrumb
            }
            if let depthNote = LAADriveFolderTaxonomy.depthGuidance(trailCount: folders.count) {
                Text(verbatim: depthNote)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.drive.depthGuidance")
            }
            if availableKinds.count > 1 { filters }
            if folders.isEmpty && search.isEmpty {
                studioLibraryShortcuts
            }
            VStack(alignment: .leading, spacing: LAASpacing.x4) {
                results(partitioned)
            }
            .modifier(LAADriveDesktopKeyboardModifier(
                enabled: desktop,
                focused: $listFocused,
                searchFocused: searchFocused,
                onUp: { stepKeyboardSelection(by: -1, orderedIDs: orderedIDs) },
                onDown: { stepKeyboardSelection(by: 1, orderedIDs: orderedIDs) },
                onReturn: { handleReturnKey(orderedItems: partitioned.ordered) }
            ))
            if taxonomy.hiddenSystemCount > 0 && !showSystemFolders {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: "システム・バックアップ \(taxonomy.hiddenSystemCount)件を非表示")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer(minLength: 0)
                    Button {
                        showSystemFolders = true
                    } label: {
                        Text(verbatim: "Show")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.link)
                            .frame(minHeight: (desktop ? LAACanvas.mac : .iphone).touchTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.drive.systemFolders.show")
                }
                .accessibilityIdentifier("laa.drive.systemFolders.note")
            }
        }
        .tint(LAAColor.link)
        .modifier(LAADriveDesktopEscapeModifier(enabled: desktop) {
            handleEscapeKey()
        })
        .refreshable { await reload(key, debounce: false) }
        .task(id: preferenceKey) {
            layout = Layout(rawValue: UserDefaults.standard.string(forKey: preferenceKey + ".layout") ?? "") ?? (desktop ? .list : .grid)
            onLayoutChange?(layout == .grid)
            sort = LAADriveBrowseOrder(rawValue: UserDefaults.standard.string(forKey: preferenceKey + ".sort") ?? "") ?? .name
        }
        .onChange(of: layoutToggle) { _, _ in layout = layout == .grid ? .list : .grid }
        .onChange(of: layout) { _, value in
            UserDefaults.standard.set(value.rawValue, forKey: preferenceKey + ".layout")
            onLayoutChange?(value == .grid)
        }
        .onChange(of: sort) { _, value in UserDefaults.standard.set(value.rawValue, forKey: preferenceKey + ".sort") }
        // Files dropped on the list take the upload sheet's existing path. Mac
        // and iPad both accept the drop; nothing changes for a phone's taps.
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in acceptDrop(providers) }
        .overlay { dropTarget }
        .sheet(item: $droppedFile) { dropped in
            LAADriveUpload(folderId: folders.last?.id, account: account, droppedFile: dropped.url, ownsDroppedFile: true) {
                Task { await reload(key, debounce: false) }
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .task(id: key) { [requested = key] in await reload(requested, debounce: true) }
        .onChange(of: revision) { _, _ in
            folders = []
            search = ""
            section = .my
            fileType = .all
            availableKinds = []
            keyboardFocusedID = nil
        }
        .onChange(of: account) { _, _ in
            search = ""
            section = .my
            fileType = .all
            availableKinds = []
            navigationError = nil
            keyboardFocusedID = nil
            cancelResolution()
            if deepLinkToken != consumedDeepLinkToken, let deepLinkTrail {
                folders = deepLinkTrail
                consumedDeepLinkToken = deepLinkToken
            } else {
                folders = []
            }
        }
        .onChange(of: deepLinkToken, initial: true) { _, _ in
            guard deepLinkToken != 0, deepLinkToken != consumedDeepLinkToken, let deepLinkTrail else { return }
            section = .my
            search = ""
            folders = deepLinkTrail
            navigationError = nil
            keyboardFocusedID = nil
            consumedDeepLinkToken = deepLinkToken
        }
        .onChange(of: key) { previous, current in
            cancelResolution()
            if previous.account != current.account || previous.folderID != current.folderID || previous.section != current.section {
                fileType = .all
                availableKinds = []
                keyboardFocusedID = nil
            }
        }
        .onChange(of: orderedIDs) { _, ids in
            guard desktop else { return }
            let reconciled = LAADriveDesktopNavigation.reconcileFocus(
                currentKeyboardID: keyboardFocusedID,
                orderedIDs: ids
            )
            if keyboardFocusedID != reconciled {
                keyboardFocusedID = reconciled
            }
        }
        .onChange(of: canPrefetchMedia) { _, active in
            if !active {
                LAADriveStreamGrantCache.shared.cancelPrefetches()
            } else if !controller.items.isEmpty {
                LAADriveStreamGrantCache.shared.prefetchVideos(controller.items.map(\.item), account: account, bridge: bridge, limit: 3)
            }
        }
        .onChange(of: controller.items) { _, items in
            if canPrefetchMedia {
                LAADriveStreamGrantCache.shared.prefetchVideos(items.map(\.item), account: account, bridge: bridge, limit: 3)
            }
            guard fileType == .all, search.isEmpty else { return }
            availableKinds = Set(items.lazy.filter { !$0.item.isFolder }.map {
                if $0.item.mimeType.hasPrefix("video/") { return .video }
                if $0.item.isImage { return .image }
                return .document
            })
        }
        .onDisappear {
            dismissSearchFocus()
            cancelResolution()
            LAADriveStreamGrantCache.shared.cancelPrefetches()
        }
        // ⌘F and ⌘R act on this column: the search field above the list and
        // the header's reload, the same two controls the Mac shows. Upload
        // keeps its own button, so the File menu's new item is off by name.
        .laaMacSectionCommands(LAAMacSectionCommands(
            newTitle: AppLocalization.string("Upload Files"),
            canCreate: false,
            canSearch: true,
            focusSearch: { searchFocused = true },
            canReload: !waiting && !controller.loading,
            reload: { Task { await reload(key, debounce: false) } }
        ), enabled: droppedFile == nil)
    }

    /// Compact dropdown bar for dynamic Drive selection + category filter + Drive menu,
    /// positioned directly below the Liquid Glass search bar. Uses opaque paper surfaces
    /// (radius 12) so the screen stays strictly within the 3-glass-cluster limit.
    private var driveControlsRow: some View {
        HStack(spacing: LAASpace.s8) {
            if onSelectAccount != nil {
                accountDropdown
            }
            if folders.isEmpty && search.isEmpty {
                categoryDropdown
            }
            Spacer(minLength: 0)
            fileMenu
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.drive.controls")
    }

    private func dropdownFace(symbol: String, title: String, isFiltered: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        return HStack(spacing: LAASpace.s4) {
            LAASymbol(symbol)
                .font(.system(size: LAAIconSize.inline, weight: .medium))
                .foregroundStyle(isFiltered ? LAAColor.link : LAAColor.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(isFiltered ? LAAColor.link : LAAColor.text)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .scaleEffect(10.0 / 12.0)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, LAASpace.s12)
        .frame(height: 36)
        .background(LAAColor.surface, in: shape)
        .overlay(shape.strokeBorder(isFiltered ? LAAColor.link : LAAColor.separator, lineWidth: LAAStroke.rule))
        .frame(minHeight: (desktop ? LAACanvas.mac : .iphone).touchTarget)
        .contentShape(Rectangle())
    }

    private var accountDropdown: some View {
        Menu {
            ForEach(accountOptions) { option in
                Button {
                    guard option.account != account else { return }
                    dismissSearchFocus()
                    folders = []
                    search = ""
                    section = .my
                    fileType = .all
                    availableKinds = []
                    navigationError = nil
                    cancelResolution()
                    onSelectAccount?(option.account)
                } label: {
                    if option.account == account {
                        Label {
                            Text(verbatim: "\(option.displayName)（\(option.roleHint)）")
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: "\(option.displayName)（\(option.roleHint)）")
                    }
                }
                .accessibilityIdentifier("laa.drive.account.\(option.account.rawValue)")
            }
        } label: {
            dropdownFace(symbol: "externaldrive", title: currentAccountOption.displayName)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text(verbatim: "ドライブ切替"))
        .accessibilityValue(Text(verbatim: currentAccountOption.displayName))
        .accessibilityIdentifier("laa.drive.accounts")
    }

    private var categoryDropdown: some View {
        Menu {
            ForEach(LAADriveCognitiveBucket.allCases) { option in
                Button {
                    dismissSearchFocus()
                    bucket = option
                } label: {
                    if bucket == option {
                        Label {
                            Text(verbatim: "\(option.jaTitle) — \(option.caption)")
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: "\(option.jaTitle) — \(option.caption)")
                    }
                }
                .accessibilityIdentifier(option.accessibilityIdentifier)
            }
        } label: {
            dropdownFace(
                symbol: "line.3.horizontal.decrease",
                title: bucket.jaTitle,
                isFiltered: bucket != .all
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text(verbatim: "カテゴリ絞り込み"))
        .accessibilityValue(Text(verbatim: bucket.jaTitle))
        .accessibilityIdentifier("laa.drive.buckets")
    }

    /// Unified Library entry points consolidated into their cognitive buckets (`参考` & `公式`)
    /// so Studio References / Principles / Catalog live naturally alongside Drive folders.
    @ViewBuilder private var studioLibraryShortcuts: some View {
        if let onOpenLibraryItem {
            if bucket == .references {
                VStack(spacing: 0) {
                    libraryShortcutRow(title: "References", detail: "Studio 参考ライブラリ", symbol: "photo.on.rectangle", id: "references", action: { onOpenLibraryItem("references") })
                }
            } else if bucket == .official {
                VStack(spacing: 0) {
                    libraryShortcutRow(title: "Principles", detail: "ブランド基準・審美眼", symbol: "book.closed", id: "principles", action: { onOpenLibraryItem("principles") })
                    libraryShortcutRow(title: "Catalog", detail: "制作カタログ・仕様", symbol: "square.stack.3d.up", id: "catalog", action: { onOpenLibraryItem("catalog") })
                }
            }
        }
    }

    private func libraryShortcutRow(title: String, detail: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: LAASpace.s12) {
                LAASymbol(symbol)
                    .font(.system(size: desktop ? LAAIconSize.inline : LAAIconSize.default))
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: title)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                    Text(verbatim: detail)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: (desktop ? LAACanvas.mac : .iphone).rowMinHeight, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier("laa.atelier.library.\(id)")
    }

    /// Shown only when navigated inside a subfolder (or non-default Drive location),
    /// eliminating the confusing 'マイドライブ' root row on initial Drive view.
    private var folderBreadcrumb: some View {
        HStack(spacing: LAASpacing.x1) {
            Button {
                navigateBack()
            } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: LAAIconSize.inline, weight: .semibold))
                    .foregroundStyle(LAAColor.link)
                    .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "前のフォルダ"))
            .accessibilityIdentifier("laa.drive.browser.back")

            if section != .my {
                Button {
                    dismissSearchFocus()
                    folders = []
                    search = ""
                } label: {
                    section.label.laaTextStyle(.secondary)
                        .foregroundStyle(folders.isEmpty ? LAAColor.text : LAAColor.link)
                }
                .buttonStyle(.plain)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }

            ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                if index > 0 || section != .my {
                    Text("/").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
                Button {
                    dismissSearchFocus()
                    folders = Array(folders.prefix(index + 1))
                    search = ""
                } label: {
                    Text(verbatim: folder.item.name)
                        .laaTextStyle(.secondary)
                        .fontWeight(index == folders.count - 1 ? .semibold : .regular)
                        .lineLimit(1)
                        .foregroundStyle(index == folders.count - 1 ? LAAColor.text : LAAColor.link)
                }
                .buttonStyle(.plain)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .accessibilityIdentifier("laa.drive.browser.breadcrumb")
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LAASpacing.x2) { filterButtons }
            VStack(alignment: .leading, spacing: LAASpacing.x2) { filterButtons }
        }
    }

    @ViewBuilder private var filterButtons: some View {
        ForEach(LAADriveFileFilter.allCases.filter { $0 == .all || availableKinds.contains($0) }, id: \.self) { option in
            Button { fileType = option; dismissSearchFocus() } label: {
                option.label.laaTextStyle(.secondary)
                    .foregroundStyle(option == fileType ? LAAColor.link : LAAColor.secondaryText)
                    .padding(.horizontal, LAASpacing.x2).frame(minHeight: (desktop ? LAACanvas.mac : .iphone).touchTarget)
                    .overlay(alignment: .bottom) {
                        if option == fileType { Rectangle().fill(LAAColor.link).frame(height: LAAStroke.rule) }
                    }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityAddTraits(option == fileType ? .isSelected : [])
                .accessibilityIdentifier("laa.drive.filter.\(option.rawValue)")
        }
    }

    private func searchField(orderedIDs: [String]) -> some View {
        LAASearchField(
            placeholder: LAACopy.chatsSearch,
            text: $search,
            identifier: "laa.drive.browser.search",
            focus: $searchFocused,
            showsDismissWhenFocused: true
        )
        .laaTabBarKeepsVisibleDuringKeyboard(searchFocused)
        .modifier(LAADriveDesktopSearchKeysModifier(
            enabled: desktop,
            onEscape: {
                if !search.isEmpty {
                    search = ""
                }
                dismissSearchFocus()
                listFocused = true
                return .handled
            },
            onDownArrow: {
                guard let firstItemID = orderedIDs.first else { return .ignored }
                dismissSearchFocus()
                keyboardFocusedID = firstItemID
                scrollToFocused(firstItemID, orderedIDs: orderedIDs)
                listFocused = true
                return .handled
            }
        ))
    }

    private var fileMenu: some View {
            LAAChromeIconMenu(systemName: "ellipsis", label: AppLocalization.string("Drive Menu"), identifier: "laa.drive.browser.menu") {
                Picker("Location", selection: Binding(get: { section }, set: { section = $0; folders = []; search = "" })) {
                    ForEach(LAADriveBrowseSection.allCases.filter { $0 != .recent && (account == .workspace || $0 != .shared) }, id: \.self) { $0.label.tag($0) }
                }
                Picker("Sort", selection: $sort) {
                    ForEach(LAADriveBrowseOrder.allCases, id: \.self) { $0.label.tag($0) }
                }
                Button {
                    showSystemFolders.toggle()
                } label: {
                    if showSystemFolders { Label { Text(verbatim: String("システム枠を隠す")) } icon: { LAASymbol("eye.slash") } }
                    else { Label { Text(verbatim: String("システム枠を表示")) } icon: { LAASymbol("eye") } }
                }
                .accessibilityIdentifier("laa.drive.systemFolders.toggle")
                Button("Upload", systemImage: "plus") { upload(folders.last?.id) }
                if let folder = folders.last {
                    Button(String("Save Offline"), systemImage: "arrow.down.circle") { saveFolder(folder) }
                }
                NavigationLink(String("Saved Offline")) { LAADriveOfflineScreen(account: account) }
            }
    }

    private func dismissSearchFocus() {
        searchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @ViewBuilder private func results(_ partitioned: LAADriveDesktopNavigation.PartitionedItems) -> some View {
        if (waiting || displayedKey != key || controller.loading) && controller.items.isEmpty {
            LAALoadingDots()
        } else {
            if let navigationError { Text(verbatim: navigationError).foregroundStyle(LAAColor.attention) }
            if let error = controller.error {
                HStack {
                    Text(verbatim: errorMessage(error)).lineLimit(2)
                    Button(String("Retry")) { Task { await reload(key, debounce: false) } }
                }.laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
            if controller.items.isEmpty && controller.error == nil {
                Text(verbatim: "No Files").laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
            if controller.incompleteSearch == true {
                Text(verbatim: "表示は一部のみです。検索語を絞ってもう一度お試しください。").laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            }
            rows(partitioned.folders)
            if layout == .grid {
                if !partitioned.gridMedia.isEmpty {
                    LazyVGrid(columns: columns, spacing: LAASpacing.x4) {
                        ForEach(partitioned.gridMedia) { cell($0, grid: true) }
                    }
                }
                rows(partitioned.listFiles)
            } else {
                rows(partitioned.listFiles)
            }
            if controller.cursor != nil && controller.error == nil {
                Button("More") { Task { await controller.loadMore(using: load) } }
                    .disabled(controller.loading).frame(minHeight: LAASpacing.minimumTouchTarget).accessibilityIdentifier("laa.drive.browser.more")
            }
        }
    }

    @ViewBuilder private func rows(_ items: [LAADriveListingItem]) -> some View {
        if !items.isEmpty {
            LazyVStack(spacing: 0) {
                ForEach(items) { entry in
                    cell(entry, grid: false)
                }
            }
        }
    }

    @ViewBuilder private func cell(_ entry: LAADriveListingItem, grid: Bool) -> some View {
        let openSelected = Self.isSelected(selectedID: selectedID, entryID: entry.id, account: account)
        let highlighted = LAADriveDesktopNavigation.isHighlighted(
            entryID: entry.id,
            keyboardFocusedID: desktop ? keyboardFocusedID : nil,
            selectedID: selectedID,
            account: account
        )
        Button { select(entry) } label: {
            if grid {
                let cardShape = RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    thumbnail(entry).aspectRatio(4.0 / 3, contentMode: .fit)
                        .overlay(alignment: .bottomTrailing) {
                            if let duration = entry.durationSeconds, entry.item.mimeType.hasPrefix("video/") {
                                Text(verbatim: String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60))
                                    .laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.text)
                                    .padding(4).background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.selectionChip)).padding(4)
                            }
                        }
                    Text(verbatim: entry.item.name).laaTextStyle(.body).fontWeight(.medium).foregroundStyle(LAAColor.text)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(desktop ? LAASpace.s4 : 0)
                .background(highlighted ? LAAColor.selectionFill : .clear, in: cardShape)
                .overlay {
                    if desktop && highlighted {
                        cardShape.strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule)
                    }
                }
            } else {
                let canvas = desktop ? LAACanvas.mac : .iphone
                HStack(spacing: LAASpacing.x2) {
                    LAASymbol(entry.item.symbol).font(.system(size: desktop ? LAAIconSize.inline : LAAIconSize.default))
                        .foregroundStyle(LAAColor.link).accessibilityHidden(true)
                    Text(verbatim: entry.item.name).laaTextStyle(.body).foregroundStyle(LAAColor.text).lineLimit(2)
                    Spacer(minLength: LAASpacing.x2)
                    if !entry.item.isFolder, let text = entry.item.modifiedAt, let date = Self.date(text) {
                        Text(verbatim: LAADateText.relative(date)).laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                    }
                }
                .frame(minHeight: canvas.rowMinHeight)
                .background(highlighted ? LAAColor.selectionFill : .clear)
                .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(LAAListRowStyle()).disabled(resolvingID != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.item.name)).accessibilityValue(Text(verbatim: kind(entry)))
        .accessibilityAddTraits(highlighted || openSelected ? .isSelected : [])
        .accessibilityIdentifier("laa.drive.browser.item.\(entry.id)")
        .contextMenu {
            if let url = entry.safeWebViewURL {
                ShareLink(item: url) { Label(String("Share"), systemImage: "square.and.arrow.up") }
                Button(String("Copy Link"), systemImage: "link") { UIPasteboard.general.url = url }
                Button(String("Open in Drive"), systemImage: "arrow.up.right.square") { UIApplication.shared.open(url) }
            }
            if entry.item.isFolder {
                Button(String("Save Offline"), systemImage: "arrow.down.circle") { saveFolder(entry) }
            } else {
                Button(String("Save Offline"), systemImage: "arrow.down.circle") { saveFile(entry) }
                    .disabled(LAADrivePresentation.reason(entry.item) != nil)
            }
        }
        .id(LAADriveDesktopNavigation.rowScrollID(entry.id))
    }

    /// Matches a browser row against `selectedID`, accepting either a plain
    /// `entry.id` or an account-scoped `"\(account.rawValue):\(entry.id)"`
    /// identifier while rejecting selections belonging to another account.
    nonisolated static func isSelected(
        selectedID: String?,
        entryID: String,
        account: LAADriveAccountID
    ) -> Bool {
        guard let selectedID, !selectedID.isEmpty, !entryID.isEmpty else { return false }
        if selectedID == entryID { return true }
        return selectedID == "\(account.rawValue):\(entryID)"
    }

    static let fractionalISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let basicISO8601Formatter = ISO8601DateFormatter()

    static func date(_ text: String) -> Date? {
        fractionalISO8601Formatter.date(from: text) ?? basicISO8601Formatter.date(from: text)
    }

    private func kind(_ entry: LAADriveListingItem) -> String {
        entry.item.kind == "shortcut" ? AppLocalization.string("Shortcut") : entry.item.kindTitle
    }

    private func select(_ entry: LAADriveListingItem) {
        guard resolvingID == nil else { return }
        navigationError = nil
        guard entry.item.kind == "shortcut" else { navigateOrOpen(entry); return }
        let requested = key
        let visited = Set(folders.map(\.id))
        resolutionGeneration &+= 1
        let generation = resolutionGeneration
        resolvingID = entry.id
        resolutionTask = Task {
            do {
                let target = try await resolveShortcut(entry, visited)
                try Task.checkCancellation()
                guard key == requested, generation == resolutionGeneration else { return }
                resolvingID = nil
                resolutionTask = nil
                navigateOrOpen(target)
            } catch {
                guard key == requested, generation == resolutionGeneration, !Task.isCancelled else { return }
                resolvingID = nil
                resolutionTask = nil
                navigationError = (error as? LAADriveShortcutError)?.message ?? errorMessage(error)
            }
        }
    }

    private func navigateBack() {
        dismissSearchFocus()
        keyboardFocusedID = nil
        if !folders.isEmpty {
            folders.removeLast()
        } else {
            section = .my
        }
        search = ""
        if desktop { listFocused = true }
    }

    private func scrollToFocused(_ entryID: String, orderedIDs: [String]) {
        guard let target = LAADriveDesktopNavigation.scrollTargetID(
            desktop: desktop,
            keyboardFocusedID: entryID,
            orderedIDs: orderedIDs
        ) else { return }
        onScrollToItem?(target)
    }

    private func stepKeyboardSelection(by delta: Int, orderedIDs: [String]) -> KeyPress.Result {
        guard !searchFocused else { return .ignored }
        guard let next = LAADriveDesktopNavigation.step(
            currentKeyboardID: keyboardFocusedID,
            selectedID: selectedID,
            account: account,
            orderedIDs: orderedIDs,
            delta: delta
        ) else { return .ignored }
        keyboardFocusedID = next
        scrollToFocused(next, orderedIDs: orderedIDs)
        return .handled
    }

    private func handleReturnKey(orderedItems: [LAADriveListingItem]) -> KeyPress.Result {
        guard !searchFocused, resolvingID == nil else { return .ignored }
        let orderedIDs = orderedItems.map(\.id)
        guard let action = LAADriveDesktopNavigation.returnAction(
            currentKeyboardID: keyboardFocusedID,
            selectedID: selectedID,
            account: account,
            orderedIDs: orderedIDs
        ) else { return .ignored }
        switch action {
        case .open(let id):
            guard let target = orderedItems.first(where: { $0.id == id }) else { return .ignored }
            select(target)
            return .handled
        case .highlight(let id):
            keyboardFocusedID = id
            scrollToFocused(id, orderedIDs: orderedIDs)
            return .handled
        }
    }

    private func handleEscapeKey() -> KeyPress.Result {
        guard let action = LAADriveDesktopNavigation.escapeAction(
            searchFocused: searchFocused,
            searchText: search,
            keyboardFocusedID: keyboardFocusedID,
            hasFolderTrail: !folders.isEmpty,
            sectionIsMy: section == .my
        ) else { return .ignored }
        switch action {
        case .dismissSearch(let clearText):
            if clearText { search = "" }
            dismissSearchFocus()
            listFocused = true
        case .clearKeyboardFocus:
            keyboardFocusedID = nil
        case .navigateUp:
            navigateBack()
        }
        return .handled
    }

    private func navigateOrOpen(_ entry: LAADriveListingItem) {
        dismissSearchFocus()
        if entry.item.isFolder {
            guard !folders.contains(where: { $0.id == entry.id }) else {
                navigationError = AppLocalization.string("This folder is already in the current path.")
                return
            }
            keyboardFocusedID = nil
            folders.append(entry)
            search = ""
            if desktop { listFocused = true }
        } else {
            if desktop {
                keyboardFocusedID = entry.id
                listFocused = true
            }
            var images = visibleItems.map(\.item).filter { entry.item.isMedia ? $0.isMedia : $0.isImage }
            if entry.item.isImage && !images.contains(where: { $0.id == entry.id }) { images.append(entry.item) }
            open(entry, images)
        }
    }

    private func cancelResolution() {
        resolutionGeneration &+= 1
        resolutionTask?.cancel()
        resolutionTask = nil
        resolvingID = nil
    }

    private func thumbnail(_ entry: LAADriveListingItem) -> some View {
        LAADriveBrowserThumbnail(entry: entry, revision: revision, account: account, load: loadThumbnail)
            .accessibilityHidden(true)
    }

    /// A quiet frame while a file is held over the list: enough to show where
    /// it lands, without covering the files.
    @ViewBuilder private var dropTarget: some View {
        if dropTargeted {
            RoundedRectangle(cornerRadius: LAARadius.card)
                .strokeBorder(LAAColor.link, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .background(LAAColor.link.opacity(0.06), in: RoundedRectangle(cornerRadius: LAARadius.card))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Only the first file is taken: the upload sheet sends one file at a time.
    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? item as? URL
                guard let url else { return }
                Task { @MainActor in receive(url) }
            }
            return true
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return false }
        // The representation's URL is removed when this handler returns, so the
        // copy is made first and the sheet reads that copy.
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            guard let url, let copy = try? LAADriveBrowserView.copyForDrop(url) else { return }
            Task { @MainActor in droppedFile = DroppedFile(url: copy) }
        }
        return true
    }

    private func receive(_ url: URL) {
        do { droppedFile = DroppedFile(url: try Self.copyForDrop(url)) }
        catch { navigationError = "ドロップしたファイルを読み込めませんでした。" }
    }

    /// Copies a dropped file (which may be another app's, security-scoped)
    /// beside the upload's own temporary files, so the sheet can read it.
    private nonisolated static func copyForDrop(_ url: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DriveDrop-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent.isEmpty ? "file" : url.lastPathComponent
        let target = folder.appendingPathComponent(name)
        do { try FileManager.default.copyItem(at: url, to: target) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        return target
    }

    private func reload(_ requested: LoadKey, debounce: Bool) async {
        guard !Task.isCancelled, key == requested else { return }
        if let previous = displayedKey,
           previous.revision != requested.revision || previous.account != requested.account || previous.section != requested.section ||
           previous.folderID != requested.folderID || previous.search != requested.search || previous.fileType != requested.fileType || previous.order != requested.order {
            controller.invalidate()
        }
        waiting = controller.items.isEmpty
        displayedKey = requested
        navigationError = nil
        do {
            if debounce && !requested.search.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
            try Task.checkCancellation()
            guard key == requested else { return }
            waiting = false
            let query = LAADriveBrowseQuery(account: requested.account, section: requested.section, folderID: requested.folderID, search: requested.search, fileType: requested.fileType, order: requested.order)
            await controller.reload(query, cached: cached(query), using: load)
        } catch is CancellationError {
            if key == requested { waiting = false }
        } catch { waiting = false }
    }
}

/// Pure visual ordering and keyboard-navigation logic for Mac Drive browser.
/// Keeps keyboard traversal aligned with rendered folder/grid/list sections,
/// supports ↑/↓ highlight stepping, Return activation, and layered Escape
/// (search dismissal → focus clear → parent folder navigation).
enum LAADriveDesktopNavigation {
    enum ReturnAction: Equatable, Sendable {
        case open(String)
        case highlight(String)
    }

    enum EscapeAction: Equatable, Sendable {
        case dismissSearch(clearText: Bool)
        case clearKeyboardFocus
        case navigateUp
    }

    struct PartitionedItems {
        let folders: [LAADriveListingItem]
        let gridMedia: [LAADriveListingItem]
        let listFiles: [LAADriveListingItem]
        let ordered: [LAADriveListingItem]
    }

    static func partition(_ items: [LAADriveListingItem], isGrid: Bool) -> PartitionedItems {
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        let folders = unique.filter { $0.item.isFolder }
        if isGrid {
            let gridMedia = unique.filter { !$0.item.isFolder && ($0.item.isImage || $0.item.isMedia) }
            let listFiles = unique.filter { !$0.item.isFolder && !$0.item.isImage && !$0.item.isMedia }
            return PartitionedItems(
                folders: folders,
                gridMedia: gridMedia,
                listFiles: listFiles,
                ordered: folders + gridMedia + listFiles
            )
        } else {
            let listFiles = unique.filter { !$0.item.isFolder }
            return PartitionedItems(
                folders: folders,
                gridMedia: [],
                listFiles: listFiles,
                ordered: folders + listFiles
            )
        }
    }

    static func deduplicated(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    /// Reconciles `keyboardFocusedID` against currently visible item IDs.
    static func reconcileFocus(currentKeyboardID: String?, orderedIDs: [String]) -> String? {
        guard let currentKeyboardID, deduplicated(orderedIDs).contains(currentKeyboardID) else {
            return nil
        }
        return currentKeyboardID
    }

    /// Returns the active highlighted entry ID: explicit keyboard focus takes
    /// precedence, falling back to the open `selectedID` when visible.
    static func activeHighlightID(
        keyboardFocusedID: String?,
        selectedID: String?,
        account: LAADriveAccountID,
        orderedIDs: [String]
    ) -> String? {
        let unique = deduplicated(orderedIDs)
        if let keyboardFocusedID, unique.contains(keyboardFocusedID) {
            return keyboardFocusedID
        }
        if let selectedID {
            return unique.first {
                LAADriveBrowserView.isSelected(selectedID: selectedID, entryID: $0, account: account)
            }
        }
        return nil
    }

    /// Steps ↑ (`delta: -1`) or ↓ (`delta: 1`) through `orderedIDs`, anchoring
    /// from `keyboardFocusedID` or the currently opened `selectedID`.
    static func step(
        currentKeyboardID: String?,
        selectedID: String?,
        account: LAADriveAccountID,
        orderedIDs: [String],
        delta: Int
    ) -> String? {
        let unique = deduplicated(orderedIDs)
        guard !unique.isEmpty else { return nil }
        let anchor = activeHighlightID(
            keyboardFocusedID: currentKeyboardID,
            selectedID: selectedID,
            account: account,
            orderedIDs: unique
        )
        let index = anchor.flatMap { unique.firstIndex(of: $0) }
        guard let next = LAAWorkDesktopList.next(current: index, count: unique.count, delta: delta) else {
            return nil
        }
        return unique[next]
    }

    /// Determines Return key behavior: activates the highlighted entry, or
    /// highlights the first entry when none is active yet.
    static func returnAction(
        currentKeyboardID: String?,
        selectedID: String?,
        account: LAADriveAccountID,
        orderedIDs: [String]
    ) -> ReturnAction? {
        let unique = deduplicated(orderedIDs)
        guard !unique.isEmpty else { return nil }
        if let active = activeHighlightID(
            keyboardFocusedID: currentKeyboardID,
            selectedID: selectedID,
            account: account,
            orderedIDs: unique
        ) {
            return .open(active)
        }
        return unique.first.map(ReturnAction.highlight)
    }

    /// Determines Escape key behavior in priority order:
    /// 1) dismiss search focus (clearing query when non-empty),
    /// 2) clear keyboard focus highlight,
    /// 3) navigate up one folder or back to My Drive.
    static func escapeAction(
        searchFocused: Bool,
        searchText: String,
        keyboardFocusedID: String?,
        hasFolderTrail: Bool,
        sectionIsMy: Bool
    ) -> EscapeAction? {
        if searchFocused {
            return .dismissSearch(clearText: !searchText.isEmpty)
        }
        if keyboardFocusedID != nil {
            return .clearKeyboardFocus
        }
        if hasFolderTrail || !sectionIsMy {
            return .navigateUp
        }
        return nil
    }

    /// Returns whether an entry row/card should render with the active highlight.
    /// While keyboard navigation has an explicit cursor, only that entry highlights
    /// so the Return target stays unambiguous; otherwise follows `selectedID`.
    static func isHighlighted(
        entryID: String,
        keyboardFocusedID: String?,
        selectedID: String?,
        account: LAADriveAccountID
    ) -> Bool {
        if let keyboardFocusedID, !keyboardFocusedID.isEmpty {
            return keyboardFocusedID == entryID
        }
        return LAADriveBrowserView.isSelected(selectedID: selectedID, entryID: entryID, account: account)
    }

    /// Stable `ScrollViewReader` anchor ID for a Drive entry row or grid card.
    static func rowScrollID(_ entryID: String) -> String {
        "drive-item-\(entryID)"
    }

    /// Resolves the `ScrollViewReader` target ID for Mac keyboard navigation,
    /// returning `nil` on iPhone, when focus is cleared, or when the entry is absent.
    static func scrollTargetID(
        desktop: Bool,
        keyboardFocusedID: String?,
        orderedIDs: [String]
    ) -> String? {
        guard desktop, let keyboardFocusedID, !keyboardFocusedID.isEmpty,
              deduplicated(orderedIDs).contains(keyboardFocusedID) else {
            return nil
        }
        return rowScrollID(keyboardFocusedID)
    }
}

private struct LAADriveDesktopKeyboardModifier: ViewModifier {
    let enabled: Bool
    let focused: FocusState<Bool>.Binding
    let searchFocused: Bool
    let onUp: () -> KeyPress.Result
    let onDown: () -> KeyPress.Result
    let onReturn: () -> KeyPress.Result

    func body(content: Content) -> some View {
        if enabled {
            content
                .focusable()
                .focusEffectDisabled()
                .focused(focused)
                .onAppear {
                    if !searchFocused {
                        focused.wrappedValue = true
                    }
                }
                .onKeyPress(.upArrow, action: onUp)
                .onKeyPress(.downArrow, action: onDown)
                .onKeyPress(.return, action: onReturn)
        } else {
            content
        }
    }
}

private struct LAADriveDesktopEscapeModifier: ViewModifier {
    let enabled: Bool
    let onEscape: () -> KeyPress.Result

    func body(content: Content) -> some View {
        if enabled {
            content.onKeyPress(.escape, action: onEscape)
        } else {
            content
        }
    }
}

private struct LAADriveDesktopSearchKeysModifier: ViewModifier {
    let enabled: Bool
    let onEscape: () -> KeyPress.Result
    let onDownArrow: () -> KeyPress.Result

    func body(content: Content) -> some View {
        if enabled {
            content
                .onKeyPress(.escape, action: onEscape)
                .onKeyPress(.downArrow, action: onDownArrow)
        } else {
            content
        }
    }
}

// LAA Drive controls stay in English. Use verbatim text for keys the
// upstream app already translates; LAA-only keys stay English in the catalog.
private extension LAADriveBrowseSection {
    var label: Text {
        switch self {
        case .my: Text(verbatim: "My Drive")
        case .shared: Text("Shared Drives")
        case .sharedWithMe: Text("Shared Items")
        case .recent: Text(verbatim: "Recent")
        case .starred: Text(verbatim: "Starred")
        }
    }
}

private extension LAADriveFileFilter {
    var label: Text {
        switch self {
        case .all: Text(verbatim: "All")
        case .video: Text(verbatim: "Video")
        case .image: Text(verbatim: "Images")
        case .document: Text(verbatim: "Documents")
        }
    }
}

private extension LAADriveBrowseOrder {
    var label: Text { Text(verbatim: self == .name ? "Name" : "Modified") }
}

@MainActor
struct LAADriveBrowserThumbnail: View {
    let entry: LAADriveListingItem
    let revision: Int
    var account: LAADriveAccountID = .workspace
    let load: LAADriveBrowserView.ThumbnailLoader
    @State private var image: UIImage?

    private struct Key: Equatable {
        let revision: Int
        let account: LAADriveAccountID
        let id: String
        let version: String?
        let hasThumbnail: Bool?
    }
    private var key: Key {
        .init(revision: revision, account: account, id: entry.id, version: entry.thumbnailVersion ?? entry.version, hasThumbnail: entry.hasThumbnail)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: LAARadius.card).fill(LAAColor.subtleSurface)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: LAARadius.card))
            } else {
                LAASymbol(entry.item.kind == "shortcut" ? "arrow.turn.up.right" : entry.item.symbol)
                    .laaTextStyle(.body).foregroundStyle(LAAColor.link)
            }
        }
        .task(id: key) {
            image = nil
            guard entry.hasThumbnail == true else { return }
            image = LAADriveDecodedThumbnails.value(entry: entry, revision: revision, account: account)
            if image != nil { return }
            do {
                guard let data = try await load(entry), data.count <= 2 * 1024 * 1024 else { return }
                try Task.checkCancellation()
                let decoded = await Task.detached(priority: .utility) { () -> CGImage? in
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 480,
                        kCGImageSourceShouldCacheImmediately: true
                      ] as CFDictionary)
                }.value
                try Task.checkCancellation()
                guard let thumbnail = decoded else { return }
                image = UIImage(cgImage: thumbnail)
                if let image { LAADriveDecodedThumbnails.insert(image, entry: entry, revision: revision, account: account) }
            } catch { }
        }
        .onDisappear { image = nil }
    }
}
@MainActor enum LAADriveDecodedThumbnails {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>(); cache.countLimit = 100; cache.totalCostLimit = 16 * 1024 * 1024; return cache
    }()
    private static func key(_ entry: LAADriveListingItem, _ revision: Int, _ account: LAADriveAccountID) -> NSString {
        "\(revision):\(account.rawValue):\(entry.id):\(entry.thumbnailVersion ?? entry.version ?? "none")" as NSString
    }
    static func value(entry: LAADriveListingItem, revision: Int, account: LAADriveAccountID = .workspace) -> UIImage? {
        guard entry.hasThumbnail == true, entry.thumbnailVersion ?? entry.version != nil else { return nil }
        return images.object(forKey: key(entry, revision, account))
    }
    static func invalidate(entry: LAADriveListingItem, revision: Int, account: LAADriveAccountID = .workspace) {
        images.removeObject(forKey: key(entry, revision, account))
    }
    static func insert(_ image: UIImage, entry: LAADriveListingItem, revision: Int, account: LAADriveAccountID = .workspace) {
        guard entry.thumbnailVersion ?? entry.version != nil else { return }
        images.setObject(image, forKey: key(entry, revision, account), cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }
    static func removeAll() { images.removeAllObjects() }
}
#endif
