#if LAA_BUILD
import Darwin
import Foundation

/// Creates only new items in the selected vault; never follows a symlink or
/// replaces an existing name. The caller keeps the security scope open.
enum LAABrainFolderStore {
    enum Kind { case note, folder }
    enum Failure: Error { case invalidName, invalidFolder, invalidText, tooLarge, exists, uncertain, coordination, unavailable }
    private static let excludedDirectories: Set<String> = [".obsidian", ".git", ".trash", ".stfolder", ".stversions", ".laa-tmp"]

    static func validatedParts(_ path: String, allowEmpty: Bool = false) throws -> [String] {
        guard path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.contains("\\"), !path.contains(":") else { throw Failure.invalidFolder }
        if path.isEmpty {
            guard allowEmpty else { throw Failure.invalidFolder }
            return []
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty,
              parts.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && !excludedDirectories.contains($0)
              }) else { throw Failure.invalidFolder }
        return parts
    }

    static func itemName(_ input: String, kind: Kind) throws -> String {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains(".sync-conflict-") else { throw Failure.invalidName }
        if case .note = kind, !name.lowercased().hasSuffix(".md") { name += ".md" }
        guard name.utf8.count <= 240 else { throw Failure.invalidName }
        return name
    }

    static func ensureDirectory(root: URL, path: String) throws {
        let parts = try validatedParts(path)
        var current = ""
        for part in parts {
            do { _ = try create(root: root, parent: current, name: part, kind: .folder) }
            catch Failure.exists { }
            current = current.isEmpty ? part : current + "/" + part
        }
    }

    /// A failure after creation can be ambiguous. Do not delete the item:
    /// another writer may already have modified it.
    static func create(root: URL, parent: String, name input: String, kind: Kind, body: Data = Data(),
                       journal: LAABrainSaveJournal = LAABrainSaveJournal(), forceFallback: Bool = false,
                       fixtureBeforeRename: (() throws -> Void)? = nil) throws -> String {
        let name = try itemName(input, kind: kind)
        let parts = try validatedParts(parent, allowEmpty: true)
        guard body.count <= 32 * 1024 * 1024 else { throw Failure.tooLarge }
        guard String(data: body, encoding: .utf8) != nil else { throw Failure.invalidText }
        let relative = (parts + [name]).joined(separator: "/")
        let directory = parts.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        // Check before coordinating the parent, to avoid nested coordination.
        let fallbackAllowed: Bool
        switch kind {
        case .note: fallbackAllowed = LAABrainSaveCoordinator.ensureFallbackIgnored(root: root)
        case .folder: fallbackAllowed = false
        }
        var result: Result<String, Error> = .failure(Failure.coordination)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: directory, options: .forMerging, error: &coordinationError) { coordinated in
            result = Result {
                guard coordinated.standardizedFileURL == directory.standardizedFileURL else { throw Failure.invalidFolder }
                var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard fd >= 0 else { throw Failure.invalidFolder }
                defer { close(fd) }
                for part in parts {
                    let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard next >= 0 else { throw Failure.invalidFolder }
                    close(fd); fd = next
                }
                switch kind {
                case .folder:
                    try verifyParent(root: root, parts: parts, expected: fd)
                    guard mkdirat(fd, name, 0o755) == 0 else {
                        if errno == EEXIST { throw Failure.exists }
                        throw Failure.invalidFolder
                    }
                case .note:
                    var existing = stat()
                    if fstatat(fd, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 { throw Failure.exists }
                    guard errno == ENOENT else { throw Failure.invalidFolder }
                    // Record the complete draft before making any vault file visible.
                    do { _ = try journal.record(vault: LAABrainSaveJournal.vaultID(root), path: relative, kind: .draft, bytes: body) }
                    catch { throw Failure.unavailable }
                    let privateDirectory = journal.directory.appendingPathComponent("staging", isDirectory: true)
                    let privateFD = open(privateDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard privateFD >= 0 else { throw Failure.unavailable }
                    defer { close(privateFD) }
                    let privateName = UUID().uuidString + ".recovery"
                    try writeStage(directory: privateFD, name: privateName, body: body)
                    defer { _ = unlinkat(privateFD, privateName, 0) }
                    #if DEBUG
                    try fixtureBeforeRename?()
                    #endif
                    try verifyParent(root: root, parts: parts, expected: fd)
                    let code: Int32
                    if forceFallback { code = EXDEV }
                    else { code = renameatx_np(privateFD, privateName, fd, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno }
                    if code == EEXIST { throw Failure.exists }
                    if code == 0 {
                        guard fsync(privateFD) == 0 else { throw Failure.uncertain }
                    } else {
                        guard [EXDEV, ENOTSUP, EINVAL, EPERM, EACCES, ENOSYS].contains(code),
                              fallbackAllowed, LAABrainSaveCoordinator.isFallbackIgnored(root: root) else { throw Failure.unavailable }
                        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                        guard rootFD >= 0 else { throw Failure.invalidFolder }
                        defer { close(rootFD) }
                        if mkdirat(rootFD, ".laa-tmp", 0o700) != 0 && errno != EEXIST { throw Failure.unavailable }
                        let tempFD = openat(rootFD, ".laa-tmp", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                        guard tempFD >= 0 else { throw Failure.unavailable }
                        defer { close(tempFD) }
                        let tempName = UUID().uuidString + ".tmp"
                        try writeStage(directory: tempFD, name: tempName, body: body)
                        defer { _ = unlinkat(tempFD, tempName, 0) }
                        guard LAABrainSaveCoordinator.isFallbackIgnored(root: root) else { throw Failure.unavailable }
                        try verifyParent(root: root, parts: parts, expected: fd)
                        if renameatx_np(tempFD, tempName, fd, name, UInt32(RENAME_EXCL)) != 0 {
                            if errno == EEXIST { throw Failure.exists }
                            throw Failure.unavailable
                        }
                        guard fsync(tempFD) == 0 else { throw Failure.uncertain }
                    }
                }
                guard fsync(fd) == 0 else { throw Failure.uncertain }
                return relative
            }
        }
        if coordinationError != nil {
            if case .success = result { throw Failure.uncertain }
            throw Failure.coordination
        }
        return try result.get()
    }

    static func renameFolder(root: URL, path: String, newName input: String) throws -> String {
        let parts = try validatedParts(path)
        let newName = try itemName(input, kind: .folder)
        let oldName = parts[parts.count - 1]
        let parentParts = Array(parts.dropLast())
        let destination = (parentParts + [newName]).joined(separator: "/")
        if oldName == newName { return path }

        let sourceURL = parts.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
        let targetURL = (parentParts + [newName]).reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }

        var result: Result<String, Error> = .failure(Failure.coordination)
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: sourceURL, options: .forMoving,
                               writingItemAt: targetURL, options: .forReplacing, error: &coordinationError) { a, b in
            result = Result {
                guard a.standardizedFileURL == sourceURL.standardizedFileURL,
                      b.standardizedFileURL == targetURL.standardizedFileURL else { throw Failure.invalidFolder }
                let parentFD = try openParentFD(root: root, parts: parentParts)
                defer { close(parentFD) }
                try verifyParent(root: root, parts: parentParts, expected: parentFD)

                var sourceStat = stat()
                guard fstatat(parentFD, oldName, &sourceStat, AT_SYMLINK_NOFOLLOW) == 0,
                      (sourceStat.st_mode & S_IFMT) == S_IFDIR else { throw Failure.invalidFolder }

                var destStat = stat()
                if fstatat(parentFD, newName, &destStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    if destStat.st_dev == sourceStat.st_dev && destStat.st_ino == sourceStat.st_ino {
                        guard renameat(parentFD, oldName, parentFD, newName) == 0 else { throw Failure.unavailable }
                    } else {
                        throw Failure.exists
                    }
                } else {
                    guard errno == ENOENT else { throw Failure.invalidFolder }
                    if renameatx_np(parentFD, oldName, parentFD, newName, UInt32(RENAME_EXCL)) != 0 {
                        if errno == EEXIST { throw Failure.exists }
                        throw Failure.unavailable
                    }
                }
                coordinator.item(at: sourceURL, didMoveTo: targetURL)
                guard fsync(parentFD) == 0 else { throw Failure.uncertain }
                return destination
            }
        }
        if coordinationError != nil {
            if case .success = result { throw Failure.uncertain }
            throw Failure.coordination
        }
        return try result.get()
    }

    static func trashFolder(root: URL, path: String) throws -> String {
        let parts = try validatedParts(path)
        return try moveToTrash(root: root, parts: parts, expectedType: S_IFDIR)
    }

    static func renameNote(root: URL, path: String, newName input: String,
                           journal: LAABrainSaveJournal = LAABrainSaveJournal()) throws -> String {
        let parts = try validatedParts(path)
        let oldName = parts[parts.count - 1]
        guard URL(fileURLWithPath: oldName).pathExtension.lowercased() == "md" else { throw Failure.invalidFolder }
        let newName = try itemName(input, kind: .note)
        let parentParts = Array(parts.dropLast())
        let destination = (parentParts + [newName]).joined(separator: "/")
        if oldName == newName { return path }

        if !LAABrainSaveCoordinator.isConflictCopy(path) {
            let coordinator = LAABrainSaveCoordinator(journal: journal)
            let snapshot = try coordinator.begin(root: root, path: path)
            return try coordinator.relocate(root: root, snapshot: snapshot, destination: destination, toTrash: false)
        }
        return try renameRegularFile(root: root, parts: parts, newName: newName, destination: destination)
    }

    static func trashNote(root: URL, path: String,
                          journal: LAABrainSaveJournal = LAABrainSaveJournal()) throws -> String {
        let parts = try validatedParts(path)
        let fileName = parts[parts.count - 1]
        guard URL(fileURLWithPath: fileName).pathExtension.lowercased() == "md" else { throw Failure.invalidFolder }
        let destination = ".trash/" + UUID().uuidString + "-" + fileName

        if !LAABrainSaveCoordinator.isConflictCopy(path) {
            do {
                let coordinator = LAABrainSaveCoordinator(journal: journal)
                let snapshot = try coordinator.begin(root: root, path: path)
                return try coordinator.relocate(root: root, snapshot: snapshot, destination: destination, toTrash: true)
            } catch LAABrainSaveCoordinator.SaveError.invalidText,
                    LAABrainSaveCoordinator.SaveError.tooLarge,
                    LAABrainSaveCoordinator.SaveError.conflictCopy {
                // Fall back to direct verified .trash move for unreadable/oversized/conflict notes.
            }
        }
        return try moveToTrash(root: root, parts: parts, expectedType: S_IFREG)
    }

    private static func renameRegularFile(root: URL, parts: [String], newName: String, destination: String) throws -> String {
        let oldName = parts[parts.count - 1]
        let parentParts = Array(parts.dropLast())
        let sourceURL = parts.reduce(root) { $0.appendingPathComponent($1) }
        let targetURL = (parentParts + [newName]).reduce(root) { $0.appendingPathComponent($1) }
        var result: Result<String, Error> = .failure(Failure.coordination)
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: sourceURL, options: .forMoving,
                               writingItemAt: targetURL, options: .forReplacing, error: &coordinationError) { a, b in
            result = Result {
                guard a.standardizedFileURL == sourceURL.standardizedFileURL,
                      b.standardizedFileURL == targetURL.standardizedFileURL else { throw Failure.invalidFolder }
                let parentFD = try openParentFD(root: root, parts: parentParts)
                defer { close(parentFD) }
                try verifyParent(root: root, parts: parentParts, expected: parentFD)
                var sourceStat = stat()
                guard fstatat(parentFD, oldName, &sourceStat, AT_SYMLINK_NOFOLLOW) == 0,
                      (sourceStat.st_mode & S_IFMT) == S_IFREG else { throw Failure.invalidFolder }
                var destStat = stat()
                if fstatat(parentFD, newName, &destStat, AT_SYMLINK_NOFOLLOW) == 0 {
                    if destStat.st_dev == sourceStat.st_dev && destStat.st_ino == sourceStat.st_ino {
                        guard renameat(parentFD, oldName, parentFD, newName) == 0 else { throw Failure.unavailable }
                    } else {
                        throw Failure.exists
                    }
                } else {
                    guard errno == ENOENT else { throw Failure.invalidFolder }
                    if renameatx_np(parentFD, oldName, parentFD, newName, UInt32(RENAME_EXCL)) != 0 {
                        if errno == EEXIST { throw Failure.exists }
                        throw Failure.unavailable
                    }
                }
                coordinator.item(at: sourceURL, didMoveTo: targetURL)
                guard fsync(parentFD) == 0 else { throw Failure.uncertain }
                return destination
            }
        }
        if coordinationError != nil {
            if case .success = result { throw Failure.uncertain }
            throw Failure.coordination
        }
        return try result.get()
    }

    private static func moveToTrash(root: URL, parts: [String], expectedType: mode_t) throws -> String {
        let itemName = parts[parts.count - 1]
        let parentParts = Array(parts.dropLast())
        let trashItemName = UUID().uuidString + "-" + itemName
        let destination = ".trash/" + trashItemName

        let preflightRootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard preflightRootFD >= 0 else { throw Failure.invalidFolder }
        let trashCreated = mkdirat(preflightRootFD, ".trash", 0o700) == 0 || errno == EEXIST
        close(preflightRootFD)
        guard trashCreated else { throw Failure.unavailable }

        let sourceURL = parts.reduce(root) { $0.appendingPathComponent($1, isDirectory: expectedType == S_IFDIR) }
        let targetURL = root.appendingPathComponent(".trash", isDirectory: true)
            .appendingPathComponent(trashItemName, isDirectory: expectedType == S_IFDIR)

        var result: Result<String, Error> = .failure(Failure.coordination)
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: sourceURL, options: .forMoving,
                               writingItemAt: targetURL, options: .forReplacing, error: &coordinationError) { a, b in
            result = Result {
                guard a.standardizedFileURL == sourceURL.standardizedFileURL,
                      b.standardizedFileURL == targetURL.standardizedFileURL else { throw Failure.invalidFolder }
                let parentFD = try openParentFD(root: root, parts: parentParts)
                defer { close(parentFD) }
                try verifyParent(root: root, parts: parentParts, expected: parentFD)

                let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard rootFD >= 0 else { throw Failure.invalidFolder }
                defer { close(rootFD) }
                let trashFD = openat(rootFD, ".trash", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard trashFD >= 0 else { throw Failure.unavailable }
                defer { close(trashFD) }

                var sourceStat = stat()
                guard fstatat(parentFD, itemName, &sourceStat, AT_SYMLINK_NOFOLLOW) == 0,
                      (sourceStat.st_mode & S_IFMT) == expectedType else { throw Failure.invalidFolder }

                if renameatx_np(parentFD, itemName, trashFD, trashItemName, UInt32(RENAME_EXCL)) != 0 {
                    if errno == EEXIST { throw Failure.exists }
                    throw Failure.unavailable
                }
                coordinator.item(at: sourceURL, didMoveTo: targetURL)
                guard fsync(parentFD) == 0, fsync(trashFD) == 0 else { throw Failure.uncertain }
                return destination
            }
        }
        if coordinationError != nil {
            if case .success = result { throw Failure.uncertain }
            throw Failure.coordination
        }
        return try result.get()
    }

    private static func openParentFD(root: URL, parts: [String]) throws -> Int32 {
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.invalidFolder }
        for part in parts {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { close(fd); throw Failure.invalidFolder }
            close(fd)
            fd = next
        }
        return fd
    }

    private static func verifyParent(root: URL, parts: [String], expected: Int32) throws {
        var original = stat()
        guard fstat(expected, &original) == 0 else { throw Failure.invalidFolder }
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.invalidFolder }
        defer { close(fd) }
        for part in parts {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw Failure.invalidFolder }
            close(fd); fd = next
        }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_dev == original.st_dev, current.st_ino == original.st_ino else {
            throw Failure.invalidFolder
        }
    }

    private static func writeStage(directory: Int32, name: String, body: Data) throws {
        let fd = openat(directory, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: body)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            _ = unlinkat(directory, name, 0)
            throw Failure.unavailable
        }
    }
}
#endif
