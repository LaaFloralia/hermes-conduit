#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

final class LAABrainTests: XCTestCase {
    private func file(_ path: String) throws -> LAABrainFile {
        let id = LAABrainReference(path: path, includeInbox: false).id
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "path": path, "title": path, "modifiedAt": "2026-10-29T00:00:00Z", "area": "default"])
        return try JSONDecoder().decode(LAABrainFile.self, from: data)
    }

    func testCreateUsesInboxAndSuffixAndRejectsUnsafeNamesAndLargeContent() throws {
        let request = try XCTUnwrap(LAABrainCreateBody.make(name: " 買い物.md ", content: "# 買い物\n"))
        XCTAssertEqual(request.path, "Inbox/買い物.md")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String])
        XCTAssertEqual(object["onConflict"], "suffix")
        XCTAssertNil(object["overwrite"])
        for name in ["", "../secret", ".hidden", "a:b", "a\\b", "a\nb"] {
            XCTAssertNil(LAABrainCreateBody.make(name: name, content: "x"), name)
        }
        XCTAssertNil(LAABrainCreateBody.make(name: "large", content: String(repeating: "a", count: 48 * 1024 + 1)))
    }

    func testFoldersAndPathResolutionDoNotGuessAmbiguousNames() throws {
        let files = try ["Company/Note.md", "Guide/Note.md", "Company/Sub/Other.md"].map(file)
        XCTAssertEqual(LAABrainPaths.folders(in: files, parent: ""), ["Company", "Guide"])
        XCTAssertEqual(LAABrainPaths.folders(in: files, parent: "Company"), ["Sub"])
        XCTAssertEqual(LAABrainPaths.resolve("Note#part|title", currentPath: "Company/Start.md", files: files)?.path, "Company/Note.md")
        XCTAssertEqual(LAABrainPaths.resolve("../Guide/Note.md", currentPath: "Company/Start.md", files: files)?.path, "Guide/Note.md")
        XCTAssertNil(LAABrainPaths.resolve("Note", currentPath: "Elsewhere/Start.md", files: files))
        XCTAssertNil(LAABrainPaths.resolve("../../outside", currentPath: "Company/Start.md", files: files))
    }

    func testDocumentKeepsFrontmatterUnknownSyntaxAndImages() throws {
        let source = "---\nstatus: 草案\n---\n# Heading\n\n::: strange\n![map](../Assets/map.png)\n[[Other|次へ]]\n`[[Other]]`\n"
        let doc = LAABrainDocument(source)
        XCTAssertEqual(doc.frontmatter, "---\nstatus: 草案\n---")
        let parts = doc.parts(currentPath: "Company/Start.md", files: [try file("Company/Other.md")])
        XCTAssertTrue(parts.contains(.raw("::: strange")))
        XCTAssertTrue(parts.contains(.image("![map](../Assets/map.png)")))
        let rendered = parts.compactMap { if case .markdown(let text) = $0 { return text }; return nil }.joined(separator: "\n")
        XCTAssertTrue(rendered.contains("[次へ](laabrain://note/"))
        XCTAssertTrue(rendered.contains("`[[Other]]`"))
        XCTAssertEqual(LAABrainDocument("---\nunfinished").body, "---\nunfinished")
        XCTAssertNil(LAABrainDocument("---\nunfinished").frontmatter)
    }

    func testLongCodeFenceIsNotMistakenForAClosingFence() {
        let doc = LAABrainDocument("````\n```\n![not-an-image](a.png)\n````\n")
        let parts = doc.parts(currentPath: "Start.md", files: [])
        XCTAssertFalse(parts.contains { if case .image = $0 { return true }; return false })
    }

    func testInlineCodeDoesNotResolveWikisOrEmbeds() throws {
        let source = "`![[Other]]` and ``[[Other]] ![x](image.png)`` and [[Other]]"
        let parts = LAABrainDocument(source).parts(currentPath: "Company/Start.md", files: [try file("Company/Other.md")])
        XCTAssertFalse(parts.contains { if case .image = $0 { return true }; return false })
        let text = parts.compactMap { if case .markdown(let value) = $0 { return value }; return nil }.joined()
        XCTAssertTrue(text.contains("`![[Other]]`"))
        XCTAssertTrue(text.contains("``[[Other]] ![x](image.png)``"))
        XCTAssertTrue(text.contains("[Other](laabrain://note/"))
    }

    func testURLAndFileIdUsePercentEncodingAndNFC() throws {
        let route = try XCTUnwrap(LAABrainPaths.request("/v1/brain/search", items: [URLQueryItem(name: "q", value: "色 & 形 C++")], includeInbox: true))
        let components = try XCTUnwrap(URLComponents(string: route))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "q" })?.value, "色 & 形 C++")
        XCTAssertTrue(route.contains("C%2B%2B"))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "audience" })?.value, "owner")
        XCTAssertEqual(LAABrainReference(path: "é.md", includeInbox: false).id,
                       LAABrainReference(path: "e\u{301}.md", includeInbox: false).id)
    }

    func testHeadingsFootnotesHighlightsAndMultipleEmbedsKeepTheirSource() throws {
        let source = "---\nstatus: draft\n---\n# 見出し\n[[Other#詳細|次へ]] と [^注]\n==強調==\n前 ![[Other#詳細]] 間 ![図](../Assets/図.png) 後\n[^注]: 脚注の本文\n## 詳細\n本文\n# 続き\n"
        let document = LAABrainDocument(source)
        let files = try ["Company/Start.md", "Company/Other.md"].map(file)
        let parts = document.parts(currentPath: "Company/Start.md", files: files)
        XCTAssertEqual(document.properties.first?.name, "status")
        XCTAssertEqual(document.properties.first?.value, "draft")
        XCTAssertTrue(parts.contains(.heading(source: "# 見出し", title: "見出し")))
        XCTAssertTrue(parts.contains(.highlight("==強調==")))
        XCTAssertTrue(parts.contains(.image("![[Other#詳細]]")))
        XCTAssertTrue(parts.contains(.image("![図](../Assets/図.png)")))
        XCTAssertTrue(parts.contains(.footnote(id: "注", text: "脚注の本文")))
        let rendered = parts.compactMap { if case .markdown(let text) = $0 { return text }; return nil }.joined(separator: "\n")
        XCTAssertTrue(rendered.contains("laabrain://note/"))
        XCTAssertTrue(rendered.contains("laabrain://footnote/"))
        XCTAssertTrue(rendered.contains("前 "))
        XCTAssertTrue(rendered.contains(" 間 "))
        XCTAssertTrue(rendered.contains(" 後"))
        XCTAssertEqual(document.section("詳細"), "## 詳細\n本文")
        XCTAssertEqual(LAABrainEmbedSpec.parse("![[Other#詳細|別名]]")?.anchor, "詳細")
        XCTAssertEqual(LAABrainPaths.resolve("#見出し", currentPath: "Company/Start.md", files: files)?.path, "Company/Start.md")
    }

    func testSyncConflictNamesPointToOriginal() throws {
        let conflict = try file("Folder/Note.sync-conflict-20261101-123456-ABCD123.md")
        XCTAssertEqual(conflict.conflictOriginalPath, "Folder/Note.md")
        XCTAssertNil(try file("Folder/Note.md").conflictOriginalPath)
    }

    func testHasRecoveryEntriesReflectsSaveJournalContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brain-recovery-vis-\(UUID().uuidString)", isDirectory: true)
        let otherRoot = FileManager.default.temporaryDirectory.appendingPathComponent("brain-recovery-other-\(UUID().uuidString)", isDirectory: true)
        let journalDir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-recovery-journal-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: otherRoot)
            try? FileManager.default.removeItem(at: journalDir)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        let journal = LAABrainSaveJournal(directory: journalDir)

        XCTAssertFalse(LAABrainView.hasRecoveryEntries(root: root, journal: journal))
        _ = try journal.record(vault: LAABrainSaveJournal.vaultID(root), path: "Note.md", kind: .displaced, bytes: Data("saved".utf8))
        XCTAssertTrue(LAABrainView.hasRecoveryEntries(root: root, journal: journal))
        XCTAssertFalse(LAABrainView.hasRecoveryEntries(root: otherRoot, journal: journal))
    }

    func testHierarchyDestinationsAndInboxParent() {
        let folders = ["Brain", "Brain/Inbox", "Brain/Company", "HQ", "HQ/tools"]
        XCTAssertEqual(LAABrainHierarchy.brainDestination(in: folders), "Brain")
        XCTAssertEqual(LAABrainHierarchy.hqDestination(in: folders), "HQ")
        XCTAssertEqual(LAABrainHierarchy.inboxParent(in: folders), "Brain/Inbox")
        XCTAssertEqual(LAABrainHierarchy.brainDestination(in: folders, rootName: "Brain"), "")

        let lowercaseHQ = ["Brain", "hq", "hq/roles"]
        XCTAssertEqual(LAABrainHierarchy.hqDestination(in: lowercaseHQ), "hq")
        XCTAssertEqual(LAABrainHierarchy.inboxParent(in: lowercaseHQ), "Brain/Inbox")

        let directVault = ["Company", "Assets"]
        XCTAssertEqual(LAABrainHierarchy.brainDestination(in: directVault), "")
        XCTAssertEqual(LAABrainHierarchy.hqDestination(in: directVault), "HQ")
        // HQ chosen directly: the HQ row opens the root, Brain asks for the container.
        let hqRoot = ["design", "guide", "tools"]
        XCTAssertEqual(LAABrainHierarchy.hqDestination(in: hqRoot, rootName: "HQ"), "")
        XCTAssertEqual(LAABrainHierarchy.brainDestination(in: hqRoot, rootName: "HQ"), "Brain")
        XCTAssertTrue(LAABrainHierarchy.isMissingContainer("Brain", in: hqRoot))
        XCTAssertTrue(LAABrainHierarchy.isMissingContainer("HQ", in: directVault))
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("HQ", in: folders))
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("HQ/tools", in: folders))
        XCTAssertEqual(LAABrainHierarchy.hqDestination(in: folders, rootName: "LAA"), "HQ")
        XCTAssertEqual(LAABrainHierarchy.inboxParent(in: directVault), "Inbox")
    }

    /// Owner, 2026-12-04: Doc's first page shows Inbox with Daily Note, Brain and HQ.
    func testInboxRowDestinationForEveryRoot() {
        // The folder that holds Brain and HQ.
        let container = ["Brain", "Brain/Inbox", "Brain/Company", "HQ"]
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: container, rootName: "LAA"), "Brain/Inbox")
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("Brain/Inbox", in: container))
        // Brain chosen directly (iPhone) or the Mac's ~/Brain, and the Bridge's vault listing.
        let brainRoot = ["Company", "Inbox", "Memory"]
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: brainRoot, rootName: "Brain"), "Inbox")
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: brainRoot), "Inbox")
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("Inbox", in: brainRoot))
        // A Brain with no Inbox yet still opens Inbox, where new notes go.
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: ["Company"], rootName: "Brain"), "Inbox")
        // HQ chosen directly: Inbox is outside it, so the row asks for the container.
        let hqRoot = ["design", "tools"]
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: hqRoot, rootName: "HQ"), "Brain/Inbox")
        XCTAssertEqual(LAABrainHierarchy.inboxDestination(in: hqRoot, rootName: "hq"), "Brain/Inbox")
        XCTAssertTrue(LAABrainHierarchy.isMissingContainer("Brain/Inbox", in: hqRoot))
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("Company/Inbox", in: hqRoot))
        XCTAssertFalse(LAABrainHierarchy.isMissingContainer("", in: hqRoot))
    }

    func testRemoteFolderPinCanOpenDirectlyAndSurvivesMissingListing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try LAABrainPins.save(["Shared/Research/"], root: nil, directory: directory)
        let stored = try LAABrainPins.load(root: nil, directory: directory)
        let present = LAABrainRootRows(folders: ["Shared", "Shared/Research"], pins: stored)
        XCTAssertEqual(present.pinnedFolderRoute(for: "Shared/Research"), .folder("Shared/Research"))
        let missing = LAABrainRootRows(folders: ["Shared"], pins: stored)
        XCTAssertNil(missing.pinnedFolderRoute(for: "Shared/Research"))
        let reloaded = try LAABrainPins.load(root: nil, directory: directory)
        XCTAssertEqual(reloaded, stored)
        XCTAssertEqual(LAABrainRootRows(folders: ["Shared/Research"], pins: reloaded).pinnedFolderRoute(for: "Shared/Research"),
                       .folder("Shared/Research"))
    }

    func testBackTitlesRoutePathsPinsAndRouteUpdates() {
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: ""), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: "Brain"), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: "HQ"), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: "Brain/Company"), "Brain")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: "Brain/Company/Sub"), "Company")

        XCTAssertEqual(LAABrainHierarchy.backLabel("Doc"), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backLabel("Knowledge"), "Knowledge")
        XCTAssertEqual(LAABrainHierarchy.backLabel("  "), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backLabel("123456789012"), "123456789012")
        XCTAssertEqual(LAABrainHierarchy.backLabel("1234567890123"), "12345678901…")
        XCTAssertEqual(LAABrainHierarchy.backLabel("社長の判断と学びの記録帳その二"), "社長の判断と学びの記録…")

        XCTAssertEqual(LAABrainHierarchy.backTitle(for: [LAABrainRoute]()), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: [.note(LAABrainReference(path: "Brain/daily journal/2026-12/2026-12-02.md", includeInbox: true))]), "Doc")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: [.folder("Brain"), .note(LAABrainReference(path: "Brain/Start.md", includeInbox: true))]), "Brain")
        XCTAssertEqual(LAABrainHierarchy.backTitle(for: [.folder("Brain"), .folder("Brain/Company"), .note(LAABrainReference(path: "Brain/Company/Start.md", includeInbox: true))]), "Company")

        XCTAssertEqual(
            LAABrainHierarchy.routePath(to: "Brain/Company/Sub"),
            [.folder("Brain"), .folder("Brain/Company"), .folder("Brain/Company/Sub")]
        )
        XCTAssertEqual(LAABrainHierarchy.routePath(to: ""), [.folder("")])

        let pins: Set<String> = ["Brain/Company/A.md", "Brain/Company/Sub/B.md", "HQ/C.md"]
        XCTAssertEqual(
            LAABrainHierarchy.updatedPins(pins, renamingItem: "Brain/Company/A.md", to: "Brain/Company/Alpha.md", isFolder: false),
            ["Brain/Company/Alpha.md", "Brain/Company/Sub/B.md", "HQ/C.md"]
        )
        XCTAssertEqual(
            LAABrainHierarchy.updatedPins(pins, renamingItem: "Brain/Company", to: "Brain/Org", isFolder: true),
            ["Brain/Org/A.md", "Brain/Org/Sub/B.md", "HQ/C.md"]
        )
        XCTAssertEqual(
            LAABrainHierarchy.updatedPins(pins, removingItem: "Brain/Company", isFolder: true),
            ["HQ/C.md"]
        )

        let routes: [LAABrainRoute] = [.folder("Brain"), .folder("Brain/Company"), .folder("Brain/Company/Sub")]
        XCTAssertEqual(
            LAABrainHierarchy.updatedRoutePath(routes, renamingFolder: "Brain/Company", to: "Brain/Org"),
            [.folder("Brain"), .folder("Brain/Org"), .folder("Brain/Org/Sub")]
        )
        XCTAssertEqual(
            LAABrainHierarchy.updatedRoutePath(routes, removingFolder: "Brain/Company"),
            [.folder("Brain")]
        )
    }

    func testFolderSortByNameAndUpdatedNewestFirst() {
        let files = [
            LAABrainFile(id: "1", path: "Brain/Inbox/Alpha.md", title: "Alpha", modifiedAt: "2026-12-01T10:00:00Z", area: "inbox", unreadable: nil),
            LAABrainFile(id: "2", path: "Brain/Inbox/Zeta.md", title: "Zeta", modifiedAt: "2026-12-04T15:30:00.250Z", area: "inbox", unreadable: nil),
            LAABrainFile(id: "3", path: "Brain/Inbox/Beta.md", title: "Beta", modifiedAt: "", area: "inbox", unreadable: nil),
            LAABrainFile(id: "4", path: "Brain/Inbox/Gamma.md", title: "Gamma", modifiedAt: "2026-12-04T15:30:00.250Z", area: "inbox", unreadable: nil),
        ]

        XCTAssertEqual(
            LAABrainHierarchy.sortedFiles(files, by: .name).map(\.title),
            ["Alpha", "Beta", "Gamma", "Zeta"]
        )
        // Updated newest-first: tied timestamps break by title ascending, undated placed last.
        XCTAssertEqual(
            LAABrainHierarchy.sortedFiles(files, by: .updated).map(\.title),
            ["Gamma", "Zeta", "Alpha", "Beta"]
        )

        // Subfolders sort by newest descendant file when `.updated` is active.
        let nested = [
            LAABrainFile(id: "a", path: "Brain/Company/Old.md", title: "Old", modifiedAt: "2026-11-10T01:00:00Z", area: "company", unreadable: nil),
            LAABrainFile(id: "b", path: "Brain/Personal/Sub/Fresh.md", title: "Fresh", modifiedAt: "2026-12-05T02:00:00Z", area: "personal", unreadable: nil),
        ]
        XCTAssertEqual(
            LAABrainHierarchy.sortedFolderNames(["Personal", "Company", "Empty"], parent: "Brain", files: nested, by: .name),
            ["Company", "Empty", "Personal"]
        )
        XCTAssertEqual(
            LAABrainHierarchy.sortedFolderNames(["Company", "Empty", "Personal"], parent: "Brain", files: nested, by: .updated),
            ["Personal", "Company", "Empty"]
        )

        // Badge formatting in JST.
        let jst = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(LAABrainHierarchy.updatedBadge(for: "2026-12-04T06:00:00Z", timeZone: jst), "12/4 更新")
        XCTAssertEqual(LAABrainHierarchy.updatedBadge(for: "2026-12-04T16:00:00.123Z", timeZone: jst), "12/5 更新")
        XCTAssertNil(LAABrainHierarchy.updatedBadge(for: "", timeZone: jst))
        XCTAssertEqual(LAABrainFolderSort.name.toggled, .updated)
        XCTAssertEqual(LAABrainFolderSort.updated.toggled, .name)
    }

    func testPhoneLifecycleGatesOffTabLoadsRedundantReloadsEdgeSwipeAndHeaderChrome() {
        // Off-tab or backgrounded iPhone Doc must not kick off vault scans or Bridge pagination.
        XCTAssertTrue(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true))
        XCTAssertFalse(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false))
        XCTAssertFalse(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true))
        XCTAssertFalse(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true))
        // Deep links (Daily Note / Chat Doc link / Quick Search) and snapshot fixtures still load.
        XCTAssertTrue(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: false, hasPendingRoute: true))
        XCTAssertTrue(LAABrainPhoneLifecycle.shouldLoad(scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true, fixtureActive: true))

        // Returning to an already-loaded Doc tab skips redundant reloads when source & revision match.
        XCTAssertFalse(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: false, isLocal: true, loadedMatchesTarget: false,
            loadedLocalRevision: nil, currentLocalRevision: 1, hasError: false
        ))
        XCTAssertTrue(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: true, loadedMatchesTarget: false,
            loadedLocalRevision: nil, currentLocalRevision: 1, hasError: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: true, loadedMatchesTarget: true,
            loadedLocalRevision: 3, currentLocalRevision: 3, hasError: false
        ))
        // Cancelled local indexing leaves loadedLocalRevision behind/nil so revisiting Doc resumes indexing.
        XCTAssertTrue(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: true, loadedMatchesTarget: true,
            loadedLocalRevision: nil, currentLocalRevision: 3, hasError: false
        ))
        XCTAssertTrue(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: true, loadedMatchesTarget: true,
            loadedLocalRevision: 2, currentLocalRevision: 3, hasError: false
        ))
        // Remote listing skips reload on tab return when already loaded cleanly, retries on prior error.
        XCTAssertFalse(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: false, loadedMatchesTarget: true,
            loadedLocalRevision: nil, currentLocalRevision: 0, hasError: false
        ))
        XCTAssertTrue(LAABrainPhoneLifecycle.needsAutomaticLoad(
            canLoad: true, isLocal: false, loadedMatchesTarget: true,
            loadedLocalRevision: nil, currentLocalRevision: 0, hasError: true
        ))

        // Sub-tab edge swipe is allowed only on active iPhone Doc filter views with no covering modal/card.
        XCTAssertTrue(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            localSelected: true, pathEmpty: true, localMode: 2, modalOpen: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: false, desktop: false, behindSettingsCard: false,
            localSelected: true, pathEmpty: true, localMode: 2, modalOpen: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: true, behindSettingsCard: false,
            localSelected: true, pathEmpty: true, localMode: 2, modalOpen: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: true,
            localSelected: true, pathEmpty: true, localMode: 2, modalOpen: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            localSelected: true, pathEmpty: true, localMode: 2, modalOpen: true
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            localSelected: true, pathEmpty: true, localMode: 1, modalOpen: false
        ))
        XCTAssertFalse(LAABrainPhoneLifecycle.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            localSelected: true, pathEmpty: false, localMode: 2, modalOpen: false
        ))

        // Header action buttons hide behind the expanded Settings card on iPhone.
        XCTAssertTrue(LAABrainPhoneLifecycle.showsHeaderActions(behindSettingsCard: false))
        XCTAssertFalse(LAABrainPhoneLifecycle.showsHeaderActions(behindSettingsCard: true))
    }
}
#endif
