import Foundation
@main struct DatesSmoke {
    static func main() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let file = root.appendingPathComponent("draft.txt"), moved = root.appendingPathComponent("moved.txt")
        let suite = "dates-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        try Data("test".utf8).write(to:file)
        let changed = Date(timeIntervalSince1970:1_700_000_000), opened = Date()
        try fm.setAttributes([.modificationDate:changed],ofItemAtPath:file.path)
        precondition(FileDates.read(file,defaults:defaults).modified == changed)
        FileDates.recordOpen(file,at:opened,defaults:defaults)
        precondition(abs(FileDates.read(file,defaults:defaults).opened!.timeIntervalSince(opened))<1)
        try fm.moveItem(at:file,to:moved)
        precondition(abs(FileDates.read(moved,defaults:defaults).opened!.timeIntervalSince(opened))<1)
        precondition(FileDates.read(file,defaults:defaults).opened == nil)
        try Data().write(to:file)
        precondition(FileDates.read(file,defaults:defaults).opened == nil)
        print("PASS modification time, open history, rename, missing file and replacement")
    }
}
