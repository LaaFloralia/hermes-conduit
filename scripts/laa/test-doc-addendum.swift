#if LAA_BUILD
// swiftc -D LAA_BUILD Conduit/LAA/Brain/{LAABrainModels,LAABrainRootRows,LAAMarkdownModel,LAAMarkdownDocumentModel,LAABrainLocalVault,LAABrainSaveCoordinator,LAABrainSaveJournal}.swift scripts/laa/test-doc-addendum.swift -o /tmp/test-doc-addendum
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Vault `Error.message` uses the app copy layer; this host fixture asserts typed failures.
enum AppLocalization {
    static func string(_ key: String) -> String { key }
}

@main struct DocAddendumFixture {
    @MainActor static func main() throws {
        func file(_ path: String, _ modifiedAt: String) -> LAABrainFile {
            .init(id: path, path: path, title: path, modifiedAt: modifiedAt, area: "", unreadable: nil)
        }
        let old = file("Company/Old.md", "2026-12-03T10:20:00+09:00")
        let latest = file("Company/New.md", "2026-12-03T02:20:00.004Z")
        let conflict = file("Company/Old.sync-conflict-20261203-X.md", "2026-12-03T22:20:00Z")
        let pins: Set<String> = ["Company/", "HQ/Empty/", "Missing/", old.path, "Missing.md"]
        let root = LAABrainRootRows(files: [old, latest, conflict], folders: ["Company", "HQ", "HQ/Empty"], pins: pins)
        precondition(root.recent == latest && root.hasConflicts)
        precondition(root.pinnedFiles == [old] && root.pinnedFolders == ["Company", "HQ/Empty"])
        let missing = LAABrainRootRows(files: [conflict], folders: [], pins: pins)
        precondition(missing.recent == nil && missing.pinnedFiles.isEmpty && missing.pinnedFolders.isEmpty)
        // The projection never removes missing pins: a later listing can restore either kind.
        let restored = LAABrainRootRows(files: [file("Missing.md", "2026-12-03T03:00:00Z")], folders: ["Missing"], pins: pins)
        precondition(restored.pinnedFolders == ["Missing"] && restored.pinnedFiles.map(\.path) == ["Missing.md"])

        func type(_ source: String, input: String, caret: Int? = nil) -> String? {
            let value = source as NSString
            guard let edit = LAAMarkdownFormat.typingShortcut(in: value,
                range: NSRange(location: caret ?? value.length, length: 0), input: input) else { return nil }
            return value.replacingCharacters(in: edit.range, with: edit.replacement)
        }
        let astral = "\u{2000B}" // One scalar, two UTF-16 code units.
        for marker in ["・", "-", "*", "- ", "* "] { precondition(type(astral + "\n" + marker, input: " ") == astral + "\n- ") }
        precondition(type("  []", input: " ") == "  - [ ] ")
        precondition(type("- [ ] ", input: "\n") == "" && type("前\n- ", input: "\n") == "前\n")
        precondition(type("Paragraph ・", input: " ") == nil && type("- Task", input: "\n") == nil)
        precondition(type("- URL", input: " ", caret: 1) == nil)
        try checkAttachment()
        checkAttachmentUndo()
        checkEditorAuditFixes()
        print("Doc addendum: root/pins/Recents, UTF-16 shortcuts, attachment conversion and containment, structural Undo/Redo, and 2026-12-04 editor audit fixes passed")
    }

    @MainActor private static func checkEditorAuditFixes() {
        // 1. blockStyle at end of line (off-by-one regression fix)
        precondition(LAAMarkdownFormat.blockStyle(at: 2, in: "- ") == .bullet)
        precondition(LAAMarkdownFormat.blockStyle(at: 6, in: "- [ ] ") == .checkbox)
        precondition(LAAMarkdownFormat.blockStyle(at: 10, in: "## Heading") == .heading2)
        precondition(LAAMarkdownFormat.blockStyle(at: 9, in: "# Heading") == .heading1)
        precondition(LAAMarkdownFormat.blockStyle(at: 7, in: "> Quote") == .quote)

        // 2. Smart Backspace on block markers and indented lists
        let heading = "## 見出し" as NSString
        let hEdit = LAAMarkdownFormat.backspaceMarkerRemoval(in: heading, range: NSRange(location: 2, length: 1))!
        precondition(heading.replacingCharacters(in: hEdit.range, with: hEdit.replacement) == "見出し" && hEdit.caret == 0)
        let checkbox = "- [ ] タスク" as NSString
        let cEdit = LAAMarkdownFormat.backspaceMarkerRemoval(in: checkbox, range: NSRange(location: 5, length: 1))!
        precondition(checkbox.replacingCharacters(in: cEdit.range, with: cEdit.replacement) == "タスク" && cEdit.caret == 0)
        let nested = "  - [ ] ネスト" as NSString
        let nEdit = LAAMarkdownFormat.backspaceMarkerRemoval(in: nested, range: NSRange(location: 7, length: 1))!
        precondition(nested.replacingCharacters(in: nEdit.range, with: nEdit.replacement) == "- [ ] ネスト" && nEdit.caret == 6)

        // 3. Return before marker does not double-insert marker
        precondition(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 0) == nil)
        precondition(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 3) == nil)
        precondition(LAAMarkdownFormat.returnInsertion(text: "- [ ] item", caret: 6)?.text == "- [ ] \n- [ ] item")

        // 4. Multiline setBlock and tab outdent
        let multi = LAAMarkdownFormat.setBlock(.bullet, text: "一文目\n二文目\n", selection: NSRange(location: 0, length: 7))
        precondition(multi.text == "- 一文目\n- 二文目\n" && multi.selection == NSRange(location: 2, length: 9))
        let back = LAAMarkdownFormat.setBlock(.bullet, text: multi.text, selection: multi.selection)
        precondition(back.text == "一文目\n二文目\n")
        let tabOut = LAAMarkdownFormat.indentChange(text: "\t- item", selection: NSRange(location: 3, length: 0), outdent: true)!
        precondition(tabOut.text == "- item" && tabOut.selection == NSRange(location: 2, length: 0))

        // 5. Standard markdown link styling without catching image embeds
        let line = "See [Guide](https://example.com) and ![alt](pic.png)"
        let spans = LAAMarkdownInline.spans(in: line, contentRange: NSRange(location: 0, length: (line as NSString).length))
        precondition(spans.count == 1 && spans[0].style == .link && (line as NSString).substring(with: spans[0].range) == "Guide")

        // 6. Attachment removal coalesces text runs + Undo/Redo, and table deletion after attachment keeps trailing run
        let manager = UndoManager()
        manager.groupsByEvent = false
        var saved = ""
        let model = LAAMarkdownDocumentModel(text: "前\n![[photo.jpg]]\n後") { saved = $0 }
        manager.beginUndoGrouping()
        precondition(model.removeAttachment(model.segments[1].id, undoManager: manager) != nil)
        manager.endUndoGrouping()
        precondition(saved == "前\n後" && model.segments.count == 1)
        manager.undo()
        precondition(saved == "前\n![[photo.jpg]]\n後" && model.segments.count == 3)
        manager.redo()
        precondition(saved == "前\n後" && model.segments.count == 1)

        let tableAfterImg = LAAMarkdownDocumentModel(text: "![[pic.jpg]]\n| a | b |\n| --- | --- |\n| 1 | 2 |") { _ in }
        let tableID = tableAfterImg.segments.first(where: { if case .table = $0.content { return true }; return false })!.id
        tableAfterImg.removeTable(tableID)
        precondition(tableAfterImg.segments.last?.isTrailingEntry == true && tableAfterImg.sourceText == "![[pic.jpg]]")

        // 7. Image insertion syncs live text and supports fallback segment
        let liveModel = LAAMarkdownDocumentModel(text: "Old") { _ in }
        let ins = liveModel.imageInsertion(at: NSRange(location: 3, length: 0), in: liveModel.segments[0].id, liveText: "New")!
        precondition(ins.source == "New" && liveModel.sourceText == "New")
        precondition(liveModel.fallbackImageInsertion()?.selection == NSRange(location: 3, length: 0))
    }

    @MainActor private static func checkAttachmentUndo() {
        let selectedText = "\u{2000B}"
        let source = "![[old.jpg]]\r\nAlpha \(selectedText) omega\r\n![[end.jpg]]"
        let selection = NSRange(location: 6, length: 2)
        let manager = UndoManager()
        manager.groupsByEvent = false
        var saved = ""
        let model = LAAMarkdownDocumentModel(text: source) { saved = $0 }
        let original = model.activeTextSegment
        let insertion = model.imageInsertion(at: selection)!
        var restored: (UUID, NSRange)?
        manager.beginUndoGrouping()
        let inserted = model.insertImage("new.jpg", at: insertion, undoManager: manager, restoreSelection: { restored = ($0, $1) })
        manager.endUndoGrouping()
        precondition(inserted != nil && saved.contains("![[new.jpg]]") && !saved.contains(selectedText))
        manager.undo()
        precondition(Data(source.utf8) == Data(saved.utf8) && restored?.0 == original && restored?.1 == selection)
        manager.redo()
        precondition(saved.contains("![[new.jpg]]") && restored?.0 == inserted && restored?.1 == NSRange(location: 0, length: 0))
    }

    private static func checkAttachment() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("doc-addendum-" + UUID().uuidString)
        let root = sandbox.appendingPathComponent("Vault", isDirectory: true)
        let config = root.appendingPathComponent(".obsidian/app.json")
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        let bitmap = CGContext(data: nil, width: 2400, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let png = NSMutableData()
        let encoder = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(encoder, bitmap.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(encoder))
        let image = png as Data
        let defaultFile = try LAABrainLocalVault.writeAttachment(root: root, notePath: "Note.md", image: image)
        let file = root.appendingPathComponent("Attachments/" + defaultFile)
        let output = CGImageSourceCreateWithURL(file as CFURL, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(output, 0, nil)!
        precondition(CGImageSourceGetType(output) as String? == UTType.jpeg.identifier)
        precondition(decoded.width == 2048 && decoded.height < decoded.width)
        let resolvedDefault = try LAABrainVaultIO.attachment(root: root, currentPath: "Sub/Note.md", target: defaultFile)
        precondition(resolvedDefault.path == "Attachments/" + defaultFile)
        let sig1 = try LAABrainVaultIO.attachmentSignature(root: root, currentPath: "Sub/Note.md", target: defaultFile)
        let sig2 = try LAABrainVaultIO.attachmentSignature(root: root, currentPath: "Sub/Note.md", target: defaultFile)
        precondition(!sig1.isEmpty && sig1 == sig2)

        // Container vault (`LAA/` holding `Brain/` and `HQ/`) keeps Brain attachments inside `Brain/Attachments/`.
        let containerRoot = sandbox.appendingPathComponent("LAA", isDirectory: true)
        try fm.createDirectory(at: containerRoot.appendingPathComponent("Brain/Inbox"), withIntermediateDirectories: true)
        try fm.createDirectory(at: containerRoot.appendingPathComponent("HQ"), withIntermediateDirectories: true)
        let containerFile = try LAABrainLocalVault.writeAttachment(root: containerRoot, notePath: "Brain/Inbox/draft.md", image: image)
        precondition(fm.fileExists(atPath: containerRoot.appendingPathComponent("Brain/Attachments/" + containerFile).path))
        let resolvedContainer = try LAABrainVaultIO.attachment(root: containerRoot, currentPath: "Brain/Inbox/draft.md", target: containerFile)
        precondition(resolvedContainer.path == "Brain/Attachments/" + containerFile)
        try Data(#"{"attachmentFolderPath":"./Media"}"#.utf8).write(to: config)
        let relativeFile = try LAABrainLocalVault.writeAttachment(root: root, notePath: "Sub/Note.md", image: image)
        precondition(fm.fileExists(atPath: root.appendingPathComponent("Sub/Media/" + relativeFile).path))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Escape"), withDestinationURL: sandbox)
        for forbidden in ["../Outside", "Escape", ".obsidian"] {
            try JSONSerialization.data(withJSONObject: ["attachmentFolderPath": forbidden]).write(to: config)
            do {
                _ = try LAABrainLocalVault.writeAttachment(root: root, notePath: "Note.md", image: image)
                preconditionFailure("Unsafe attachment folder: \(forbidden)")
            } catch LAABrainVaultError.invalidPath { }
        }
    }
}
#endif
