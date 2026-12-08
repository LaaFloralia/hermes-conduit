#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAADriveDeepLinkTests: XCTestCase {
    private let fileID = "abcde12345"
    private let folderID = "folder12345"

    func testCustomAndWebURLShapes() throws {
        let query = try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive?account=ultra&id=\(fileID)&path=A%2FB%2BC&kind=file")!))
        XCTAssertEqual(query.account, .ultra)
        XCTAssertEqual(query.itemID, fileID)
        XCTAssertEqual(query.path, "A/B+C")
        XCTAssertEqual(query.kind, .file)

        let folderPath = try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive/folders/\(folderID)?account=workspace")!))
        XCTAssertEqual(folderPath.kind, .folder)
        XCTAssertEqual(folderPath.itemID, folderID)
        XCTAssertEqual(folderPath.account, .workspace)

        let filePath = try XCTUnwrap(LAADriveDeepLink(url: URL(string: "laa://drive/files/\(fileID)")!))
        XCTAssertEqual(filePath.kind, .file)
        let assets = try XCTUnwrap(LAADriveDeepLink(url: URL(string: "laa://assets")!))
        XCTAssertNil(assets.itemID)
        XCTAssertEqual(assets.kind, .auto)

        let web: [(String, String, LAADriveDeepLink.TargetKind)] = [
            ("https://drive.google.com/drive/folders/\(folderID)", folderID, .folder),
            ("https://drive.google.com/drive/u/2/folders/\(folderID)", folderID, .folder),
            ("https://drive.google.com/drive/mobile/folders/\(folderID)", folderID, .folder),
            ("https://drive.google.com/file/d/\(fileID)/view?usp=sharing", fileID, .file),
            ("https://drive.google.com/file/u/1/d/\(fileID)/view", fileID, .file),
            ("https://drive.google.com/open?id=\(fileID)", fileID, .auto),
            ("https://docs.google.com/document/d/\(fileID)/edit", fileID, .file),
            ("https://docs.google.com/spreadsheets/d/\(fileID)/edit", fileID, .file),
            ("https://docs.google.com/presentation/d/\(fileID)/edit", fileID, .file),
        ]
        for (value, id, kind) in web {
            let link = try XCTUnwrap(LAADriveDeepLink(url: URL(string: value)!), value)
            XCTAssertEqual(link.itemID, id, value)
            XCTAssertEqual(link.kind, kind, value)
            XCTAssertEqual(link.externalURL?.scheme, "https", value)
        }
    }

    func testInvalidIDsAndPathsAreRejected() {
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "hortensia://drive?id=abc")!))
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "hortensia://drive?id=abcde%2F")!))
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "hortensia://drive?path=../secret")!))
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "hortensia://drive?path=a/../../b")!))
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "hortensia://drive?path=a%0Ab")!))
        XCTAssertNil(LAADriveDeepLink(url: URL(string: "https://evil.example/file/d/abcde12345/view")!))
    }

    func testHortensiaURLRoundTripPreservesSlashAndPlus() throws {
        let url = try XCTUnwrap(LAADriveDeepLink.hortensiaURL(account: .workspace, id: fileID, kind: .file, path: "A/B+C"))
        XCTAssertTrue(url.absoluteString.contains("path=A%2FB%2BC"), url.absoluteString)
        let parsed = try XCTUnwrap(LAADriveDeepLink(url: url))
        XCTAssertEqual(parsed.account, .workspace)
        XCTAssertEqual(parsed.itemID, fileID)
        XCTAssertEqual(parsed.kind, .file)
        XCTAssertEqual(parsed.path, "A/B+C")
    }

    func testWorkLinkRequestAcceptsDriveLinks() throws {
        let route = LAAWorkLinkRequest()
        let web = try XCTUnwrap(URL(string: "https://drive.google.com/drive/folders/\(folderID)"))
        XCTAssertTrue(route.open(web))
        XCTAssertEqual(route.driveLink?.itemID, folderID)
        let fileGeneration = route.generation
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://drive"))))
        XCTAssertEqual(route.url?.absoluteString, "laa://assets")
        XCTAssertNotEqual(route.generation, fileGeneration, "A root alias invalidates the in-flight lookup generation")
        XCTAssertNil(route.driveLink?.itemID)
        XCTAssertEqual(route.claim("assets.drive")?.absoluteString, "laa://assets")
        XCTAssertNil(route.claim("assets.drive"))
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://assets"))))
        XCTAssertEqual(route.claim("assets.drive")?.absoluteString, "laa://assets")
        XCTAssertFalse(route.open(try XCTUnwrap(URL(string: "https://example.com/drive/folders/\(folderID)"))))
    }

    func testResolverFallsBackFromWorkspaceToUltraOnNotFound() async throws {
        let item = try driveItem(fileID, name: "File", kind: "file")
        var accounts: [LAADriveAccountID] = []
        let resolution = try await LAADriveDeepLinkResolver.resolve(
            try XCTUnwrap(LAADriveDeepLink(url: URL(string: "https://drive.google.com/file/d/\(fileID)/view")!)),
            fetchMetadata: { id, account in
                accounts.append(account)
                if account == .workspace {
                    throw LAABridgeHTTPError(status: 404, code: "not_found", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
                }
                return item
            }, fetchListing: { _ in throw LAABridgeError.invalidResponse })
        XCTAssertEqual(accounts, [.workspace, .ultra])
        guard case .file(let account, let trail, let resolved) = resolution else { return XCTFail("expected file") }
        XCTAssertEqual(account, .ultra)
        XCTAssertTrue(trail.isEmpty)
        XCTAssertEqual(resolved.id, fileID)
    }

    func testResolverBuildsAncestorTrailAndCapsDepth() async throws {
        var items: [String: LAADriveListingItem] = [:]
        var parent = ""
        for index in 0..<10 {
            let id = "folder\(index)xyz"
            items[id] = try driveItem(id, name: "Folder \(index)", kind: "folder", parents: parent.isEmpty ? [] : [parent])
            parent = id
        }
        let file = try driveItem(fileID, name: "File", kind: "file", parents: [parent])
        items[fileID] = file
        let resolution = try await LAADriveDeepLinkResolver.resolve(
            try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive/files/\(fileID)?account=workspace")!)),
            fetchMetadata: { id, _ in try XCTUnwrap(items[id]) },
            fetchListing: { _ in throw LAABridgeError.invalidResponse })
        guard case .file(_, let trail, _) = resolution else { return XCTFail("expected file") }
        XCTAssertEqual(trail.count, 8)
        XCTAssertEqual(trail.map(\.id).first, "folder2xyz")
        XCTAssertEqual(trail.map(\.id).last, "folder9xyz")
    }

    func testResolverImmediateFileSkipsSerialAncestorsAndFolderCacheAvoidsRepeatFetches() async throws {
        let root = try driveItem("folderRoot1", name: "Studio", kind: "folder")
        let leaf = try driveItem("folderLeaf1", name: "納品", kind: "folder", parents: [root.id])
        let file = try driveItem(fileID, name: "PR.mp4", kind: "file", parents: [leaf.id])
        let items = [root.id: root, leaf.id: leaf, file.id: file]

        var fetchedIDs: [String] = []
        let resolution = try await LAADriveDeepLinkResolver.resolve(
            try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive?account=workspace&id=\(fileID)&kind=file")!)),
            includeFileAncestors: false,
            fetchMetadata: { id, _ in
                fetchedIDs.append(id)
                return try XCTUnwrap(items[id])
            },
            fetchListing: { _ in throw LAABridgeError.invalidResponse }
        )
        guard case .file(let account, let immediateTrail, let resolved) = resolution else { return XCTFail("expected file") }
        XCTAssertEqual(account, .workspace)
        XCTAssertTrue(immediateTrail.isEmpty, "Immediate file resolution must not block on parent folder GETs")
        XCTAssertEqual(resolved.id, fileID)
        XCTAssertEqual(fetchedIDs, [fileID])

        // Background ancestor resolution warms the folder cache; a second walk needs zero network calls.
        let cache = LAADriveFolderMetadataCache(capacity: 8, ttl: 60)
        cache.store(file, revision: 1, account: .workspace)
        XCTAssertNil(cache.folder(for: .init(revision: 1, account: .workspace, id: file.id)), "Files must never be cached")

        var networkCalls = 0
        let cachedFetch: (String, LAADriveAccountID) async throws -> LAADriveListingItem = { id, acct in
            if let hit = cache.folder(for: .init(revision: 1, account: acct, id: id)) { return hit }
            networkCalls += 1
            let fetched = try XCTUnwrap(items[id])
            cache.store(fetched, revision: 1, account: acct)
            return fetched
        }
        let firstTrail = try await LAADriveDeepLinkResolver.ancestorTrail(of: resolved, account: .workspace, fetchMetadata: cachedFetch)
        XCTAssertEqual(firstTrail.map(\.id), [root.id, leaf.id])
        XCTAssertEqual(networkCalls, 2)

        let secondTrail = try await LAADriveDeepLinkResolver.ancestorTrail(of: resolved, account: .workspace, fetchMetadata: cachedFetch)
        XCTAssertEqual(secondTrail.map(\.id), [root.id, leaf.id])
        XCTAssertEqual(networkCalls, 2, "Cached folder ancestors must resolve with zero network fetches")
        XCTAssertNil(cache.folder(for: .init(revision: 2, account: .workspace, id: root.id)), "Bridge revision change isolates cache")
    }

    func testResolverFolderIncludesTargetAndStopsParentCycle() async throws {
        let a = try driveItem("folderA123", name: "A", kind: "folder", parents: ["folderB123"])
        let b = try driveItem("folderB123", name: "B", kind: "folder", parents: ["folderA123"])
        let items = [a.id: a, b.id: b]
        let resolution = try await LAADriveDeepLinkResolver.resolve(
            try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive/folders/\(a.id)?account=workspace")!)),
            fetchMetadata: { id, _ in try XCTUnwrap(items[id]) },
            fetchListing: { _ in throw LAABridgeError.invalidResponse })
        guard case .folder(_, let trail) = resolution else { return XCTFail("expected folder") }
        XCTAssertEqual(trail.last?.id, a.id)
        XCTAssertEqual(Set(trail.map(\.id)).count, trail.count)
    }

    func testResolverPathExactThenCaseInsensitive() async throws {
        let folder = try driveItem(folderID, name: "Projects", kind: "folder")
        let file = try driveItem(fileID, name: "Plan.pdf", kind: "file")
        let resolution = try await LAADriveDeepLinkResolver.resolve(
            try XCTUnwrap(LAADriveDeepLink(url: URL(string: "hortensia://drive?account=ultra&path=projects%2Fplan.pdf")!)),
            fetchMetadata: { _, _ in throw LAABridgeError.invalidResponse },
            fetchListing: { query in
                XCTAssertEqual(query.account, .ultra)
                let items = query.folderID == nil ? [folder] : [file]
                return LAADriveListingPage(items: items, nextCursor: nil, incompleteSearch: false)
            })
        guard case .file(let account, let trail, let item) = resolution else { return XCTFail("expected file") }
        XCTAssertEqual(account, .ultra)
        XCTAssertEqual(trail.map(\.id), [folderID])
        XCTAssertEqual(item.id, fileID)
    }

    func testDecisionAndFileLinksInterceptAndPreserveFolders() throws {
        let text = "open hortensia://drive/folders/\(folderID)?account=ultra and https://drive.google.com/drive/folders/\(folderID)"
        let urls = LAADecisionLinks.urls(in: text)
        XCTAssertTrue(urls.contains(URL(string: "hortensia://drive/folders/\(folderID)?account=ultra")!))
        XCTAssertTrue(urls.contains(URL(string: "https://drive.google.com/drive/folders/\(folderID)")!))

        let match = try XCTUnwrap(LAAFileLinks.matches(in: "https://drive.google.com/drive/u/2/folders/\(folderID)").first)
        let preserved = try XCTUnwrap(LAAFileLinks.url(for: match.reference))
        XCTAssertTrue(preserved.absoluteString.contains("/drive/folders/\(folderID)"), preserved.absoluteString)
        XCTAssertFalse(preserved.absoluteString.contains("/file/d/"), preserved.absoluteString)
        let folderURL = try XCTUnwrap(URL(string: "https://drive.google.com/drive/folders/\(folderID)"))
        XCTAssertEqual(LAAFileLinks.driveID(folderURL), folderID)
        let custom = "hortensia://drive/files/\(fileID)?account=ultra"
        let customMatch = try XCTUnwrap(LAAFileLinks.matches(in: custom).first)
        XCTAssertEqual(customMatch.reference.location, .drive(fileID))
        XCTAssertTrue(LAAFileLinks.linkified(custom, resolve: { LAAFileLinks.url(for: $0) }).contains("](https://drive.google.com/file/d/\(fileID)/view)"))

        // Scheme-locked direct preview validator rejects external https://, missing account, and folder links,
        // while accepting explicit hortensia://drive and laa://drive file links.
        let validQuery = try XCTUnwrap(URL(string: "hortensia://drive?account=workspace&id=\(fileID)&kind=file"))
        let validPath = try XCTUnwrap(URL(string: "laa://drive/files/\(fileID)?account=ultra"))
        let missingAccount = try XCTUnwrap(URL(string: "hortensia://drive?id=\(fileID)&kind=file"))
        let folderLink = try XCTUnwrap(URL(string: "hortensia://drive?account=workspace&id=\(folderID)&kind=folder"))
        let externalFile = try XCTUnwrap(URL(string: "https://drive.google.com/file/d/\(fileID)/view"))
        XCTAssertEqual(LAADecisionLinks.validatedDirectDriveFileLink(validQuery)?.itemID, fileID)
        XCTAssertEqual(LAADecisionLinks.validatedDirectDriveFileLink(validPath)?.account, .ultra)
        XCTAssertNil(LAADecisionLinks.validatedDirectDriveFileLink(missingAccount))
        XCTAssertNil(LAADecisionLinks.validatedDirectDriveFileLink(folderLink))
        XCTAssertNil(LAADecisionLinks.validatedDirectDriveFileLink(externalFile))
    }

    private func driveItem(_ id: String, name: String, kind: String, parents: [String] = []) throws -> LAADriveListingItem {
        let mime = kind == "folder" ? "application/vnd.google-apps.folder" : "application/pdf"
        let parentJSON = try JSONSerialization.data(withJSONObject: parents)
        let parentText = String(data: parentJSON, encoding: .utf8) ?? "[]"
        let json = """
        {"id":"\(id)","name":"\(name)","mimeType":"\(mime)","kind":"\(kind)","parents":\(parentText)}
        """
        return try JSONDecoder().decode(LAADriveListingItem.self, from: Data(json.utf8))
    }
}
#endif
