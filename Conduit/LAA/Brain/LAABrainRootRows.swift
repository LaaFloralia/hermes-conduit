#if LAA_BUILD
import Foundation

/// A presentation projection, rebuilt on listing or pin changes, never at render time.
struct LAABrainRootRows {
    let pinnedFolders: [String]
    let pinnedFiles: [LAABrainFile]
    let recent: LAABrainFile?
    let hasConflicts: Bool

    func pinnedFolderRoute(for path: String) -> LAABrainRoute? {
        pinnedFolders.contains(path) ? .folder(path) : nil
    }

    init(files: [LAABrainFile] = [], folders: [String] = [], pins: Set<String> = []) {
        pinnedFolders = folders.filter { pins.contains($0 + "/") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var pinned: [(file: LAABrainFile, date: Date)] = []
        var latest: (file: LAABrainFile, date: Date)?
        var conflicts = false
        let iso = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        for file in files {
            let conflict = file.conflictOriginalPath != nil
            conflicts = conflicts || conflict
            let isPinned = pins.contains(file.path)
            guard !conflict || isPinned else { continue }
            let date = (try? fractional.parse(file.modifiedAt)) ?? (try? iso.parse(file.modifiedAt)) ?? .distantPast
            if isPinned { pinned.append((file, date)) }
            if !conflict {
                if let existing = latest {
                    if existing.date < date || (existing.date == date && file.path < existing.file.path) { latest = (file, date) }
                } else { latest = (file, date) }
            }
        }
        pinnedFiles = pinned.sorted { left, right in
            left.date == right.date ? left.file.path < right.file.path : left.date > right.date
        }.map(\.file)
        recent = latest?.file
        hasConflicts = conflicts
    }
}
#endif
