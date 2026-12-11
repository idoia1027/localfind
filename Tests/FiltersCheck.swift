import Foundation
@main struct Checks {
    static func main() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:tmp) }
        let fixtures = try SearchIndex(directory:tmp)
        let folder = tmp.appendingPathComponent("reports")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for i in 0..<75 {
            let parent = i < 70 ? tmp : folder
            let name = i == 73 ? "LTV.md" : "LTV-\(i).csv"
            let url = parent.appendingPathComponent(name)
            try "LTV".write(to:url,atomically:true,encoding:.utf8)
            if i == 74 { try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:100)],ofItemAtPath:url.path) }
            try await fixtures.save(url.path,root:tmp.path,stamp:"1",kind:"document",entries:[Entry(text:"LTV")],complete:true)
        }
        let criteria = SearchFilters(ext:"csv",days:7,folder:folder.path)
        for term in ["ltv",""] {
            let hits = try await fixtures.search(term,vector:nil,filter:"document",options:criteria)
            precondition(Set(hits.map { $0.url.lastPathComponent }) == Set(["LTV-70.csv","LTV-71.csv","LTV-72.csv"]))
        }
        let none = try await fixtures.search("ltv",vector:nil,filter:"document",options:SearchFilters(ext:"pdf"))
        precondition(none.isEmpty)
        print("PASS combined filters, before cap, browsing without input and empty results")
    }
}
