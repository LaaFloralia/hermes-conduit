#if LAA_BUILD
import XCTest
@testable import Conduit

/// Offline error-path coverage for the decision Drive preview sheet
/// (403/404, Drive access codes, folder links, Bridge offline, generic errors).
/// Every fetch is a local closure: nothing reaches a Bridge.
@MainActor
final class LAADecisionDrivePreviewLoaderTests: XCTestCase {
    private typealias Loader = LAADecisionDrivePreviewLoader
    private let fileID = "abcde12345"
    private let folderID = "folder12345"

    private func http(_ status: Int, _ code: String?) -> LAABridgeHTTPError {
        LAABridgeHTTPError(status: status, code: code, message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
    }

    private func link(_ value: String) throws -> LAADriveDeepLink {
        try XCTUnwrap(LAADriveDeepLink(url: try XCTUnwrap(URL(string: value))))
    }

    private func driveItem(_ id: String, name: String, kind: String) throws -> LAADriveListingItem {
        let mime = kind == "folder" ? "application/vnd.google-apps.folder" : "video/mp4"
        let json = """
        {"id":"\(id)","name":"\(name)","mimeType":"\(mime)","kind":"\(kind)","parents":[]}
        """
        return try JSONDecoder().decode(LAADriveListingItem.self, from: Data(json.utf8))
    }

    private func load(_ link: LAADriveDeepLink, bridgeAvailable: Bool = true,
                      metadata: @escaping (String, LAADriveAccountID) throws -> LAADriveListingItem) async -> LAADecisionDrivePreviewPhase? {
        await Loader.phase(for: link, bridgeAvailable: bridgeAvailable,
                           fetchMetadata: { id, account in try metadata(id, account) },
                           fetchListing: { _ in throw LAABridgeError.invalidResponse })
    }

    func testForbiddenAndNotFoundStatusesAreAccessOrMissing() {
        for status in [403, 404] {
            XCTAssertEqual(Loader.classifyError(http(status, nil)), .accessOrMissing(Loader.Copy.accessErrorDetail), "\(status)")
            XCTAssertEqual(Loader.classifyError(http(status, "anything")), .accessOrMissing(Loader.Copy.accessErrorDetail), "\(status)")
        }
    }

    func testDriveAccessCodesAreAccessOrMissingWhateverTheStatus() {
        for code in ["drive_not_found", "drive_access_denied", "drive_account_mismatch", "insufficient_scope", "not_found", "forbidden"] {
            XCTAssertEqual(Loader.classifyError(http(400, code)), .accessOrMissing(Loader.Copy.accessErrorDetail), code)
            XCTAssertEqual(Loader.classifyError(http(502, code)), .accessOrMissing(Loader.Copy.accessErrorDetail), code)
        }
    }

    func testOtherHTTPAndTransportErrorsAreNetworkOrOtherWithDriveMessage() {
        let errors: [Error] = [
            http(500, "drive_auth_required"),
            http(503, nil),
            http(409, "drive_conflict"),
            LAABridgeError.networkUnreachable,
            LAABridgeError.timeout,
            URLError(.notConnectedToInternet),
        ]
        for error in errors {
            let failure = Loader.classifyError(error)
            XCTAssertEqual(failure, .networkOrOther(LAADrivePresentation.message(error)), "\(error)")
            XCTAssertFalse(failure.detail.isEmpty, "\(error)")
            XCTAssertEqual(failure.heading, Loader.Copy.networkErrorHeading)
            XCTAssertEqual(failure.icon, .critical)
        }
    }

    func testFailureHeadingsAndIcons() {
        let access = LAADecisionDrivePreviewFailure.accessOrMissing("x")
        XCTAssertEqual(access.heading, Loader.Copy.accessErrorHeading)
        XCTAssertEqual(access.icon, .caution)
        XCTAssertEqual(access.detail, "x")
        let other = LAADecisionDrivePreviewFailure.networkOrOther("y")
        XCTAssertEqual(other.heading, Loader.Copy.networkErrorHeading)
        XCTAssertEqual(other.icon, .critical)
        XCTAssertEqual(other.detail, "y")
    }

    func testBridgeOfflineFailsWithoutFetching() async throws {
        var fetched = false
        let phase = await load(try link("hortensia://drive?account=workspace&id=\(fileID)&kind=file"), bridgeAvailable: false) { _, _ in
            fetched = true
            throw LAABridgeError.invalidResponse
        }
        XCTAssertEqual(phase, .failed(.networkOrOther(Loader.Copy.bridgeOfflineDetail)))
        XCTAssertFalse(fetched)
    }

    func testMetadataForbiddenAndDriveNotFoundMapToAccessFailure() async throws {
        let target = try link("hortensia://drive?account=workspace&id=\(fileID)&kind=file")
        let forbidden = await load(target) { _, _ in throw self.http(403, "drive_access_denied") }
        XCTAssertEqual(forbidden, .failed(.accessOrMissing(Loader.Copy.accessErrorDetail)))
        let missing = await load(target) { _, _ in throw self.http(404, "drive_not_found") }
        XCTAssertEqual(missing, .failed(.accessOrMissing(Loader.Copy.accessErrorDetail)))
    }

    func testFolderAndRootLinksFailWithFolderGuidance() async throws {
        let folder = try driveItem(folderID, name: "納品", kind: "folder")
        let phase = await load(try link("hortensia://drive/folders/\(folderID)?account=workspace")) { _, _ in folder }
        XCTAssertEqual(phase, .failed(.accessOrMissing(Loader.Copy.folderErrorDetail)))
        XCTAssertEqual(Loader.phase(for: .root(account: .workspace)), .failed(.accessOrMissing(Loader.Copy.folderErrorDetail)))
        XCTAssertEqual(Loader.phase(for: .folder(account: .ultra, trail: [folder])), .failed(.accessOrMissing(Loader.Copy.folderErrorDetail)))
    }

    func testGenericTransportFailureIsNetworkOrOther() async throws {
        let phase = await load(try link("hortensia://drive?account=workspace&id=\(fileID)&kind=file")) { _, _ in
            throw LAABridgeError.networkUnreachable
        }
        XCTAssertEqual(phase, .failed(.networkOrOther(LAADrivePresentation.message(LAABridgeError.networkUnreachable))))
    }

    func testPlayableFileAndCancellation() async throws {
        let file = try driveItem(fileID, name: "PR.mp4", kind: "file")
        let target = try link("hortensia://drive?account=ultra&id=\(fileID)&kind=file")
        let phase = await load(target) { _, _ in file }
        XCTAssertEqual(phase, .playable(account: .ultra, item: file))
        let cancelled = await load(target) { _, _ in throw CancellationError() }
        XCTAssertNil(cancelled, "A cancelled load keeps the sheet's current phase")
    }
}
#endif
