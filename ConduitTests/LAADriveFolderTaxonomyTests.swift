#if LAA_BUILD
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
}
#endif
