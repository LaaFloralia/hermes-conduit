#if LAA_BUILD
import LAAKit
import XCTest
@testable import Conduit

final class LAADriveFolderTaxonomyTests: XCTestCase {
    private func makeEntry(id: String, name: String, isFolder: Bool = true) -> LAADriveListingItem {
        let json = """
        {
          "id": "\(id)",
          "name": "\(name)",
          "mimeType": "\(isFolder ? "application/vnd.google-apps.folder" : "image/png")",
          "kind": "\(isFolder ? "folder" : "image")",
          "size": 1024,
          "modifiedAt": "2026-12-05T00:00:00Z"
        }
        """
        return try! JSONDecoder().decode(LAADriveListingItem.self, from: Data(json.utf8))
    }

    func testIsolatesSystemAndMechanicalFoldersByDefault() {
        let items = [
            makeEntry(id: "1", name: "LAA｜会社・正式資料"),
            makeEntry(id: "2", name: "Studio"),
            makeEntry(id: "3", name: ".trash"),
            makeEntry(id: "4", name: "DerivedData"),
            makeEntry(id: "5", name: "weights"),
            makeEntry(id: "6", name: "render-cache-v2"),
        ]

        let filtered = LAADriveFolderTaxonomy.filter(items, bucket: .all, includeSystem: false, atRoot: true)
        XCTAssertEqual(filtered.visible.map(\.id), ["1", "2"])
        XCTAssertEqual(filtered.hiddenSystemCount, 4)

        let revealed = LAADriveFolderTaxonomy.filter(items, bucket: .all, includeSystem: true, atRoot: true)
        XCTAssertEqual(revealed.visible.count, 6)
        XCTAssertEqual(revealed.hiddenSystemCount, 0)
    }

    func testClassifiesRootEntriesIntoProjectsReferencesAndOfficial() {
        let official = makeEntry(id: "o1", name: "LAA｜会社・正式資料")
        let manual = makeEntry(id: "o2", name: "アプリ説明書")
        let ref = makeEntry(id: "r1", name: "審美眼・インスピレーション")
        let refEn = makeEntry(id: "r2", name: "UI References")
        let proj = makeEntry(id: "p1", name: "映像｜PR動画 2026-12")
        let studio = makeEntry(id: "p2", name: "Studio")

        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: official.item), .official)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: manual.item), .official)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: ref.item), .references)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: refEn.item), .references)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: proj.item), .projects)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: studio.item), .projects)

        let all = [official, manual, ref, refEn, proj, studio]
        XCTAssertEqual(LAADriveFolderTaxonomy.filter(all, bucket: .official, includeSystem: false, atRoot: true).visible.map(\.id), ["o1", "o2"])
        XCTAssertEqual(LAADriveFolderTaxonomy.filter(all, bucket: .references, includeSystem: false, atRoot: true).visible.map(\.id), ["r1", "r2"])
        XCTAssertEqual(LAADriveFolderTaxonomy.filter(all, bucket: .projects, includeSystem: false, atRoot: true).visible.map(\.id), ["p1", "p2"])

        // Inside subfolders, bucket filtering does not hide child files.
        XCTAssertEqual(LAADriveFolderTaxonomy.filter(all, bucket: .official, includeSystem: false, atRoot: false).visible.count, 6)
    }

    func testDepthGuidanceAndStorageRoleHints() {
        XCTAssertNil(LAADriveFolderTaxonomy.depthGuidance(trailCount: 0))
        XCTAssertNil(LAADriveFolderTaxonomy.depthGuidance(trailCount: 1))
        XCTAssertNil(LAADriveFolderTaxonomy.depthGuidance(trailCount: 2))
        XCTAssertEqual(LAADriveFolderTaxonomy.depthGuidance(trailCount: 3), "現在 3 階層目（2階層までの整理を推奨）")
        XCTAssertFalse(LAADriveFolderTaxonomy.storageRoleHint(for: .workspace).isEmpty)
        XCTAssertFalse(LAADriveFolderTaxonomy.storageRoleHint(for: .ultra).isEmpty)
    }

    func testAstrantiaSectionShellIsConsolidatedToThreeTabs() {
        XCTAssertEqual(LAAStudioHomeView.Section.allCases, [.atelier, .works, .drive])
    }

    func testPrioritizesFinalAndLatestFoldersAndHidesRulesAndBackups() {
        let items = [
            makeEntry(id: "ai", name: "AI社員"),
            makeEntry(id: "rules", name: "Drive運用ルール", isFolder: false),
            makeEntry(id: "ultraRules", name: "Ultra運用ルール.md", isFolder: false),
            makeEntry(id: "backup", name: "LAA｜バックアップ"),
            makeEntry(id: "ultraSys", name: "LAA-Ultra"),
            makeEntry(id: "latest", name: "最新版"),
            makeEntry(id: "final", name: "確定版"),
            makeEntry(id: "studio", name: "Studio"),
        ]

        let filtered = LAADriveFolderTaxonomy.filter(items, bucket: .all, includeSystem: false, atRoot: true)
        XCTAssertEqual(filtered.visible.map(\.id), ["final", "latest", "ai", "studio"])
        XCTAssertEqual(filtered.hiddenSystemCount, 4)

        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: items[6].item), .official)
        XCTAssertEqual(LAADriveFolderTaxonomy.bucket(for: items[5].item), .projects)
    }

    func testDynamicDriveAccountOptionsScaleWithAddedAndRemovedAccounts() {
        let ultraRemoved = [
            LAADriveAccountSummary(id: "workspace", name: "Workspace", role: "company", configured: true, status: "connected", reason: nil),
            LAADriveAccountSummary(id: "ultra", name: "Ultra", role: "personal", configured: false, status: "not_configured", reason: "drive_not_configured"),
        ]
        let single = LAADriveFolderTaxonomy.accountOptions(from: ultraRemoved, selected: .workspace)
        XCTAssertEqual(single.map(\.account.rawValue), ["workspace"])

        let expanded = [
            LAADriveAccountSummary(id: "workspace", name: "Workspace", role: "company", configured: true, status: "connected", reason: nil),
            LAADriveAccountSummary(id: "ultra", name: "Ultra", role: "personal", configured: true, status: "connected", reason: nil),
            LAADriveAccountSummary(id: "ultra2", name: "Ultra 2", role: "personal", configured: true, status: "connected", reason: nil),
        ]
        let multi = LAADriveFolderTaxonomy.accountOptions(from: expanded, selected: .workspace)
        XCTAssertEqual(multi.map(\.account.rawValue), ["workspace", "ultra", "ultra2"])
        XCTAssertEqual(multi.last?.displayName, "Ultra 2")
        XCTAssertEqual(LAADriveAccountID(rawValue: "ultra2")?.rawValue, "ultra2")
        XCTAssertNil(LAADriveAccountID(rawValue: "../bad"))
    }

    func testDriveSearchFocusPreservesGlassTabBarVisibility() {
        XCTAssertTrue(LAAGlassTabBarLayout.isBarHidden(
            isHidden: false, keyboardVisible: true, keepsVisibleDuringKeyboard: false
        ))
        XCTAssertFalse(LAAGlassTabBarLayout.isBarHidden(
            isHidden: false, keyboardVisible: true, keepsVisibleDuringKeyboard: true
        ))
        XCTAssertTrue(LAAGlassTabBarLayout.reservesClearance(
            visible: true, keyboardVisible: true, keepsVisibleDuringKeyboard: true
        ))
    }

    func testDesktopDriveSelectionMatchesOnlyActiveAccountAndScopedIDs() {
        // LAAAssetsView passes plain entry.id only when accounts match.
        XCTAssertEqual(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .workspace, selectedEntryID: "file-1", currentAccount: .workspace),
            "file-1"
        )
        XCTAssertEqual(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .ultra, selectedEntryID: "file-1", currentAccount: .ultra),
            "file-1"
        )
        XCTAssertNil(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .workspace, selectedEntryID: "file-1", currentAccount: .ultra)
        )
        XCTAssertNil(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .ultra, selectedEntryID: "file-1", currentAccount: .workspace)
        )
        XCTAssertNil(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: nil, selectedEntryID: "file-1", currentAccount: .workspace)
        )
        XCTAssertNil(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .workspace, selectedEntryID: nil, currentAccount: .workspace)
        )
        XCTAssertNil(
            LAAAssetsView.selectedBrowserItemID(selectedAccount: .workspace, selectedEntryID: "", currentAccount: .workspace)
        )

        // LAADriveBrowserView accepts both plain entry.id and account:entry.id, rejecting other accounts.
        XCTAssertTrue(LAADriveBrowserView.isSelected(selectedID: "file-1", entryID: "file-1", account: .workspace))
        XCTAssertTrue(LAADriveBrowserView.isSelected(selectedID: "workspace:file-1", entryID: "file-1", account: .workspace))
        XCTAssertTrue(LAADriveBrowserView.isSelected(selectedID: "ultra:file-1", entryID: "file-1", account: .ultra))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: "workspace:file-1", entryID: "file-1", account: .ultra))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: "ultra:file-1", entryID: "file-1", account: .workspace))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: "file-2", entryID: "file-1", account: .workspace))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: nil, entryID: "file-1", account: .workspace))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: "", entryID: "file-1", account: .workspace))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: "workspace:", entryID: "", account: .workspace))

        // End-to-end wiring from LAAAssetsView to LAADriveBrowserView.
        let workspaceSelected = LAAAssetsView.selectedBrowserItemID(
            selectedAccount: .workspace, selectedEntryID: "doc-42", currentAccount: .workspace
        )
        XCTAssertTrue(LAADriveBrowserView.isSelected(selectedID: workspaceSelected, entryID: "doc-42", account: .workspace))
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: workspaceSelected, entryID: "doc-99", account: .workspace))

        let crossAccountSelected = LAAAssetsView.selectedBrowserItemID(
            selectedAccount: .workspace, selectedEntryID: "doc-42", currentAccount: .ultra
        )
        XCTAssertFalse(LAADriveBrowserView.isSelected(selectedID: crossAccountSelected, entryID: "doc-42", account: .ultra))
    }

    @MainActor
    func testDriveBrowserDateParsingSupportsFractionalAndBasicISO8601AndReusesFormatters() throws {
        let fractionalBefore = ObjectIdentifier(LAADriveBrowserView.fractionalISO8601Formatter)
        let basicBefore = ObjectIdentifier(LAADriveBrowserView.basicISO8601Formatter)

        let withFraction = try XCTUnwrap(LAADriveBrowserView.date("2026-12-14T04:27:04.500Z"))
        let withoutFraction = try XCTUnwrap(LAADriveBrowserView.date("2026-12-14T04:27:04Z"))
        let withOffset = try XCTUnwrap(LAADriveBrowserView.date("2026-12-14T13:27:04+09:00"))
        let withOffsetFraction = try XCTUnwrap(LAADriveBrowserView.date("2026-12-14T13:27:04.250+09:00"))

        XCTAssertEqual(withFraction.timeIntervalSince(withoutFraction), 0.5, accuracy: 0.001)
        XCTAssertEqual(withOffset.timeIntervalSince1970, withoutFraction.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(withOffsetFraction.timeIntervalSince(withoutFraction), 0.25, accuracy: 0.001)
        XCTAssertNil(LAADriveBrowserView.date(""))
        XCTAssertNil(LAADriveBrowserView.date("not-a-date"))

        XCTAssertEqual(ObjectIdentifier(LAADriveBrowserView.fractionalISO8601Formatter), fractionalBefore)
        XCTAssertEqual(ObjectIdentifier(LAADriveBrowserView.basicISO8601Formatter), basicBefore)
    }
}
#endif
