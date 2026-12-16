import Combine
import XCTest
@testable import Conduit

@MainActor
final class ComposerDraftStoreTests: XCTestCase {
    func testOlderDraftsDecodeAndRecipientOnlyDraftSurvivesRelaunch() throws {
        let older = try JSONDecoder().decode(ComposerDraft.self, from: Data(#"{"text":"old","attachments":[]}"#.utf8))
        XCTAssertEqual(older.text, "old")
        XCTAssertNil(older.roomRecipients)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let key = ComposerDraftKey(profile: "", sessionID: "room", dashboardID: UUID())
        let draft = ComposerDraft(text: "", attachments: [], roomRecipients: ["research-buddy"])
        XCTAssertTrue(ComposerDraftStore(fileURL: url).save(draft, for: key))
        XCTAssertEqual(ComposerDraftStore(fileURL: url).draft(for: key), draft)
    }

    func testDraftsAreRestoredPerConversationAndDashboardAfterRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let first = ComposerDraftKey(profile: "work", sessionID: "chat", dashboardID: UUID())
        let second = ComposerDraftKey(profile: "work", sessionID: "chat", dashboardID: UUID())
        let store = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertTrue(store.save(ComposerDraft(text: "日本語", attachments: []), for: first))
        XCTAssertTrue(store.save(ComposerDraft(text: "other", attachments: []), for: second))
        let restored = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertEqual(restored.draft(for: first).text, "日本語")
        XCTAssertEqual(restored.draft(for: second).text, "other")
    }

    func testAnInterruptedSendIsUnknownAndNeverAutomaticallyRestored() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let dashboard = UUID()
        let key = ComposerDraftKey(profile: "work", sessionID: "chat", dashboardID: dashboard)
        let draft = ComposerDraft(text: "sent?", attachments: [])
        let submission = ComposerDraftStore.Submission(id: UUID(), key: key, dashboardID: dashboard, draft: draft, pendingSendID: nil)
        let store = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertTrue(store.save(draft, for: key))
        XCTAssertTrue(store.beginSubmission(submission, clearingDraft: true))
        XCTAssertTrue(store.unknownSubmissions.isEmpty)
        XCTAssertTrue(store.save(ComposerDraft(text: "new draft", attachments: []), for: key))

        let relaunched = ComposerDraftStore(capacity: .max, fileURL: url)
        // The reservation keeps its time across the relaunch; the rest is unchanged.
        XCTAssertNotNil(relaunched.unknownSubmissions.first?.reservedAt)
        XCTAssertEqual(relaunched.unknownSubmissions.map { var saved = $0; saved.reservedAt = nil; return saved }, [submission])
        XCTAssertEqual(relaunched.draft(for: key).text, "new draft")
        XCTAssertTrue(relaunched.finishSubmission(submission.id, restoring: true))
        XCTAssertEqual(relaunched.draft(for: key).text, "sent?\n\nnew draft")
        XCTAssertTrue(ComposerDraftStore(capacity: .max, fileURL: url).unknownSubmissions.isEmpty)
    }

    func testUnreadableSnapshotIsNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let original = Data("not a snapshot".utf8)
        try original.write(to: url)
        let store = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertTrue(store.persistenceFailed)
        XCTAssertFalse(store.save(ComposerDraft(text: "new", attachments: []), for: ComposerDraftKey(profile: "work", sessionID: "chat")))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testNewChatSubmissionIsReboundBeforeNetworkSend() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let dashboard = UUID()
        let original = ComposerDraftKey(profile: "work", sessionID: ComposerDraftKey.newConversationSessionID, dashboardID: dashboard)
        let created = ComposerDraftKey(profile: "work", sessionID: "created-chat", dashboardID: dashboard)
        let id = UUID()
        let store = ComposerDraftStore(fileURL: url)
        XCTAssertTrue(store.beginSubmission(.init(id: id, key: original, dashboardID: dashboard,
                                                  draft: .init(text: "hello", attachments: []), pendingSendID: nil), clearingDraft: true))
        XCTAssertTrue(store.rebindSubmission(id, to: created))
        let relaunched = ComposerDraftStore(fileURL: url)
        XCTAssertEqual(relaunched.unknownSubmissions.first?.key, created)
        XCTAssertEqual(relaunched.unknownSubmissions.first?.draft.text, "hello")
    }

    func testAttachmentCopySurvivesTheStagingFileBeingRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("photo.jpg")
        try Data("photo".utf8).write(to: original)
        let item = Attachment(id: "photo", name: "photo.jpg", uri: original.absoluteString, mimeType: "image/jpeg", kind: .image)
        let key = ComposerDraftKey(profile: "work", sessionID: "chat", dashboardID: UUID())
        let url = directory.appendingPathComponent("drafts.json")
        XCTAssertTrue(ComposerDraftStore(fileURL: url).save(.init(text: "", attachments: [item]), for: key))
        try FileManager.default.removeItem(at: original)
        let restored = ComposerDraftStore(fileURL: url).draft(for: key)
        let copy = try XCTUnwrap(restored.attachments.first.flatMap { URL(string: $0.uri) })
        XCTAssertEqual(try Data(contentsOf: copy), Data("photo".utf8))
    }

    func testWaitingMessageRestoreIsIdempotentAcrossAnInterruptedTransfer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let key = ComposerDraftKey(profile: "work", sessionID: "chat", dashboardID: UUID())
        let pendingID = UUID()
        let first = ComposerDraftStore(fileURL: url)
        XCTAssertTrue(first.saveRestoredPending(pendingID, draft: .init(text: "waiting\n\nnew words", attachments: []), for: key))
        // The pending file still exists if the process died before removing it.
        let second = ComposerDraftStore(fileURL: url)
        XCTAssertTrue(second.hasRestoredPending(pendingID))
        XCTAssertTrue(second.saveRestoredPending(pendingID, draft: .init(text: "waiting\n\nwaiting\n\nnew words", attachments: []), for: key))
        XCTAssertEqual(second.draft(for: key).text, "waiting\n\nnew words")
    }

    func testProgrammaticRestoredSlashDraftKeepsSuggestionsHidden() {
        XCTAssertFalse(
            ComposerBar.shouldShowSlashSuggestions(
                for: "/status",
                isProgrammaticDraftRestore: true
            )
        )
        XCTAssertTrue(
            ComposerBar.shouldShowSlashSuggestions(
                for: "/status",
                isProgrammaticDraftRestore: false
            )
        )
    }

    func testPrefillForANewChatWaitsForThatChatsDraft() {
        let leaving = ComposerBar.composerDraftKey(for: "open-chat", profile: "default")
        let opened = ComposerBar.composerDraftKey(for: "new-chat", profile: "default")
        let identity = ChatScrollSessionIdentity(
            profile: "default",
            canonicalSessionID: "new-chat",
            equivalentSessionIDs: ["new-chat-runtime"],
            isReconciling: false,
            settledRevision: 1
        )

        // The new chat and its prefill arrive in one update: until the new
        // chat's draft is loaded, the prefill stays out of the one being left.
        XCTAssertFalse(ComposerBar.shouldApplyPrefill(for: opened, loaded: leaving, identity: identity))
        XCTAssertTrue(ComposerBar.shouldApplyPrefill(for: opened, loaded: opened, identity: identity))
        XCTAssertTrue(
            ComposerBar.shouldApplyPrefill(
                for: ComposerBar.composerDraftKey(for: "new-chat-runtime", profile: "default"),
                loaded: opened,
                identity: identity
            ),
            "The same chat under its runtime id"
        )
        XCTAssertFalse(ComposerBar.shouldApplyPrefill(for: nil, loaded: opened, identity: identity), "Nothing waiting")
        XCTAssertFalse(ComposerBar.shouldApplyPrefill(for: opened, loaded: nil, identity: identity), "No draft loaded yet")
        XCTAssertFalse(
            ComposerBar.shouldApplyPrefill(
                for: opened,
                loaded: ComposerBar.composerDraftKey(for: "new-chat", profile: "work"),
                identity: identity
            ),
            "Another profile's chat with the same id"
        )
    }

    func testComposerRedrawsOnlyWhenWhatItShowsChanges() {
        let suite = "ComposerDraftStoreTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("No test defaults") }
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let appState = AppState(defaults: defaults, loadSavedConnection: false)
        let updates = ComposerUpdates(appState)
        var sends = 0
        let subscription = updates.objectWillChange.sink { sends += 1 }
        defer { subscription.cancel() }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        // Hosted runners can stall the main queue past a fixed settle: wait
        // for the redraw itself, capped at 10 s, then settle once more so an
        // extra one would still show.
        func settle(until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            settle()
        }

        appState.objectWillChange.send()
        appState.objectWillChange.send()
        settle()
        XCTAssertEqual(sends, 0, "a publish that changes nothing the composer shows")

        appState.composerNotice = "Reconnecting"
        appState.activeAgents = 2
        settle(until: { sends >= 1 })
        XCTAssertEqual(sends, 1, "changes in one turn redraw it once")

        appState.showModelPicker = true
        settle(until: { sends >= 2 })
        XCTAssertEqual(sends, 2)
    }

    func testPrefillIsForTheOpenChatUntilTheComposerTakesIt() {
        let suite = "ComposerDraftStoreTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("No test defaults") }
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let appState = AppState(defaults: defaults, loadSavedConnection: false)
        appState.activeSessionId = "new-chat"

        appState.prefillComposer("Set up a scheduled check")
        let token = appState.composerPrefillToken

        XCTAssertEqual(
            appState.composerPrefillDraftKey,
            ComposerBar.composerDraftKey(for: "new-chat", profile: appState.activeProfile)
        )
        appState.consumeComposerPrefill(UUID())
        XCTAssertNotNil(appState.composerPrefillDraftKey, "An older prefill's token doesn't take a newer one")
        appState.consumeComposerPrefill(token)
        XCTAssertNil(appState.composerPrefillDraftKey)
        XCTAssertEqual(appState.composerPrefillText, "Set up a scheduled check")
    }

    func testAFailedSubmissionJoinsWhatWasTypedSinceInsteadOfBeingLost() {
        let store = ComposerDraftStore(capacity: 12)
        let key = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let reply = ComposerReplyReference(authorName: "Hermes", text: "Earlier answer")
        let submittedPhoto = Attachment(
            id: "submitted-attachment",
            name: "submitted.png",
            uri: "file:///tmp/submitted.png",
            mimeType: "image/png",
            kind: .image
        )
        let newerPhoto = Attachment(
            id: "newer-attachment",
            name: "newer.png",
            uri: "file:///tmp/newer.png",
            mimeType: "image/png",
            kind: .image
        )
        let failedSubmission = ComposerDraft(text: "old submitted draft", attachments: [submittedPhoto], replyReference: reply)
        store.save(ComposerDraft(text: "newer saved draft", attachments: [newerPhoto]), for: key)

        store.restoreFailedSubmission(failedSubmission, for: key)

        // Nothing is lost: the failed message first, then what was typed
        // since, with both photos and the reply it quoted.
        XCTAssertEqual(store.draft(for: key), ComposerDraft(
            text: "old submitted draft\n\nnewer saved draft",
            attachments: [newerPhoto, submittedPhoto],
            replyReference: reply
        ))
    }

    func testAFailedSubmissionComesBackWhole() {
        let store = ComposerDraftStore(capacity: 12)
        let key = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let failedSubmission = ComposerDraft(text: "old submitted draft", attachments: [])

        store.restoreFailedSubmission(failedSubmission, for: key)

        XCTAssertEqual(store.draft(for: key), failedSubmission)
    }

    func testSuccessfulSubmissionRemovesOnlyUnchangedSubmittedDraft() {
        let store = ComposerDraftStore(capacity: 12)
        let key = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let submittedDraft = ComposerDraft(text: "submitted draft", attachments: [
            Attachment(
                id: "submitted-attachment",
                name: "submitted.txt",
                uri: "file:///tmp/submitted.txt",
                mimeType: "text/plain",
                kind: .document
            )
        ])

        store.save(submittedDraft, for: key)
        let submittedBucket = store.submissionBucket(for: key)

        store.removeDraft(for: submittedBucket)

        XCTAssertEqual(store.draft(for: key), .empty)
    }

    func testSuccessfulSubmissionDoesNotDeleteNewerSavedDraftForOriginalKey() {
        let store = ComposerDraftStore(capacity: 12)
        let key = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let submittedDraft = ComposerDraft(text: "submitted draft", attachments: [
            Attachment(
                id: "submitted-attachment",
                name: "submitted.txt",
                uri: "file:///tmp/submitted.txt",
                mimeType: "text/plain",
                kind: .document
            )
        ])
        let newerDraftWithSameContent = submittedDraft

        store.save(submittedDraft, for: key)
        let submittedBucket = store.submissionBucket(for: key)
        store.save(newerDraftWithSameContent, for: key)

        store.removeDraft(for: submittedBucket)

        XCTAssertEqual(store.draft(for: key), newerDraftWithSameContent)
    }

    func testConfirmedRuntimeAliasUsesOneDraftIdentity() {
        let identity = ChatScrollSessionIdentity(
            profile: "default",
            canonicalSessionID: "stored-session",
            equivalentSessionIDs: ["runtime-session"],
            isReconciling: false,
            settledRevision: 1
        )
        let storedKey = ComposerBar.composerDraftKey(
            for: "stored-session",
            profile: "default"
        )
        let runtimeKey = ComposerBar.composerDraftKey(
            for: "runtime-session",
            profile: "default"
        )
        let unrelatedKey = ComposerBar.composerDraftKey(
            for: "other-session",
            profile: "default"
        )

        XCTAssertTrue(ComposerBar.draftKeysAreEquivalent(storedKey, runtimeKey, identity: identity))
        XCTAssertFalse(ComposerBar.draftKeysAreEquivalent(storedKey, unrelatedKey, identity: identity))
    }

    func testDraftMigrationPreservesTextAndAttachmentsAcrossRuntimeAlias() {
        let store = ComposerDraftStore(capacity: 12)
        let runtimeKey = ComposerBar.composerDraftKey(
            for: "runtime-session",
            profile: "default"
        )
        let storedKey = ComposerBar.composerDraftKey(
            for: "stored-session",
            profile: "default"
        )
        let draft = ComposerDraft(
            text: "keep this while Hermes rotates IDs",
            attachments: [Attachment(
                id: "attachment",
                name: "notes.txt",
                uri: "file:///tmp/notes.txt",
                mimeType: "text/plain",
                kind: .document
            )]
        )

        store.save(draft, for: runtimeKey)
        store.migrateDraft(from: runtimeKey, to: storedKey)

        XCTAssertEqual(store.draft(for: storedKey), draft)
        XCTAssertEqual(store.draft(for: runtimeKey), .empty)
    }

    func testAliasMigrationKeepsBothDraftsWhenDestinationAlreadyHasWords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let source = ComposerDraftKey(profile: "work", sessionID: "runtime")
        let destination = ComposerDraftKey(profile: "work", sessionID: "stored")
        let original = ComposerDraft(text: "offline words", attachments: [])
        let newer = ComposerDraft(text: "words already here", attachments: [])
        let store = ComposerDraftStore(fileURL: url)
        XCTAssertTrue(store.save(original, for: source))
        XCTAssertTrue(store.save(newer, for: destination))

        XCTAssertFalse(store.migrateDraft(from: source, to: destination))

        let relaunched = ComposerDraftStore(fileURL: url)
        XCTAssertEqual(relaunched.draft(for: source), original)
        XCTAssertEqual(relaunched.draft(for: destination), newer)
    }

    func testAliasMigrationKeepsDurableAttachmentAfterRelaunchAndStagingRemoval() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appendingPathComponent("notes.txt")
        let bytes = Data("offline attachment".utf8)
        try bytes.write(to: staged)
        let url = directory.appendingPathComponent("drafts.json")
        let source = ComposerDraftKey(profile: "work", sessionID: "runtime")
        let destination = ComposerDraftKey(profile: "work", sessionID: "stored")
        let store = ComposerDraftStore(fileURL: url)
        XCTAssertTrue(store.save(.init(text: "keep file", attachments: [.init(
            id: "notes", name: "notes.txt", uri: staged.absoluteString,
            mimeType: "text/plain", kind: .document
        )]), for: source))
        XCTAssertTrue(store.migrateDraft(from: source, to: destination))
        try FileManager.default.removeItem(at: staged)

        let relaunched = ComposerDraftStore(fileURL: url)
        let restored = relaunched.draft(for: destination)
        XCTAssertEqual(restored.text, "keep file")
        let attachmentURL = try XCTUnwrap(restored.attachments.first.flatMap { URL(string: $0.uri) })
        XCTAssertEqual(try Data(contentsOf: attachmentURL), bytes)
        XCTAssertFalse(relaunched.hasDraft(for: source))
    }

    func testAliasMigrationDoesNotReplaceUnknownDeliveryAtDestination() {
        let dashboard = UUID()
        let source = ComposerDraftKey(profile: "work", sessionID: "runtime", dashboardID: dashboard)
        let destination = ComposerDraftKey(profile: "work", sessionID: "stored", dashboardID: dashboard)
        let store = ComposerDraftStore()
        let pending = ComposerDraftStore.Submission(
            id: UUID(), key: destination, dashboardID: dashboard,
            draft: .init(text: "delivery unconfirmed", attachments: []), pendingSendID: nil,
            reservedAt: Date(timeIntervalSince1970: 123)
        )
        XCTAssertTrue(store.beginSubmission(pending, clearingDraft: true))
        XCTAssertTrue(store.save(.init(text: "offline words", attachments: []), for: source))

        XCTAssertFalse(store.migrateDraft(from: source, to: destination))

        XCTAssertEqual(store.draft(for: source).text, "offline words")
        XCTAssertEqual(store.submissions, [pending])
        XCTAssertFalse(store.hasDraft(for: destination))
    }

    func testAliasMigrationRollsBackWhenSnapshotCannotBeWritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let source = ComposerDraftKey(profile: "work", sessionID: "runtime")
        let destination = ComposerDraftKey(profile: "work", sessionID: "stored")
        let store = ComposerDraftStore(fileURL: url)
        let draft = ComposerDraft(text: "only copy", attachments: [])
        XCTAssertTrue(store.save(draft, for: source))
        let snapshot = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: directory)
        try Data("block directory creation".utf8).write(to: directory)

        XCTAssertFalse(store.migrateDraft(from: source, to: destination))

        XCTAssertTrue(store.persistenceFailed)
        XCTAssertEqual(store.draft(for: source), draft)
        XCTAssertFalse(store.hasDraft(for: destination))
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try snapshot.write(to: url)
        XCTAssertEqual(ComposerDraftStore(fileURL: url).draft(for: source), draft)
    }

    func testAutomaticAliasMigrationCannotCrossProfileOrDashboard() {
        let source = ComposerDraftKey(profile: "work", sessionID: "runtime", dashboardID: UUID())
        let store = ComposerDraftStore()
        XCTAssertTrue(store.save(.init(text: "stay here", attachments: []), for: source))
        XCTAssertFalse(store.migrateDraft(from: source, to: .init(
            profile: "other", sessionID: "stored", dashboardID: source.dashboardID
        )))
        XCTAssertFalse(store.migrateDraft(from: source, to: .init(
            profile: source.profile, sessionID: "stored", dashboardID: UUID()
        )))
        XCTAssertEqual(store.draft(for: source).text, "stay here")
    }

    func testPhotosPickerCompletionRequiresSameEditorAndDraftKey() {
        let editorIdentity = UUID()
        let originKey = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let destinationKey = ComposerBar.composerDraftKey(for: "session-b", profile: "default")
        let origin = ComposerBar.AsyncAttachmentContext(
            editorIdentity: editorIdentity,
            draftKey: originKey,
            attachmentGeneration: 4
        )

        XCTAssertTrue(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: originKey,
                currentAttachmentGeneration: 4
            )
        )
        XCTAssertFalse(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: UUID(),
                currentDraftKey: originKey,
                currentAttachmentGeneration: 4
            )
        )
        XCTAssertFalse(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: destinationKey,
                currentAttachmentGeneration: 4
            )
        )
        XCTAssertFalse(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: originKey,
                currentAttachmentGeneration: 5
            )
        )
    }

    func testLateAttachmentCompletionIsRejectedAfterSameSessionSubmission() {
        let editorIdentity = UUID()
        let key = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let openedBeforeSubmission = ComposerBar.photoImportContext(
            editorIdentity: editorIdentity,
            draftKey: key,
            attachmentGeneration: 11
        )

        XCTAssertFalse(
            ComposerBar.shouldAcceptPhotoPickerCompletion(
                openedIn: openedBeforeSubmission,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: key,
                currentAttachmentGeneration: 12
            )
        )
    }

    func testPhotosPickerCompletionUsesContextCapturedWhenPickerOpened() {
        let editorA = UUID()
        let editorB = UUID()
        let sessionA = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let sessionB = ComposerBar.composerDraftKey(for: "session-b", profile: "default")
        let openedInA = ComposerBar.photoImportContext(
            editorIdentity: editorA,
            draftKey: sessionA,
            attachmentGeneration: 3
        )

        XCTAssertFalse(
            ComposerBar.shouldAcceptPhotoPickerCompletion(
                openedIn: openedInA,
                currentEditorIdentity: editorB,
                currentDraftKey: sessionB,
                currentAttachmentGeneration: 3
            )
        )
        XCTAssertTrue(
            ComposerBar.shouldAcceptPhotoPickerCompletion(
                openedIn: openedInA,
                currentEditorIdentity: editorA,
                currentDraftKey: sessionA,
                currentAttachmentGeneration: 3
            )
        )
    }

    func testStalePhotosPickerCompletionDoesNotClearNewerPickerContext() {
        let sessionA = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let sessionB = ComposerBar.composerDraftKey(for: "session-b", profile: "default")
        let openedInA = ComposerBar.photoImportContext(
            editorIdentity: UUID(),
            draftKey: sessionA,
            attachmentGeneration: 1
        )
        let openedInB = ComposerBar.photoImportContext(
            editorIdentity: UUID(),
            draftKey: sessionB,
            attachmentGeneration: 2
        )

        XCTAssertFalse(
            ComposerBar.shouldClearPhotoImportContext(
                completingGeneration: 1,
                completingContext: openedInA,
                currentGeneration: 2,
                currentContext: openedInB
            )
        )
        XCTAssertTrue(
            ComposerBar.shouldClearPhotoImportContext(
                completingGeneration: 2,
                completingContext: openedInB,
                currentGeneration: 2,
                currentContext: openedInB
            )
        )
    }

    func testFileImporterCompletionRequiresSameEditorAndDraftKey() {
        let editorIdentity = UUID()
        let originKey = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let sameSessionOtherProfileKey = ComposerBar.composerDraftKey(for: "session-a", profile: "work")
        let origin = ComposerBar.AsyncAttachmentContext(
            editorIdentity: editorIdentity,
            draftKey: originKey,
            attachmentGeneration: 8
        )

        XCTAssertTrue(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: originKey,
                currentAttachmentGeneration: 8
            )
        )
        XCTAssertFalse(
            ComposerBar.shouldAcceptAsyncAttachmentCompletion(
                startedIn: origin,
                currentEditorIdentity: editorIdentity,
                currentDraftKey: sameSessionOtherProfileKey,
                currentAttachmentGeneration: 8
            )
        )
    }

    func testSessionHandoffRestoresIndependentDraftTextAndAttachments() {
        let store = ComposerDraftStore(capacity: 12)
        let sessionA = ComposerBar.composerDraftKey(for: "session-a", profile: "default")
        let sessionB = ComposerBar.composerDraftKey(for: "session-b", profile: "default")
        let attachmentA = Attachment(
            id: "attachment-a",
            name: "a.png",
            uri: "file:///tmp/a.png",
            mimeType: "image/png",
            kind: .image
        )
        let attachmentB = Attachment(
            id: "attachment-b",
            name: "b.txt",
            uri: "file:///tmp/b.txt",
            mimeType: "text/plain",
            kind: .document
        )
        let draftA = ComposerDraft(text: "draft A", attachments: [attachmentA])
        let draftB = ComposerDraft(text: "draft B", attachments: [attachmentB])

        store.save(draftA, for: sessionA)

        XCTAssertEqual(store.draft(for: sessionB), .empty)

        store.save(draftB, for: sessionB)

        XCTAssertEqual(store.draft(for: sessionA), draftA)
        XCTAssertEqual(store.draft(for: sessionB), draftB)
    }

    func testProfileSwitchUsesSeparateDraftKeyForSameSessionID() {
        let defaultKey = ComposerBar.composerDraftKey(for: "same-session", profile: "default")
        let workKey = ComposerBar.composerDraftKey(for: "same-session", profile: "work")

        XCTAssertEqual(defaultKey, ComposerDraftKey(profile: "default", sessionID: "same-session"))
        XCTAssertEqual(workKey, ComposerDraftKey(profile: "work", sessionID: "same-session"))
        XCTAssertNotEqual(defaultKey, workKey)
    }

    func testDraftsAreIsolatedByProfileAndSession() {
        let store = ComposerDraftStore(capacity: 12)
        let first = ComposerDraftKey(profile: "default", sessionID: "one")
        let second = ComposerDraftKey(profile: "default", sessionID: "two")
        let otherProfile = ComposerDraftKey(profile: "work", sessionID: "one")
        let draft = ComposerDraft(text: "draft one", attachments: [])

        store.save(draft, for: first)

        XCTAssertEqual(store.draft(for: first), draft)
        XCTAssertEqual(store.draft(for: second), ComposerDraft.empty)
        XCTAssertEqual(store.draft(for: otherProfile), ComposerDraft.empty)
    }

    func testSavingEmptyDraftRemovesTheBucket() {
        let store = ComposerDraftStore()
        let key = ComposerDraftKey(profile: "default", sessionID: "one")
        store.save(ComposerDraft(text: "text", attachments: []), for: key)
        store.save(.empty, for: key)

        XCTAssertEqual(store.draft(for: key), .empty)
    }

    func testClosingAChatKeepsTheDraftInTheFieldUnlessTheStoreWasCleared() {
        let store = ComposerDraftStore()
        let key = ComposerDraftKey(profile: "default", sessionID: "one")
        let loadedClearCount = store.clearCount

        // Back from a chat: what's in the field is kept under its draft.
        XCTAssertEqual(
            ComposerBar.draftKeyToKeep(
                loaded: key,
                loadedClearCount: loadedClearCount,
                storeClearCount: store.clearCount
            ),
            key
        )
        XCTAssertNil(
            ComposerBar.draftKeyToKeep(
                loaded: nil,
                loadedClearCount: loadedClearCount,
                storeClearCount: store.clearCount
            ),
            "Nothing loaded yet"
        )

        // A sign-out or server switch cleared the store: the composer
        // going away, or handing off to another chat, after it doesn't put
        // the draft back.
        store.removeAll()
        XCTAssertNil(
            ComposerBar.draftKeyToKeep(
                loaded: key,
                loadedClearCount: loadedClearCount,
                storeClearCount: store.clearCount
            )
        )
    }

    func testStoreEvictsTheOldestBucketWhenCapacityIsExceeded() {
        let store = ComposerDraftStore(capacity: 1)
        let first = ComposerDraftKey(profile: "default", sessionID: "one")
        let second = ComposerDraftKey(profile: "default", sessionID: "two")
        store.save(ComposerDraft(text: "one", attachments: []), for: first)
        store.save(ComposerDraft(text: "two", attachments: []), for: second)

        XCTAssertEqual(store.draft(for: first), .empty)
        XCTAssertEqual(store.draft(for: second).text, "two")
    }

    func testGenerationMetadataDoesNotOutliveBoundedDraftBuckets() {
        let store = ComposerDraftStore(capacity: 2)

        for index in 0..<5 {
            let key = ComposerDraftKey(profile: "default", sessionID: "session-\(index)")
            store.save(ComposerDraft(text: "draft \(index)", attachments: []), for: key)
        }

        XCTAssertLessThanOrEqual(generationMetadataCount(in: store), 2)

        store.save(.empty, for: ComposerDraftKey(profile: "default", sessionID: "session-4"))
        XCTAssertLessThanOrEqual(generationMetadataCount(in: store), 1)

        for index in 0..<5 {
            let key = ComposerDraftKey(profile: "default", sessionID: "empty-\(index)")
            store.save(.empty, for: key)
        }

        XCTAssertLessThanOrEqual(generationMetadataCount(in: store), 1)

        store.removeAll()
        XCTAssertEqual(generationMetadataCount(in: store), 0)
    }

    func testEvictedGenerationBucketDoesNotDeleteNewerDraft() {
        let store = ComposerDraftStore(capacity: 1)
        let submittedKey = ComposerDraftKey(profile: "default", sessionID: "submitted")
        let otherKey = ComposerDraftKey(profile: "default", sessionID: "other")
        let submittedDraft = ComposerDraft(text: "submitted", attachments: [])
        let newerDraft = ComposerDraft(text: "newer", attachments: [])

        store.save(submittedDraft, for: submittedKey)
        let staleBucket = store.submissionBucket(for: submittedKey)
        store.save(ComposerDraft(text: "other", attachments: []), for: otherKey)
        store.save(newerDraft, for: submittedKey)

        store.removeDraft(for: staleBucket)

        XCTAssertEqual(store.draft(for: submittedKey), newerDraft)
    }


    func testAsyncLoadMergesPreloadEditsWithoutClobberingThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let dashboard = UUID()
        let oldKey = ComposerDraftKey(profile: "work", sessionID: "old", dashboardID: dashboard)
        let newKey = ComposerDraftKey(profile: "work", sessionID: "new", dashboardID: dashboard)
        XCTAssertTrue(ComposerDraftStore(capacity: .max, fileURL: url)
            .save(ComposerDraft(text: "disk", attachments: []), for: oldKey))

        let store = ComposerDraftStore(capacity: .max, fileURL: url, asyncLoad: true)
        XCTAssertFalse(store.isLoaded)
        // Same actor turn as construction: this is deliberately ahead of the merge.
        XCTAssertTrue(store.save(ComposerDraft(text: "typed", attachments: []), for: newKey))
        await store.waitUntilLoaded()
        store.flushPendingWrites()

        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.draft(for: oldKey).text, "disk")
        XCTAssertEqual(store.draft(for: newKey).text, "typed")
        let relaunched = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertEqual(relaunched.draft(for: oldKey).text, "disk")
        XCTAssertEqual(relaunched.draft(for: newKey).text, "typed")
    }

    func testAsyncLoadTrimsLegacyCacheEntriesAndCapacityInMruOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let seed = ComposerDraftStore(capacity: .max, fileURL: url)
        for index in 0..<6 {
            let key = ComposerDraftKey(profile: "work", sessionID: "session-\(index)")
            XCTAssertTrue(seed.save(ComposerDraft(text: "draft \(index)", attachments: []), for: key))
        }
        let legacy = ComposerDraftKey(profile: "laa-session-cache-v1", sessionID: "device:list")
        XCTAssertTrue(seed.save(ComposerDraft(text: "[]", attachments: []), for: legacy))

        let store = ComposerDraftStore(capacity: 3, fileURL: url, asyncLoad: true)
        await store.waitUntilLoaded()
        store.flushPendingWrites()

        XCTAssertFalse(store.hasDraft(for: legacy))
        XCTAssertEqual(store.keys.map(\.sessionID), ["session-5", "session-4", "session-3"])
        let relaunched = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertFalse(relaunched.hasDraft(for: legacy))
        XCTAssertEqual(relaunched.keys.map(\.sessionID), ["session-5", "session-4", "session-3"])
    }

    func testCriticalSubmissionWriteBeforeAsyncLoadKeepsExistingDiskDrafts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("drafts.json")
        let dashboard = UUID()
        let oldKey = ComposerDraftKey(profile: "work", sessionID: "old", dashboardID: dashboard)
        let sendKey = ComposerDraftKey(profile: "work", sessionID: "send", dashboardID: dashboard)
        XCTAssertTrue(ComposerDraftStore(capacity: .max, fileURL: url)
            .save(ComposerDraft(text: "keep", attachments: []), for: oldKey))

        let store = ComposerDraftStore(capacity: .max, fileURL: url, asyncLoad: true)
        let submission = ComposerDraftStore.Submission(id: UUID(), key: sendKey, dashboardID: dashboard,
                                                       draft: ComposerDraft(text: "send", attachments: []), pendingSendID: nil)
        XCTAssertTrue(store.beginSubmission(submission, clearingDraft: false))
        await store.waitUntilLoaded()
        store.flushPendingWrites()

        let relaunched = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertEqual(relaunched.draft(for: oldKey).text, "keep")
        XCTAssertEqual(relaunched.unknownSubmissions.map(\.id), [submission.id])
    }

    func testComposerDraftKeyLookupUsesPerRevisionIndexWithoutRescanning() {
        let suite = "ComposerDraftStoreTests.index.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("No test defaults") }
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let appState = AppState(defaults: defaults, loadSavedConnection: false)
        let dashboard = UUID()

        var rows: [SessionSummary] = []
        rows.reserveCapacity(3020)
        for i in 0..<3019 {
            rows.append(SessionSummary(
                id: "sess-\(i)",
                alternateIds: [],
                title: "t\(i)",
                model: "Hermes",
                updatedLabel: "now",
                lastActivityAt: Double(i),
                profile: "laa-monet",
                source: .chat,
                isActive: false,
                isArchived: false,
                lineageRootId: nil
            ))
        }
        rows.append(SessionSummary(
            id: "runtime-target",
            alternateIds: ["alias-target"],
            title: "target",
            model: "Hermes",
            updatedLabel: "now",
            lastActivityAt: 9999,
            profile: "laa-monet",
            source: .chat,
            isActive: false,
            isArchived: false,
            lineageRootId: nil
        ))
        appState.sessions = rows
        appState.composerDraftKeyIndexRebuildsForTesting = 0
        appState.composerDraftKeyRowScansForTesting = 0

        let unknownKey = ComposerDraftKey(profile: "laa-monet", sessionID: "sess-0", dashboardID: dashboard)
        let missKey = ComposerDraftKey(profile: "laa-monet", sessionID: "unlisted-chat", dashboardID: dashboard)
        let targetKey = ComposerDraftKey(profile: "laa-monet", sessionID: "runtime-target", dashboardID: dashboard)
        let aliasKey = ComposerDraftKey(profile: "laa-monet", sessionID: "alias-target", dashboardID: dashboard)

        for _ in 0..<100 {
            XCTAssertFalse(appState.composerDraftKeysAreSameChat(unknownKey, missKey))
            XCTAssertTrue(appState.composerDraftKeysAreSameChat(targetKey, aliasKey))
        }
        XCTAssertEqual(appState.composerDraftKeyIndexRebuildsForTesting, 1)
        XCTAssertEqual(appState.composerDraftKeyRowScansForTesting, 3020)

        // Updating `sessions` invalidates the index once on the next lookup.
        appState.sessions.append(SessionSummary(
            id: "sess-new",
            alternateIds: ["alias-new"],
            title: "new",
            model: "Hermes",
            updatedLabel: "now",
            lastActivityAt: 10000,
            profile: nil,
            source: .chat,
            isActive: false,
            isArchived: false,
            lineageRootId: nil
        ))
        XCTAssertTrue(appState.composerDraftKeysAreSameChat(
            ComposerDraftKey(profile: "laa-monet", sessionID: "sess-new", dashboardID: dashboard),
            ComposerDraftKey(profile: "laa-monet", sessionID: "alias-new", dashboardID: dashboard)
        ))
        XCTAssertEqual(appState.composerDraftKeyIndexRebuildsForTesting, 2)

        // Zero-allocation `hasUnknownSubmissions` / `firstUnknownSubmission` match `unknownSubmissions`.
        let store = ComposerDraftStore(capacity: 8)
        XCTAssertFalse(store.hasUnknownSubmissions)
        let sub = ComposerDraftStore.Submission(
            id: UUID(), key: targetKey, dashboardID: dashboard,
            draft: ComposerDraft(text: "hi", attachments: []), pendingSendID: nil
        )
        XCTAssertTrue(store.beginSubmission(sub, clearingDraft: false))
        XCTAssertFalse(store.hasUnknownSubmissions)
        store.markSubmissionUnknown(sub.id)
        XCTAssertTrue(store.hasUnknownSubmissions)
        XCTAssertEqual(store.firstUnknownSubmission { $0.id == sub.id }?.id, sub.id)
    }

    private func generationMetadataCount(in store: ComposerDraftStore) -> Int {
        let storeMirror = Mirror(reflecting: store)
        guard let generations = storeMirror.children.first(where: { $0.label == "generations" })?.value else {
            XCTFail("ComposerDraftStore should expose generation metadata for this bounded-capacity regression")
            return Int.max
        }
        let generationsMirror = Mirror(reflecting: generations)
        XCTAssertEqual(generationsMirror.displayStyle, .dictionary)
        return generationsMirror.children.count
    }
}
