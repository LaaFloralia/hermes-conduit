#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAStudioReferencePicker: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    var browsing = false
    let selected: (String) -> Void
    @State private var reference: URL?
    @StateObject private var browser = LAADriveBrowseController()
    @State private var search = ""
    @State private var folder: String?
    @State private var parents: [String?] = []
    var body: some View {
        if browsing { contents }
        else { NavigationStack { contents }.tint(LAAColor.link) }
    }

    private var contents: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    if folder != nil {
                        LAAChromeIconButton(systemName: "chevron.left", label: "Back", identifier: "laa.studio.reference.back") {
                            folder = parents.isEmpty ? nil : parents.removeLast(); Task { await load() }
                        }
                    }
                    if let reference, browsing {
                        Link(destination: reference) {
                            Text(verbatim: "Open in Drive").laaControlHitTarget()
                        }.accessibilityIdentifier("laa.atelier.library.reference.open")
                    }
                    ForEach(browser.items) { entry in
                        Button {
                            if entry.item.kind == "folder" {
                                parents.append(folder); folder = entry.id; Task { await load() }
                            } else {
                                let link = entry.safeWebViewURL?.absoluteString ?? "https://drive.google.com/file/d/\(entry.id)/view"
                                if browsing { reference = LAAStudioMedia.driveURL(link) }
                                else { selected(entry.item.name + "\n" + link); dismiss() }
                            }
                        } label: {
                            HStack(spacing: LAASpacing.x2) {
                                LAAIconImage(entry.item.kind == "folder" ? .folder : .doc, size: LAAIconSize.row)
                                    .foregroundStyle(LAAColor.link)
                                Text(verbatim: entry.item.name)
                            }
                            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(LAAListRowStyle())
                    }
                    if browser.cursor != nil {
                        Button { Task { await browser.loadMore(using: page) } } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: LAAType.iconButton.icon * LAAType.platformScale))
                                .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(verbatim: "Show More"))
                        .accessibilityIdentifier("laa.studio.reference.more")
                    }
                    if browser.error != nil { LAAStudioConnectionLine(message: "Driveを読み込めません") { Task { await load() } } }
                    if browser.loading && browser.items.isEmpty { LAALoadingDots() }
                }.padding(LAASpacing.horizontal)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LAAColor.background).searchable(text: $search, prompt: "Search")
                .onSubmit(of: .search) { Task { await load() } }
                .navigationTitle(Text(verbatim: browsing ? "References" : "Attach Reference")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !browsing { ToolbarItem(placement: .cancellationAction) { Button(String("Cancel")) { dismiss() } } }
                }
                .task(id: bridge.revision) { browser.invalidate(); folder = nil; parents = []; reference = nil; await load() }
    }
    @MainActor private func page(_ query: LAADriveBrowseQuery) async throws -> LAADriveListingPage {
        try await LAADriveData.listingPage(query, bridge: bridge)
    }
    @MainActor private func load() async {
        await browser.reload(.init(section: .my, folderID: folder, search: search), using: page)
    }
}
#endif
