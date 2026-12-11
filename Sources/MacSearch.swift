import Foundation
import CoreServices

enum MacSearch {
    static let autoRoot = ":personal-files:"
    static let ignored = Set(["node_modules",".git","Pods","DerivedData","Carthage","__pycache__","venv","site-packages"])
    static func localPredicate(_ term: String) -> String {
        // Pass a literal metadata query as one process argument. Escape Spotlight wildcards as well as quotes.
        var value = ""
        for ch in term {
            if ["\\","\"","*","?"].contains(ch) { value += "\\" }
            value.append(ch)
        }
        return "(kMDItemFSName == \"*\(value)*\"cd || kMDItemTextContent == \"*\(value)*\"cd)"
    }

    // mdfind uses Spotlight's existing index of local volumes. Read a bounded candidate set
    // incrementally, and terminate the child promptly when the search changes.
    static func spotlight(_ term: String, kind: String, options:SearchFilters = SearchFilters()) async -> [Hit] {
        let process = Process()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos:.userInitiated).async {
                    let pipe = Pipe()
                    process.executableURL = URL(fileURLWithPath:"/usr/bin/mdfind")
                    let terms = SearchTerms(term), cutoff = options.cutoff
                    var conditions = [term.isEmpty ? "kMDItemFSName == \"*\"" : localPredicate(term)]
                    if !options.ext.isEmpty {
                        conditions.append("kMDItemFSName == \"*.\(options.ext)\"cd")
                    }
                    if let cutoff { conditions.append("kMDItemFSContentChangeDate >= \(cutoff.timeIntervalSinceReferenceDate)") }
                    var args = ["-0"]
                    if !options.folder.isEmpty { args += ["-onlyin",options.folder] }
                    process.arguments = args + [conditions.joined(separator:" && ")]
                    process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
                    var result: [Hit] = []
                    do {
                        try process.run()
                        let file = pipe.fileHandleForReading
                        defer { file.closeFile(); if process.isRunning { process.terminate() }; process.waitUntilExit() }
                        var buffer = Data()
                        let home = FileManager.default.homeDirectoryForCurrentUser.path + "/"
                        var inspected = 0
                        while result.count < 160 && inspected < 2000 {
                            let data = file.availableData
                            if data.isEmpty { break }
                            buffer.append(data)
                            while let end = buffer.firstIndex(of:0) {
                                let path = String(decoding:buffer[..<end],as:UTF8.self)
                                buffer.removeSubrange(...end); inspected += 1
                                let url = URL(fileURLWithPath:path)
                                guard !path.isEmpty else { continue }
                                let type = Media.kind(url)
                                if !kind.isEmpty && kind != type { continue }
                                guard options.includes(url,kind:kind,cutoff:cutoff) else { continue }
                                let personal = path.hasPrefix(home) && !path.hasPrefix(home+"Library/")
                                var snippet = ""
                                var rank = terms.filenameScore(url) ?? 4
                                if term.isEmpty { rank = 2 }
                                else if terms.filenameScore(url) == nil {
                                    if terms.shortToken {
                                        guard let item = MDItemCreateWithURL(nil,url as CFURL),
                                              let body = MDItemCopyAttribute(item,kMDItemTextContent) as? String,
                                              let match = terms.bodyMatch(in:body) else { continue }
                                        snippet = terms.snippet(body,at:match)
                                    } else { snippet = "系统正文索引命中" }
                                }
                                result.append(Hit(path:path,kind:type,page:0,snippet:snippet,score:rank + (personal ? 0.1 : 0),exact:true))
                                if result.count >= 160 || inspected >= 2000 { break }
                            }
                        }
                    } catch { }
                    continuation.resume(returning:result)
                }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
    }
    static func merge(_ local:[Hit], _ system:[Hit]) -> [Hit] {
        var items: [String:Hit] = [:]
        for hit in local { items[hit.path] = hit }
        for hit in system {
            if var existing = items[hit.path] {
                existing.score = max(existing.score,hit.score)
                existing.exact = existing.exact || hit.exact
                if existing.snippet.isEmpty && !hit.snippet.isEmpty { existing.snippet = hit.snippet; existing.page = hit.page }
                items[hit.path] = existing
            } else { items[hit.path] = hit }
        }
        return Array(items.values.sorted {
            $0.score == $1.score ? $0.path.localizedStandardCompare($1.path) == .orderedAscending : $0.score > $1.score
        }.prefix(60))
    }
}
