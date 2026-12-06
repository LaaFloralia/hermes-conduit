#if LAA_BUILD
import CoreGraphics
import XCTest
@testable import Conduit

@MainActor
final class LAAStaffMascotLoadingTests: XCTestCase {
    func testFirstDragLoadsContainerOutsideMainThread() async {
        let loaded = expectation(description: "container read on decoder queue")
        let turner = StaffMascotTurner(loadSource: { _ in
            XCTAssertFalse(Thread.isMainThread)
            loaded.fulfill()
            return nil
        })
        turner.drag(by: 20, url: URL(fileURLWithPath: "/synthetic/mascot.heic"))
        XCTAssertTrue(turner.turning)
        await fulfillment(of: [loaded], timeout: 2)
        turner.stop()
    }

    func testTurnCompensationAlignsUndersizedFrameZeroToStillAndSkipsMatchedFrames() throws {
        let still = LAAStaffArtBox(height: 0.75, centerX: 0.50, bottom: 0.885)

        let undersized = try makeSolidAlphaImage(size: 100, rect: CGRect(x: 20, y: 17, width: 60, height: 69))
        let comp = StaffMascotTurner.turnCompensation(frame0: undersized, matching: still)
        XCTAssertEqual(comp.scale, 0.75 / 0.69, accuracy: 0.005)
        let compensatedBottom = 0.5 + (0.86 - 0.5) * comp.scale + comp.offsetY
        XCTAssertEqual(compensatedBottom, still.bottom, accuracy: 0.005)

        let matched = try makeSolidAlphaImage(size: 100, rect: CGRect(x: 20, y: 14, width: 60, height: 75))
        let identity = StaffMascotTurner.turnCompensation(frame0: matched, matching: still)
        XCTAssertEqual(identity, .identity)
    }

    private func makeSolidAlphaImage(size: Int, rect: CGRect) throws -> CGImage {
        var buf = [UInt8](repeating: 0, count: size * size * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &buf,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // CoreGraphics origin is bottom-left; flip to top-left matching measured coords.
        let flippedY = CGFloat(size) - rect.maxY
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: rect.minX, y: flippedY, width: rect.width, height: rect.height))
        return try XCTUnwrap(ctx.makeImage())
    }
}
#endif
