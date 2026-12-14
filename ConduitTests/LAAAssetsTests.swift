#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

final class LAAAssetsTests: XCTestCase {
    private func item(_ name: String, mime: String, kind: String) throws -> LAADriveItem {
        let data = try JSONSerialization.data(withJSONObject: ["id": name, "name": name, "mimeType": mime, "kind": kind])
        return try JSONDecoder().decode(LAADriveItem.self, from: data)
    }

    func testDriveQueryPreservesSpecialCharactersAndCursor() throws {
        let path = try XCTUnwrap(LAADriveData.path(query: "色 & C++", folderID: "folder-1", cursor: "a+b/c"))
        let values = try XCTUnwrap(URLComponents(string: path)?.queryItems)
        XCTAssertEqual(values.first(where: { $0.name == "query" })?.value, "色 & C++")
        XCTAssertEqual(values.first(where: { $0.name == "folderId" })?.value, "folder-1")
        XCTAssertEqual(values.first(where: { $0.name == "cursor" })?.value, "a+b/c")
        XCTAssertTrue(path.contains("%2B"))
        XCTAssertEqual(LAADriveData.path(query: "", folderID: nil, cursor: nil), "/v1/drive/files")
        XCTAssertNil(LAADriveData.path(query: String(repeating: "🪴", count: 101), folderID: nil, cursor: nil))
    }

    func testProtectedMetadataFormatKeepsFlatItemsAndShortcutTargets() throws {
        let source = #"{"items":[{"id":"shortcut01","name":"Project","mimeType":"application/vnd.google-apps.shortcut","kind":"shortcut","version":"123","shortcut":{"targetId":"folder01","targetMimeType":"application/vnd.google-apps.folder","requiresResourceKey":false},"webViewLink":"https://drive.google.com/file/d/shortcut01/view","hasThumbnail":true}],"nextCursor":"opaque+cursor","incompleteSearch":false}"#
        let page = try JSONDecoder().decode(LAADriveListingPage.self, from: Data(source.utf8))
        let stored = try JSONDecoder().decode(LAADriveListingPage.self, from: JSONEncoder().encode(page))
        XCTAssertEqual(stored.items.first?.item.id, "shortcut01")
        XCTAssertEqual(stored.items.first?.version, "123")
        XCTAssertEqual(stored.items.first?.shortcut?.targetID(visited: []), "folder01")
        XCTAssertEqual(stored.items.first?.safeWebViewURL?.host, "drive.google.com")
        XCTAssertEqual(stored.nextCursor, "opaque+cursor")
    }

    func testFileTypeAndVideoDurationSurvivePaginationAndCaching() throws {
        let query = LAADriveBrowseQuery(section: .my, folderID: "folder01", cursor: "cursor", fileType: .video, order: .recent)
        let path = try XCTUnwrap(query.path)
        XCTAssertEqual(URLComponents(string: path)?.queryItems?.first { $0.name == "type" }?.value, "video")
        XCTAssertEqual(URLComponents(string: path)?.queryItems?.first { $0.name == "order" }?.value, "recent")
        let source = #"{"items":[{"id":"video01","name":"Video","kind":"file","mimeType":"video/mp4","durationSeconds":125.5}],"incompleteSearch":false}"#
        let page = try JSONDecoder().decode(LAADriveListingPage.self, from: Data(source.utf8))
        XCTAssertEqual(page.items.first?.durationSeconds, 125.5)
        XCTAssertEqual(try JSONDecoder().decode(LAADriveListingPage.self, from: JSONEncoder().encode(page)).items.first?.durationSeconds, 125.5)
    }

    func testFiltersUseServerKindAndMimeWithoutDroppingUnknownFiles() throws {
        let folder = try item("Projects", mime: "application/vnd.google-apps.folder", kind: "folder")
        let image = try item("Portrait", mime: "image/png", kind: "file")
        let unknown = try item("Unknown", mime: "application/octet-stream", kind: "file")
        XCTAssertTrue(LAADriveFilter.folders.contains(folder))
        XCTAssertFalse(LAADriveFilter.images.contains(folder))
        XCTAssertTrue(LAADriveFilter.images.contains(image))
        XCTAssertFalse(LAADriveFilter.documents.contains(unknown))
        XCTAssertTrue([folder, image, unknown].allSatisfy(LAADriveFilter.all.contains))
    }

    func testOfficeFilesAreEligibleForNativePreview() throws {
        for mime in ["application/msword", "application/vnd.ms-excel", "application/vnd.ms-powerpoint", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"] {
            let data = try JSONSerialization.data(withJSONObject: ["id": "office01", "name": "Office", "mimeType": mime, "kind": "file", "downloadable": true])
            let value = try JSONDecoder().decode(LAADriveItem.self, from: data)
            XCTAssertTrue(value.isDocument)
            XCTAssertNil(LAADrivePresentation.reason(value))
        }
    }

    func testMetadataAndUnsupportedReasonsUseOnlyReturnedValues() throws {
        let json = """
        {"id":"document01","name":"Doc","mimeType":"application/vnd.google-apps.document", "kind":"workspace_document", "size":null, "modifiedAt":"2026-10-25T13:00:00Z", "downloadable":false, "exportFormats":["application/pdf"]}
        """
        let document = try JSONDecoder().decode(LAADriveItem.self, from: Data(json.utf8))
        XCTAssertNil(document.size)
        XCTAssertNil(document.owners)
        XCTAssertNil(document.thumbnailLink)
        XCTAssertEqual(document.exportFormats, ["application/pdf"])
        XCTAssertEqual(LAADrivePresentation.reason(document), LAACopy.Drive.notDownloadable)
        let allowed = """
        {"id":"document01","name":"Doc","mimeType":"application/vnd.google-apps.document", "kind":"workspace_document", "downloadable":true, "exportFormats":["application/pdf"]}
        """
        XCTAssertNil(LAADrivePresentation.reason(try JSONDecoder().decode(LAADriveItem.self, from: Data(allowed.utf8))))
        let unknown = try item("unknown", mime: "application/octet-stream", kind: "file")
        XCTAssertEqual(LAADrivePresentation.reason(unknown), LAACopy.Drive.downloadUnknown)
    }

    func testDriveDetailLoadKeyReloadsAcrossFileSwitchAndRejectsStaleResponses() {
        let fileA = LAADriveDetailLoadKey(revision: 3, itemID: "file-a")
        let fileB = LAADriveDetailLoadKey(revision: 3, itemID: "file-b")
        let fileANewRevision = LAADriveDetailLoadKey(revision: 4, itemID: "file-a")
        XCTAssertNotEqual(fileA, fileB)
        XCTAssertNotEqual(fileA, fileANewRevision)
        XCTAssertTrue(LAADriveDetailLoadKey.shouldAdopt(requested: fileA, current: fileA, isCancelled: false))
        XCTAssertFalse(LAADriveDetailLoadKey.shouldAdopt(requested: fileA, current: fileB, isCancelled: false))
        XCTAssertFalse(LAADriveDetailLoadKey.shouldAdopt(requested: fileA, current: fileANewRevision, isCancelled: false))
        XCTAssertFalse(LAADriveDetailLoadKey.shouldAdopt(requested: fileA, current: fileA, isCancelled: true))
    }

    func testDriveAccountsFetchGatesOnActiveTabVisibilityAndLoadedStamp() {
        let stamp0 = "1|0"
        let stamp1 = "1|1"
        let rev2 = "2|0"

        // Off-tab iPhone launch must not call /v1/drive/accounts.
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: false, tabActive: false, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: false, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: false, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        // Inactive or backgrounded iPhone must stay gated even when Studio tab is selected.
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .inactive, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .background, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        // Unavailable Drive skips fetch.
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: false,
            loadedStamp: nil, currentStamp: stamp0
        ))
        // Active foreground Studio/Drive tab fetches once, then skips duplicate re-fetches for same stamp.
        XCTAssertTrue(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: stamp0, currentStamp: stamp0
        ))
        // Explicit Drive reload or bridge revision bump re-enables fetch.
        XCTAssertTrue(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: stamp0, currentStamp: stamp1
        ))
        XCTAssertTrue(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: true, desktop: false,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: stamp0, currentStamp: rev2
        ))
        // Mac desktop keeps visible unfocused windows eligible while gating hidden/backgrounded windows.
        XCTAssertTrue(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .inactive, isOnScreen: true, desktop: true,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))
        XCTAssertFalse(LAAAssetsView.shouldFetchDriveAccounts(
            scenePhase: .active, isOnScreen: false, desktop: true,
            isActive: true, tabActive: true, driveAvailable: true,
            loadedStamp: nil, currentStamp: stamp0
        ))

        let inactiveKey = LAADriveAccountsRefreshKey(active: false, bridgeRevision: 1, driveRevision: 0, driveAvailable: true)
        let activeKey = LAADriveAccountsRefreshKey(active: true, bridgeRevision: 1, driveRevision: 0, driveAvailable: true)
        let reloadedKey = LAADriveAccountsRefreshKey(active: true, bridgeRevision: 1, driveRevision: 1, driveAvailable: true)
        XCTAssertNotEqual(inactiveKey, activeKey)
        XCTAssertNotEqual(activeKey, reloadedKey)
    }

    func testStudioSubTabEdgeSwipeGatesOnTabActiveSettingsCardAndDetailNavigation() {
        // Detail navigation helper treats root depth (<=1) with no library route as inactive,
        // and any pushed Studio/Drive stack depth (>1) or pending library route as active.
        XCTAssertFalse(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: 0))
        XCTAssertFalse(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: 1))
        XCTAssertTrue(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: 2))
        XCTAssertTrue(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: 3))
        XCTAssertTrue(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: 1, hasRequestedLibrary: true))

        // Allowed only on active iPhone Studio tab at stack root with no covering card, modal, or detail navigation.
        XCTAssertTrue(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled when shell isActive or environment laaTabActive is false.
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: false, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: false, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled on Mac Catalyst desktop.
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: true, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled while expanded Settings card covers the screen.
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: true,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled when a Drive preview/detail is selected.
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: true, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled during Studio detail screen navigation (phoneDetail, libraryPage, pushed work/request/offline screens).
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: true,
            showUpload: false, showPairing: false, confirmFolder: false
        ))
        // Disabled while Upload, Pairing, or Offline Folder confirmation dialogs are presented.
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: true, showPairing: false, confirmFolder: false
        ))
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: true, confirmFolder: false
        ))
        XCTAssertFalse(LAAAssetsView.allowsSubTabEdgeSwipe(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasDriveSelection: false, hasStudioDetailNavigation: false,
            showUpload: false, showPairing: false, confirmFolder: true
        ))
    }

    @MainActor func testNavigationStackProbeTracksStudioDetailPushAndPopDepth() {
        let root = UIViewController()
        let probe = LAAAssetsNavigationStackProbe.ProbeController()
        var reportedDepths: [Int] = []
        probe.onReportDepth = { reportedDepths.append($0) }

        root.addChild(probe)
        root.view.addSubview(probe.view)
        probe.didMove(toParent: root)

        let nav = UINavigationController(rootViewController: root)
        nav.loadViewIfNeeded()
        probe.reportNavigationDepth()
        XCTAssertEqual(reportedDepths.last, 1)
        XCTAssertFalse(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: reportedDepths.last ?? 1))

        let detail = UIViewController()
        nav.pushViewController(detail, animated: false)
        probe.viewWillDisappear(false)
        probe.viewDidDisappear(false)
        XCTAssertEqual(reportedDepths.last, 2)
        XCTAssertTrue(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: reportedDepths.last ?? 1))

        nav.popToRootViewController(animated: false)
        probe.viewWillAppear(false)
        probe.viewDidAppear(false)
        XCTAssertEqual(reportedDepths.last, 1)
        XCTAssertFalse(LAAAssetsView.isStudioDetailNavigationActive(navigationStackDepth: reportedDepths.last ?? 1))
    }
}
#endif
