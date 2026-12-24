import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import XCTest
@testable import Conduit

@MainActor
final class ComposerPasteTextViewTests: XCTestCase {
    func testInputSizeChangeWaitsForMarkedTextToCommit() {
        let view = ImagePasteTextView()
        var editor = ComposerPasteTextView(
            text: .constant(""), isFocused: .constant(false), measuredHeight: .constant(0),
            enabled: true, onPastedImage: { _ in }, onPastedImageError: { _ in }, editorIdentity: UUID()
        )
        editor.inputTextSize = .smallest
        editor.updateTypography(view)
        let originalFont = view.font
        view.setMarkedText("にほん", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        let originalText = view.text
        let originalSelection = view.selectedRange

        editor.inputTextSize = .largest
        editor.updateTypography(view)
        XCTAssertEqual(view.font, originalFont)
        XCTAssertEqual(view.text, originalText)
        XCTAssertEqual(view.selectedRange, originalSelection)

        view.unmarkText()
        editor.updateTypography(view)
        XCTAssertGreaterThan(view.font!.pointSize, originalFont!.pointSize)
        XCTAssertEqual(view.text, originalText)
    }

    func testComposerHeightTracksThreeThroughEightScaledLines() {
        let font = ChatTypography.inputFont(for: nil, size: .larger)
#if LAA_BUILD
        XCTAssertEqual(ComposerPasteTextView.minimumHeight(for: nil, size: .larger), max(44, ceil(font.lineHeight) + 16))
#else
        XCTAssertEqual(ComposerPasteTextView.minimumHeight(for: nil, size: .larger), ceil(font.lineHeight * 3) + 16)
#endif
        XCTAssertEqual(ComposerPasteTextView.maximumHeight(for: nil, size: .larger), ceil(font.lineHeight * 8) + 16)
#if LAA_BUILD
        XCTAssertEqual(ComposerPasteTextView.minimumHeight(for: nil, size: .smallest), 44)
        XCTAssertGreaterThanOrEqual(ComposerPasteTextView.minimumHeight(for: nil, size: .largest), 44)
        XCTAssertGreaterThan(ComposerPasteTextView.maximumHeight(for: nil, size: .largest), ComposerPasteTextView.maximumHeight(for: nil, size: .smallest))
#else
        XCTAssertGreaterThan(ComposerPasteTextView.minimumHeight(for: nil, size: .largest), ComposerPasteTextView.minimumHeight(for: nil, size: .smallest))
#endif
    }

#if LAA_BUILD
    func testOneLineSitsInTheMiddleOfTheField() {
        for size in ChatTextSize.allCases {
            let line = ChatTypography.inputFont(for: nil, size: size).lineHeight
            let inset = ComposerPasteTextView.lineInset(for: nil, size: size), field = ComposerPasteTextView.minimumHeight(for: nil, size: size)
            XCTAssertGreaterThanOrEqual(inset, 8)
            XCTAssertLessThanOrEqual(inset * 2 + line, field + 1, "one line never makes the field grow")
            XCTAssertEqual(inset + line / 2, field / 2, accuracy: 1.5, "\(size)")
        }
    }
#endif

    // Tests that mutate UIPasteboard.general wrap their body in
    // withClearedGeneralPasteboard so they start from a known-empty clipboard
    // and leave nothing behind. A suite-wide setUp()/tearDown()
    // used to round-trip UIPasteboard.general.items around every test —
    // including the purely in-memory NSItemProvider tests below — and the
    // .items getter is the dangerous half: it materializes whatever the
    // simulator clipboard holds (content this app did not write), which can
    // block indefinitely on CI simulators. XCTest logs "Test Case ... started"
    // before setUp() returns, so the stall presents as a stuck first test
    // rather than a hung pasteboard read. Writes and clears are safe, so
    // isolation here uses clears only — never an unsolicited read.

    func testAPastedImageLinkThatAnsweredWithAPageIsRefused() {
        XCTAssertNil(PastedRemoteImage.image(from: Data("<html><body>Not found</body></html>".utf8)))
    }

    func testAPastedImageLinkKeepsThePicturesOwnType() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4), format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        XCTAssertEqual(PastedRemoteImage.image(from: jpeg), PastedImage(data: jpeg, typeIdentifier: UTType.jpeg.identifier))
    }

    func testPasteboardContainsImageTrueForImagePasteboard() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            UIPasteboard.general.image = Self.fixtureImage()

            XCTAssertTrue(view.pasteboardContainsImage())
        }
    }

    func testPasteboardContainsImageFalseForTextPasteboard() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            UIPasteboard.general.string = "just text"

            XCTAssertFalse(view.pasteboardContainsImage())
        }
    }

    func testCanPerformActionOffersPasteForImagePasteboard() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            view.isEditable = true
            UIPasteboard.general.image = Self.fixtureImage()

            // Regression: UITextView drops "Paste" for an image-only pasteboard, so
            // the long-press edit menu only offered system items like "Autofill".
            // canPerformAction must surface paste: so the existing paste(_:) path
            // becomes reachable from the menu.
            XCTAssertTrue(view.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        }
    }

    func testShouldOfferImagePasteTrueForImagePasteboard() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            view.isEditable = true
            UIPasteboard.general.image = Self.fixtureImage()

            XCTAssertTrue(view.shouldOfferImagePaste())
        }
    }

    func testShouldOfferImagePasteFalseWhenNotEditable() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            view.isEditable = false
            UIPasteboard.general.image = Self.fixtureImage()

            // A disabled composer must not offer image paste even with an image on
            // the pasteboard.
            XCTAssertFalse(view.shouldOfferImagePaste())
        }
    }

    func testShouldOfferImagePasteFalseForTextOnlyPasteboard() {
        withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            view.isEditable = true
            UIPasteboard.general.string = "just text"

            // Text-only content must not be treated as an image paste.
            XCTAssertFalse(view.shouldOfferImagePaste())
        }
    }

    func testPasteSelectorDeliversImageFromPasteboard() async {
        // End-to-end check of the exact path a menu tap now dispatches: the
        // legacy paste(_:) selector reads UIPasteboard.general and fires
        // onPastedImage. This is independent of the canPerformAction gate.
        await withClearedGeneralPasteboard {
            let view = ImagePasteTextView()
            UIPasteboard.general.image = Self.fixtureImage()

            let callback = expectation(description: "paste(_:) delivered image")
            view.onPastedImage = { pastedImage in
                XCTAssertFalse(pastedImage.data.isEmpty)
                XCTAssertEqual(pastedImage.typeIdentifier, UTType.png.identifier)
                callback.fulfill()
            }
            view.onPastedImageError = { message in
                XCTFail("paste(_:) should deliver the image, got: \(message)")
            }

            view.paste(nil as Any?)

            await fulfillment(of: [callback], timeout: 5.0)
        }
    }

    func testProgrammaticTextApplicationDoesNotPublishAsUserEditing() {
        var value = "old"
        var userEditCount = 0
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID(),
            onUserEdit: { userEditCount += 1 }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        coordinator.isApplyingProgrammaticState = true

        let textView = ImagePasteTextView()
        textView.text = "restored"

        coordinator.textViewDidChange(textView)

        XCTAssertEqual(value, "old")
        XCTAssertEqual(
            userEditCount, 0,
            "A programmatic replacement must never claim session ownership"
        )
    }

    /// The ownership signal for the composer-race fix: a genuine user edit
    /// must claim ownership synchronously in the delegate callback, BEFORE
    /// the SwiftUI binding observes the new text.
    func testUserEditInvokesOnUserEditBeforeBindingUpdate() {
        var value = ""
        var events: [String] = []
        let view = ComposerPasteTextView(
            text: Binding(
                get: { value },
                set: { value = $0; events.append("binding") }
            ),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID(),
            onUserEdit: { events.append("onUserEdit") }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)

        let textView = ImagePasteTextView()
        textView.text = "typed"
        coordinator.textViewDidChange(textView)

        XCTAssertEqual(events, ["onUserEdit", "binding"])
        XCTAssertEqual(value, "typed")
    }

    /// Every genuine mutation claims ownership; the per-generation latch that
    /// collapses repeated claims into one automatic-restoration cancellation
    /// lives in AppState (testComposerUserEditLatchesUntilNextAutomaticWorkGeneration)
    /// and must stay out of the bridge.
    func testRepeatedUserEditsInvokeOnUserEditEachTime() {
        var value = ""
        var userEditCount = 0
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID(),
            onUserEdit: { userEditCount += 1 }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        let textView = ImagePasteTextView()

        textView.text = "a"
        coordinator.textViewDidChange(textView)
        textView.text = "ab"
        coordinator.textViewDidChange(textView)
        textView.text = "a"
        coordinator.textViewDidChange(textView)

        XCTAssertEqual(userEditCount, 3)
        XCTAssertEqual(value, "a")
    }

    /// The `isActive` half of the guard is load-bearing for ownership: a
    /// delegate delivery racing `dismantleUIView`/`deactivate` must not claim.
    func testInactiveCoordinatorDoesNotClaimOwnershipOnUserEdit() {
        var value = ""
        var userEditCount = 0
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID(),
            onUserEdit: { userEditCount += 1 }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        coordinator.isActive = false

        let textView = ImagePasteTextView()
        textView.text = "typed"
        coordinator.textViewDidChange(textView)

        XCTAssertEqual(userEditCount, 0)
        XCTAssertEqual(value, "")
    }

    /// A programmatic replacement that arrives while IME composition is
    /// active is deferred until the composition ends. When it lands, it must
    /// do so without an ownership claim: the replacement is applied through
    /// the programmatic machinery, and no `textViewDidChange` ownership
    /// callback fires for it.
    func testDeferredIMEProgrammaticReplacementDoesNotClaimOwnership() {
        var value = ""
        var userEditCount = 0
        let editorIdentity = UUID()
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: editorIdentity,
            onUserEdit: { userEditCount += 1 }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        let textView = ImagePasteTextView()
        // Establish the editor identity first — production does this on the
        // first updateUIView pass, before any replacement can be deferred.
        coordinator.apply(
            text: "",
            programmaticRevision: 0,
            editorIdentity: editorIdentity,
            to: textView
        )

        // Active IME composition.
        textView.setMarkedText("に", selectedRange: NSRange(location: 0, length: 0))
        XCTAssertNotNil(textView.markedTextRange, "Test fixture requires marked text")

        // The replacement is queued, not applied, and claims nothing.
        coordinator.apply(
            text: "replaced",
            programmaticRevision: 1,
            editorIdentity: editorIdentity,
            to: textView
        )
        XCTAssertNotEqual(textView.text, "replaced")
        XCTAssertEqual(userEditCount, 0)

        // An old binding echo during the same revision cannot displace it.
        coordinator.apply(text: "に", programmaticRevision: 1, editorIdentity: editorIdentity, to: textView)

        // Composition ends without a user edit; the next revision-gated pass
        // lands the deferred replacement through the programmatic path.
        textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        coordinator.apply(
            text: "replaced",
            programmaticRevision: 1,
            editorIdentity: editorIdentity,
            to: textView
        )

        XCTAssertEqual(textView.text, "replaced")
        XCTAssertEqual(
            userEditCount, 0,
            "A deferred programmatic replacement must not become a user ownership claim"
        )
    }

    /// The production-realistic commit interleaving: the user accepts the
    /// composition, the delegate fires ONCE for that genuine commit, and the
    /// deferred replacement landing at the end of the same callback (through
    /// the flag-guarded programmatic path) must not claim a second time.
    func testCompositionCommitClaimsOnceWhileDeferredReplacementLands() {
        var value = ""
        var userEditCount = 0
        let editorIdentity = UUID()
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(false),
            measuredHeight: .constant(44),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: editorIdentity,
            onUserEdit: { userEditCount += 1 }
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        let textView = ImagePasteTextView()
        coordinator.apply(
            text: "",
            programmaticRevision: 0,
            editorIdentity: editorIdentity,
            to: textView
        )

        // Composition active, intentional replacement queued.
        textView.setMarkedText("に", selectedRange: NSRange(location: 0, length: 0))
        coordinator.apply(
            text: "replaced",
            programmaticRevision: 1,
            editorIdentity: editorIdentity,
            to: textView
        )
        XCTAssertEqual(userEditCount, 0)

        // The user accepts the composition: the marked text commits and the
        // delegate delivers the change. The claim fires for the commit; the
        // deferred replacement lands inside the same callback, guarded.
        textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        coordinator.textViewDidChange(textView)

        XCTAssertEqual(
            userEditCount, 1,
            "The genuine composition commit claims exactly once"
        )
        XCTAssertEqual(textView.text, "replaced")
        XCTAssertEqual(value, "replaced")
    }

    func testInactiveCoordinatorDoesNotPublishFocusOrMeasuredHeightChanges() {
        var isFocused = false
        var measuredHeight: CGFloat = 44
        let view = ComposerPasteTextView(
            text: .constant(""),
            isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
            measuredHeight: Binding(get: { measuredHeight }, set: { measuredHeight = $0 }),
            enabled: true,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID()
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        coordinator.isActive = false

        let textView = ImagePasteTextView()

        coordinator.textViewDidBeginEditing(textView)
        coordinator.updateMeasuredHeight(88)
        coordinator.textViewDidEndEditing(textView)

        XCTAssertFalse(isFocused)
        XCTAssertEqual(measuredHeight, 44)
    }

    func testPasteItemProvidersDeliversImageData() async {
        let view = ImagePasteTextView()
        let expectedData = Data([0x89, 0x50, 0x4E, 0x47])
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all
        ) { completion in
            completion(expectedData, nil)
            return nil
        }

        let callback = expectation(description: "pasted image callback")
        view.onPastedImage = { pastedImage in
            XCTAssertEqual(pastedImage.data, expectedData)
            XCTAssertEqual(pastedImage.typeIdentifier, UTType.png.identifier)
            callback.fulfill()
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testDroppedFilesOnTheFieldGoToTheComposerAsFiles() async throws {
        let view = ImagePasteTextView()
        let provider = NSItemProvider()
        provider.suggestedName = "report.pdf"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { completion in
            completion(Data("%PDF".utf8), nil)
            return nil
        }
        let words = NSItemProvider(object: NSString(string: "dragged words"))
        view.onPastedImage = { _ in XCTFail("A PDF is not an image paste") }

        let callback = expectation(description: "dropped files callback")
        view.onDroppedFiles = { providers in
            XCTAssertEqual(providers.count, 1, "The dragged words go to the text, not the files")
            XCTAssertTrue(providers.first === provider)
            callback.fulfill()
        }
        XCTAssertTrue(view.canPaste([provider]))

        view.paste(itemProviders: [provider, words])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testCanPasteAcceptsImageItemProvider() {
        let view = ImagePasteTextView()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all
        ) { completion in
            completion(Data([0x89, 0x50, 0x4E, 0x47]), nil)
            return nil
        }

        XCTAssertEqual(
            view.pasteConfiguration?.acceptableTypeIdentifiers,
            [UTType.text.identifier, UTType.image.identifier, UTType.item.identifier]
        )
        XCTAssertTrue(view.canPaste([provider]))
    }

    func testPasteItemProvidersReportsImageLoadFailure() async {
        let view = ImagePasteTextView()
        let expectedError = NSError(
            domain: "ComposerPasteTextViewTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The image provider failed."]
        )
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all
        ) { completion in
            completion(nil, expectedError)
            return nil
        }

        let callback = expectation(description: "pasted image error callback")
        view.onPastedImageError = { message in
            XCTAssertFalse(message.isEmpty)
            callback.fulfill()
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testPasteItemProvidersFallsBackToUIImageWhenImageDataFails() async {
        let view = ImagePasteTextView()
        let expectedImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { rendererContext in
            UIColor.systemOrange.setFill()
            rendererContext.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let expectedError = NSError(
            domain: "ComposerPasteTextViewTests",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "The raw image representation failed."]
        )
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.png.identifier,
            visibility: .all
        ) { completion in
            completion(nil, expectedError)
            return nil
        }
        provider.registerObject(ofClass: UIImage.self, visibility: .all) { completion in
            completion(expectedImage, nil)
            return nil
        }

        let callback = expectation(description: "fallback image callback")
        view.onPastedImage = { pastedImage in
            XCTAssertFalse(pastedImage.data.isEmpty)
            XCTAssertEqual(pastedImage.typeIdentifier, UTType.png.identifier)
            callback.fulfill()
        }
        view.onPastedImageError = { message in
            XCTFail("Image object fallback should succeed, got: \(message)")
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testPasteItemProvidersFallsBackToTextViewForText() async {
        let view = ImagePasteTextView()
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 44)
        view.isEditable = true
        view.becomeFirstResponder()

        let provider = NSItemProvider(object: NSString(string: "pasted text"))
        view.paste(itemProviders: [provider])

        let textInserted = expectation(description: "text pasted")
        let deadline = Date().addingTimeInterval(1.0)
        func checkText() {
            if view.text == "pasted text" {
                textInserted.fulfill()
            } else if Date() < deadline {
                DispatchQueue.main.async { checkText() }
            }
        }
        checkText()

        await fulfillment(of: [textInserted], timeout: 1.0)
    }

    func testPasteItemProvidersPreservesJPEGTypeIdentifier() async {
        let view = ImagePasteTextView()
        let expectedData = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.jpeg.identifier,
            visibility: .all
        ) { completion in
            completion(expectedData, nil)
            return nil
        }

        let callback = expectation(description: "pasted JPEG callback")
        view.onPastedImage = { pastedImage in
            XCTAssertEqual(pastedImage.data, expectedData)
            XCTAssertEqual(pastedImage.typeIdentifier, UTType.jpeg.identifier)
            callback.fulfill()
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testPasteItemProvidersNormalizesGenericJPEGToPNG() async {
        let view = ImagePasteTextView()
        let sourceImage = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { rendererContext in
            UIColor.systemOrange.setFill()
            rendererContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        guard let expectedJPEGData = sourceImage.jpegData(compressionQuality: 1) else {
            XCTFail("Could not create JPEG fixture")
            return
        }

        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.image.identifier,
            visibility: .all
        ) { completion in
            completion(expectedJPEGData, nil)
            return nil
        }

        let callback = expectation(description: "normalized generic image callback")
        view.onPastedImage = { pastedImage in
            XCTAssertNotEqual(pastedImage.data, expectedJPEGData)
            XCTAssertEqual(pastedImage.typeIdentifier, UTType.png.identifier)
            XCTAssertTrue(pastedImage.data.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))
            XCTAssertNotNil(UIImage(data: pastedImage.data))

            let metadata = ComposerBar.pastedImageAttachmentMetadata(
                for: pastedImage.typeIdentifier
            )
            XCTAssertEqual(metadata.name, "pasted-image.png")
            XCTAssertEqual(metadata.mimeType, "image/png")
            callback.fulfill()
        }
        view.onPastedImageError = { message in
            XCTFail("Generic JPEG should normalize successfully, got: \(message)")
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testPasteItemProvidersNormalizesGenericHEICToPNG() async throws {
        let sourceImage = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { rendererContext in
            UIColor.systemOrange.setFill()
            rendererContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        guard let expectedHEICData = encodedImageData(sourceImage, type: .heic) else {
            throw XCTSkip("HEIC encoding is unavailable in this test runtime")
        }

        let view = ImagePasteTextView()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.image.identifier,
            visibility: .all
        ) { completion in
            completion(expectedHEICData, nil)
            return nil
        }

        let callback = expectation(description: "normalized generic HEIC callback")
        view.onPastedImage = { pastedImage in
            XCTAssertNotEqual(pastedImage.data, expectedHEICData)
            XCTAssertEqual(pastedImage.typeIdentifier, UTType.png.identifier)
            XCTAssertTrue(pastedImage.data.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))
            XCTAssertNotNil(UIImage(data: pastedImage.data))
            callback.fulfill()
        }
        view.onPastedImageError = { message in
            XCTFail("Generic HEIC should normalize successfully, got: \(message)")
        }

        view.paste(itemProviders: [provider])

        await fulfillment(of: [callback], timeout: 5.0)
    }

    func testPastedImageAttachmentMetadataUsesImageType() {
        let metadata = ComposerBar.pastedImageAttachmentMetadata(for: UTType.jpeg.identifier)

        XCTAssertEqual(metadata.name, "pasted-image.jpeg")
        XCTAssertEqual(metadata.mimeType, "image/jpeg")
    }

    func testPastedImageErrorMessageIsVisibleComposerCopy() {
        XCTAssertEqual(
            ComposerBar.pastedImageErrorMessage("The image provider failed."),
            "Could not paste image: The image provider failed."
        )
    }

    /// Clears the general pasteboard, runs `body`, then clears it again.
    /// Scoped to the tests that actually write to UIPasteboard.general so
    /// every other test in this suite stays off the global pasteboard service
    /// entirely. Deliberately performs NO read of `items`: materializing
    /// existing clipboard content is what wedges CI simulators, while clears
    /// and writes stay safe. The trailing clear also keeps image payloads from
    /// leaking into later suites.
    private func withClearedGeneralPasteboard(_ body: () throws -> Void) rethrows {
        let pasteboard = UIPasteboard.general
        pasteboard.items = []
        defer { pasteboard.items = [] }
        try body()
    }

    /// Async counterpart for tests that await while their mutated pasteboard
    /// content is live (e.g. waiting on a paste callback expectation).
    private func withClearedGeneralPasteboard(_ body: () async throws -> Void) async rethrows {
        let pasteboard = UIPasteboard.general
        pasteboard.items = []
        defer { pasteboard.items = [] }
        try await body()
    }

    private static func fixtureImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
    }

    private final class HostedComposerModel: ObservableObject {
        @Published var text = "draft message"
        @Published var isFocused = false
        @Published var measuredHeight: CGFloat = 44
        @Published var enabled = true
        @Published var programmaticRevision: UInt64 = 0
        let editorIdentity = UUID()
        var onFocusWrite: ((Bool, [String]) -> Void)?
    }

    private struct HostedComposerView: View {
        @ObservedObject var model: HostedComposerModel
        var body: some View {
            ComposerPasteTextView(
                text: $model.text,
                isFocused: Binding(
                    get: { model.isFocused },
                    set: { value in
                        model.onFocusWrite?(value, Thread.callStackSymbols)
                        model.isFocused = value
                    }
                ),
                measuredHeight: $model.measuredHeight,
                enabled: model.enabled,
                onPastedImage: { _ in },
                onPastedImageError: { _ in },
                editorIdentity: model.editorIdentity,
                programmaticRevision: model.programmaticRevision
            )
            .frame(width: 320, height: 44)
        }
    }

    private func findSubview<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = findSubview(of: type, in: child) { return match }
        }
        return nil
    }

    private func pumpMainRunLoop(seconds: TimeInterval = 0.05) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Hosted UIKit/SwiftUI proof of the 2612131145 send-time watchdog path:
    /// disabling an already-focused ComposerPasteTextView must not resign first
    /// responder or write SwiftUI focus state synchronously inside updateUIView.
    func testDisablingFocusedComposerDoesNotResignSynchronouslyInsideUpdateUIView() throws {
        let model = HostedComposerModel()
        let host = UIHostingController(rootView: HostedComposerView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        pumpMainRunLoop()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(findSubview(of: ImagePasteTextView.self, in: host.view))
        XCTAssertTrue(textView.becomeFirstResponder(), "Hosted text view must become first responder")
        pumpMainRunLoop()
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(model.isFocused)

        var endEditingStacks: [[String]] = []
        var focusWriteStacks: [(Bool, [String])] = []
        let token = NotificationCenter.default.addObserver(
            forName: UITextView.textDidEndEditingNotification,
            object: textView,
            queue: nil
        ) { _ in
            endEditingStacks.append(Thread.callStackSymbols)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        model.onFocusWrite = { value, stack in
            focusWriteStacks.append((value, stack))
        }

        // Trigger the exact composer send-lock transition: enabled true -> false.
        model.enabled = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        let resignedDuringUpdate = endEditingStacks.contains { stack in
            stack.contains { $0.contains("ComposerPasteTextView") && $0.contains("updateUIView") }
        }
        let focusMutatedDuringUpdate = focusWriteStacks.contains { _, stack in
            stack.contains { $0.contains("ComposerPasteTextView") && $0.contains("updateUIView") }
        }
        XCTAssertFalse(
            resignedDuringUpdate,
            "UITextView.isEditable=false resigned first responder synchronously inside updateUIView: \(endEditingStacks.first?.prefix(12).joined(separator: " | ") ?? "")"
        )
        XCTAssertFalse(
            focusMutatedDuringUpdate,
            "SwiftUI isFocused binding was mutated synchronously inside updateUIView"
        )
        XCTAssertEqual(endEditingStacks.count, 0, "Resignation must wait until after the SwiftUI update pass")

        // On the next main-queue turn (outside updateUIView), the composer finishes disabling cleanly.
        pumpMainRunLoop(seconds: 0.1)
        XCTAssertFalse(textView.isFirstResponder)
        XCTAssertFalse(textView.isEditable)
        XCTAssertFalse(model.isFocused)
    }

    func testRapidDisableThenReenableHonorsLatestActiveStateWithoutDroppingFocus() throws {
        let model = HostedComposerModel()
        let host = UIHostingController(rootView: HostedComposerView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        pumpMainRunLoop()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(findSubview(of: ImagePasteTextView.self, in: host.view))
        XCTAssertTrue(textView.becomeFirstResponder())
        pumpMainRunLoop()
        XCTAssertTrue(textView.isFirstResponder)

        var endEditingCount = 0
        let token = NotificationCenter.default.addObserver(
            forName: UITextView.textDidEndEditingNotification,
            object: textView,
            queue: nil
        ) { _ in
            endEditingCount += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Toggle enabled false -> true before the deferred async turn fires.
        model.enabled = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        model.enabled = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        pumpMainRunLoop(seconds: 0.1)
        XCTAssertEqual(endEditingCount, 0, "Latest active state (enabled=true) must win without spurious resign")
        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertTrue(model.isFocused)
    }

    private final class ToggleableHostModel: ObservableObject {
        @Published var shown = true
        @Published var text = "turn 1"
        @Published var isFocused = false
        @Published var measuredHeight: CGFloat = 44
        @Published var enabled = true
        @Published var canSubmitFromReturn = true
        @Published var programmaticRevision: UInt64 = 0
        var editorIdentity = UUID()
        var submitCount = 0
    }

    private struct ToggleableHostView: View {
        @ObservedObject var model: ToggleableHostModel
        var body: some View {
            if model.shown {
                ComposerPasteTextView(
                    text: $model.text,
                    isFocused: $model.isFocused,
                    measuredHeight: $model.measuredHeight,
                    enabled: model.enabled,
                    onPastedImage: { _ in },
                    onPastedImageError: { _ in },
                    editorIdentity: model.editorIdentity,
                    programmaticRevision: model.programmaticRevision,
                    returnKeySends: true,
                    canSubmitFromReturn: model.canSubmitFromReturn,
                    onSubmitFromReturn: {
                        model.submitCount += 1
                        return true
                    }
                )
                .frame(width: 320, height: 44)
            } else {
                Color.clear.frame(width: 320, height: 44)
            }
        }
    }

    func testImmediateDismissReopenAndRepeatedFocusedSendsNeverResignInUpdateOrStall() throws {
        let started = Date()
        let model = ToggleableHostModel()
        let host = UIHostingController(rootView: ToggleableHostView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        pumpMainRunLoop()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        for cycle in 1...3 {
            let textView = try XCTUnwrap(findSubview(of: ImagePasteTextView.self, in: host.view))
            XCTAssertTrue(textView.becomeFirstResponder())
            pumpMainRunLoop()
            XCTAssertTrue(textView.isFirstResponder)

            var syncResignInUpdateOrDismantle = false
            let token = NotificationCenter.default.addObserver(
                forName: UITextView.textDidEndEditingNotification,
                object: textView,
                queue: nil
            ) { _ in
                let stack = Thread.callStackSymbols
                if stack.contains(where: {
                    $0.contains("ComposerPasteTextView") && ($0.contains("updateUIView") || $0.contains("dismantleUIView"))
                }) {
                    syncResignInUpdateOrDismantle = true
                }
            }

            // Simulate send lock immediately followed by screen dismissal on cycle 1,
            // and repeated send-unlock cycles on cycles 2 and 3.
            model.enabled = false
            model.canSubmitFromReturn = false
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()

            if cycle == 1 {
                model.shown = false
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                pumpMainRunLoop(seconds: 0.08)
                XCTAssertFalse(syncResignInUpdateOrDismantle)

                model.editorIdentity = UUID()
                model.enabled = true
                model.canSubmitFromReturn = true
                model.text = "turn 2"
                model.shown = true
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                pumpMainRunLoop(seconds: 0.08)
            } else {
                pumpMainRunLoop(seconds: 0.08)
                XCTAssertFalse(textView.isEditable)
                XCTAssertFalse(textView.isFirstResponder)

                model.enabled = true
                model.canSubmitFromReturn = true
                model.text = "turn \(cycle + 1)"
                model.programmaticRevision &+= 1
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                pumpMainRunLoop(seconds: 0.08)
                XCTAssertTrue(textView.isEditable)
            }
            NotificationCenter.default.removeObserver(token)
            XCTAssertFalse(syncResignInUpdateOrDismantle)
        }

        XCTAssertLessThan(Date().timeIntervalSince(started), 4.0, "Repeated sends and dismissal must remain responsive well below the 5s watchdog")
    }

    func testSubmissionEligibilityRemainsIndependentOfDeferredUIKitEditability() throws {
        let model = ToggleableHostModel()
        model.enabled = false
        model.canSubmitFromReturn = false
        let host = UIHostingController(rootView: ToggleableHostView(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        pumpMainRunLoop()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let textView = try XCTUnwrap(findSubview(of: ImagePasteTextView.self, in: host.view))
        XCTAssertFalse(textView.isEditable)

        // Flip enabled + canSubmitFromReturn to true, run updateUIView, and assert submission
        // eligibility before the deferred UIKit editability sync runs.
        model.enabled = true
        model.canSubmitFromReturn = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        XCTAssertFalse(textView.isEditable, "Editability flip is deferred to the next main-queue turn")
        XCTAssertTrue(textView.canSubmitFromReturn, "Submission eligibility updates synchronously")
        XCTAssertTrue(textView.handleReturnKeyPress(shiftPressed: false))
        XCTAssertEqual(model.submitCount, 1)

        pumpMainRunLoop(seconds: 0.08)
        XCTAssertTrue(textView.isEditable)
    }

    func testDisabledCoordinatorAllowsActiveMarkedTextCommitWhileBlockingPlainEdits() {
        var value = "にほん"
        let view = ComposerPasteTextView(
            text: Binding(get: { value }, set: { value = $0 }),
            isFocused: .constant(true),
            measuredHeight: .constant(44),
            enabled: false,
            onPastedImage: { _ in },
            onPastedImageError: { _ in },
            editorIdentity: UUID()
        )
        let coordinator = ComposerPasteTextView.Coordinator(view)
        let textView = ImagePasteTextView()
        textView.text = "plain"
        XCTAssertFalse(coordinator.textView(textView, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "!"))

        textView.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(textView.markedTextRange)
        XCTAssertTrue(
            coordinator.textView(textView, shouldChangeTextIn: NSRange(location: 0, length: 3), replacementText: "日本"),
            "Active IME composition must not be dropped while editability disable is deferred"
        )
    }

    private func encodedImageData(_ image: UIImage, type: UTType) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
