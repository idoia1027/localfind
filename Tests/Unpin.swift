import Foundation
@main struct Unpin {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = try SearchIndex(directory:root)
        let p = root.appendingPathComponent("cat.png"), next = root.appendingPathComponent("keep")
        let item = WorkFile(url:p,size:12,date:5)
        let v:[Float] = [1,0]
        try await db.save(p.path,root:root.path,stamp:item.stamp,kind:"image",entries:[Entry(text:"cat",vector:v)],complete:true)
        try await db.save(next.path,root:next.path,stamp:"0",kind:"document",entries:[],complete:true)
        try await db.demoteRemovedFolders(keeping:[next.path])
        let retired = try await db.known(root.path), auto = try await db.known(MacSearch.autoRoot)
        let hits = try await db.search("animal",vector:v,filter:"image")
        let kept = try await db.known(next.path)
        precondition(retired.isEmpty && auto[p.path]?.0 == item.stamp && auto[p.path]?.1 == true && hits.first?.path == p.path && kept.count == 1)
        try await db.discover([item],root:root.path)
        let again = try await db.known(root.path)
        precondition(again[p.path]?.1 == true)
        print("PASS unpin and re-pin preserve completed image embedding and keep unrelated folder")
    }
}
