import Foundation
import SQLite3
import Accelerate

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
struct Entry {
    var text: String
    var page: Int = 0
    var image: Data? = nil
    var vector: [Float]? = nil
}
struct Hit: Identifiable {
    var path: String
    var kind: String
    var page: Int
    var snippet: String
    var score: Double
    var exact: Bool
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}
final class Statement {
    let p: OpaquePointer
    let db: OpaquePointer
    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        var ptr: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &ptr, nil) == SQLITE_OK, let ptr else {
            throw Problem(String(cString: sqlite3_errmsg(db)))
        }
        p = ptr
    }
    deinit { sqlite3_finalize(p) }
    func str(_ i: Int32, _ v: String) { sqlite3_bind_text(p, i, v, -1, transient) }
    func number(_ i: Int32, _ v: Int64) { sqlite3_bind_int64(p,i,v) }
    func value(_ i: Int32) -> String { sqlite3_column_text(p,i).map { String(cString:$0) } ?? "" }
    func step() throws -> Bool {
        let status = sqlite3_step(p)
        if status == SQLITE_ROW { return true }
        if status == SQLITE_DONE { return false }
        throw Problem(String(cString: sqlite3_errmsg(db)))
    }
}
actor SearchIndex {
    private let db: OpaquePointer
    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var ptr: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("content-v1.sqlite").path, &ptr) == SQLITE_OK, let ptr else {
            if let ptr { sqlite3_close(ptr) }
            throw Problem("无法打开本地索引")
        }
        db = ptr
        sqlite3_busy_timeout(ptr, 5000)
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, root TEXT, stamp TEXT, kind TEXT, complete INTEGER);
        CREATE TABLE IF NOT EXISTS parts(path TEXT, page INTEGER, text TEXT, vec BLOB);
        CREATE INDEX IF NOT EXISTS parts_path ON parts(path);
        CREATE INDEX IF NOT EXISTS files_root ON files(root);
        """
        guard sqlite3_exec(ptr, sql, nil,nil,nil) == SQLITE_OK else {
            throw Problem("无法初始化索引")
        }
    }
    deinit { sqlite3_close(db) }
    func known(_ root: String) throws -> [String:(String,Bool)] {
        let s = try Statement(db,"SELECT path,stamp,complete FROM files WHERE root=?")
        s.str(1,root)
        var result: [String:(String,Bool)] = [:]
        while try s.step() { result[s.value(0)] = (s.value(1),sqlite3_column_int(s.p,2) != 0) }
        return result
    }
    func counts() throws -> (Int,Int) {
        let s = try Statement(db,"SELECT COUNT(*),COALESCE(SUM(CASE WHEN complete=0 THEN 1 ELSE 0 END),0) FROM files")
        _ = try s.step()
        return (Int(sqlite3_column_int64(s.p,0)),Int(sqlite3_column_int64(s.p,1)))
    }
    private func transaction(_ work: () throws -> Void) throws {
        _ = try Statement(db,"BEGIN IMMEDIATE").step()
        do {
            try work()
            _ = try Statement(db,"COMMIT").step()
        } catch {
            sqlite3_exec(db,"ROLLBACK",nil,nil,nil)
            throw error
        }
    }
    func demoteRemovedFolders(keeping pins: Set<String>) throws {
        let roots = try Statement(db,"SELECT DISTINCT root FROM files WHERE root <> ?")
        roots.str(1,MacSearch.autoRoot)
        var removed: [String] = []
        while try roots.step() {
            let root = roots.value(0)
            if !pins.contains(root) { removed.append(root) }
        }
        guard !removed.isEmpty else { return }
        try transaction {
            let update = try Statement(db,"UPDATE files SET root=? WHERE root=?")
            for root in removed {
                sqlite3_reset(update.p); update.str(1,MacSearch.autoRoot); update.str(2,root); _ = try update.step()
            }
        }
    }
    // Save filenames during discovery so searches already work while Gemma is building vectors.
    func discover(_ items: [WorkFile], root: String) throws {
        try transaction {
            let s = try Statement(db,"INSERT INTO files VALUES(?,?,?,?,?) ON CONFLICT(path) DO UPDATE SET root=excluded.root, kind=excluded.kind WHERE files.root <> excluded.root OR files.kind <> excluded.kind")
            for item in items {
                sqlite3_reset(s.p)
                let kind = Media.kind(item.url)
                s.str(1,item.url.path); s.str(2,root); s.str(3,kind == "file" ? item.stamp : ""); s.str(4,kind)
                s.number(5,kind == "file" ? 1 : 0); _ = try s.step()
            }
        }
    }
    func delete(_ paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try transaction {
            for sql in ["DELETE FROM parts WHERE path=?","DELETE FROM files WHERE path=?"] {
                let s = try Statement(db,sql)
                for path in paths { sqlite3_reset(s.p); s.str(1,path); _ = try s.step() }
            }
        }
    }
    func save(_ path: String, root: String, stamp: String, kind: String, entries: [Entry], complete: Bool) throws {
        try transaction {
            let f = try Statement(db,"INSERT OR REPLACE INTO files VALUES(?,?,?,?,?)")
            f.str(1,path); f.str(2,root); f.str(3,stamp); f.str(4,kind); f.number(5,complete ? 1 : 0)
            _ = try f.step()
            let d = try Statement(db,"DELETE FROM parts WHERE path=?")
            d.str(1,path); _ = try d.step()
            let s = try Statement(db,"INSERT INTO parts VALUES(?,?,?,?)")
            for entry in entries {
                sqlite3_reset(s.p); sqlite3_clear_bindings(s.p)
                s.str(1,path); s.number(2,Int64(entry.page)); s.str(3,entry.text)
                if let v = entry.vector { _ = v.withUnsafeBytes { sqlite3_bind_blob(s.p,4,$0.baseAddress,Int32($0.count),transient) } }
                _ = try s.step()
            }
        }
    }
    func filenameHits(_ terms:SearchTerms, filter:String, options:SearchFilters) throws -> [Hit] {
        var (clauses,args) = options.pathConditions()
        // SQLite LIKE handles ASCII case and literal Han characters; let Foundation
        // handle other scripts and canonical equivalence without a lossy prefilter.
        let useLike = terms.text.unicodeScalars.allSatisfy { $0.isASCII || (0x4E00...0x9FFF).contains($0.value) }
        if !terms.text.isEmpty && useLike {
            clauses.append("files.path LIKE ? ESCAPE '\\'"); args.append(terms.sqlSubstring)
        }
        let predicate = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator:" AND ")
        let s = try Statement(db,"SELECT path FROM files" + predicate + " ORDER BY path")
        for (i,arg) in args.enumerated() { s.str(Int32(i+1),arg) }
        let cutoff = options.cutoff
        var hits:[Hit] = []
        while try s.step() {
            try Task.checkCancellation()
            let path = s.value(0), url = URL(fileURLWithPath:path)
            guard let score = terms.text.isEmpty ? 2.0 : terms.filenameScore(url),
                  options.includes(url,kind:filter,cutoff:cutoff) else { continue }
            hits.append(Hit(path:path,kind:Media.kind(url),page:0,snippet:"",score:score,exact:true))
            if terms.text.isEmpty && hits.count == 60 { break }
        }
        return MacSearch.merge(hits,[])
    }

    func partHits(_ terms:SearchTerms, vector:[Float]?, filter:String, options:SearchFilters) throws -> [Hit] {
        var (clauses,args) = options.pathConditions()
        if !filter.isEmpty { clauses.append("files.kind=?"); args.append(filter) }
        if vector != nil { clauses.append("parts.vec IS NOT NULL") }
        else if terms.shortToken { clauses.append("parts.text LIKE ?"); args.append(terms.sqlSubstring) }
        let predicate = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator:" AND ")
        let column = vector == nil ? "NULL" : "parts.vec"
        let s = try Statement(db,"SELECT parts.path,kind,page,text," + column + " FROM parts CROSS JOIN files ON files.path=parts.path" + predicate)
        for (i,arg) in args.enumerated() { s.str(Int32(i+1),arg) }
        var best:[String:Hit] = [:]
        let cutoff = options.cutoff
        while try s.step() {
            try Task.checkCancellation()
            var score = 5.0
            if let v = vector {
                guard !v.isEmpty, sqlite3_column_bytes(s.p,4) == v.count*4, let bytes = sqlite3_column_blob(s.p,4) else { continue }
                var affinity:Float = 0
                v.withUnsafeBufferPointer { q in
                    vDSP_dotpr(q.baseAddress!,1,bytes.assumingMemoryBound(to:Float.self),1,&affinity,vDSP_Length(v.count))
                }
                guard affinity > 0 else { continue }
                score = Double(affinity)
            }
            let body = s.value(3)
            let match = vector == nil ? terms.bodyMatch(in:body) : nil
            guard vector != nil || match != nil else { continue }
            let path = s.value(0)
            if let old = best[path], old.score >= score { continue }
            guard options.includes(URL(fileURLWithPath:path),kind:filter,cutoff:cutoff) else { continue }
            let snippet = match.map { terms.snippet(body,at:$0) } ?? String(body.prefix(150))
            best[path] = Hit(path:path,kind:s.value(1),page:Int(sqlite3_column_int(s.p,2)),snippet:snippet,score:score,exact:match != nil)
        }
        return MacSearch.merge(Array(best.values),[])
    }

    func search(_ query:String, vector:[Float]?, filter:String, options:SearchFilters = SearchFilters()) throws -> [Hit] {
        let terms = SearchTerms(query)
        let names = try filenameHits(terms,filter:filter,options:options)
        guard !query.isEmpty else { return names }
        let literal = try partHits(terms,vector:nil,filter:filter,options:options)
        let exact = MacSearch.merge(names,literal)
        guard let vector else { return exact }
        return MacSearch.merge(exact,try partHits(terms,vector:vector,filter:filter,options:options))
    }
}
