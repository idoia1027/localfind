import AppKit
import SwiftUI

struct WorkFile {
    let url: URL
    let size: Int
    let date: TimeInterval
    var stamp: String { "\(size)@\(date)" }
}
struct Listing { var files: [WorkFile] = []; var incomplete = false }
enum Scan {
    static func files(_ root: String, pins: [String], db: SearchIndex) async throws -> Listing {
        var result = Listing()
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let auto = root == MacSearch.autoRoot
        var dirs = [auto ? home : URL(fileURLWithPath:root)]
        if auto {
            dirs += ["Library/CloudStorage","Library/Mobile Documents/com~apple~CloudDocs"].map { home.appendingPathComponent($0) }.filter { fm.fileExists(atPath:$0.path) }
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey,.contentModificationDateKey,.fileSizeKey,.isPackageKey]
        let pinPaths = Set(pins)
        var index = 0, batch: [WorkFile] = []
        while index < dirs.count {
            try Task.checkCancellation()
            let dir = dirs[index]; index += 1
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles])
            } catch { result.incomplete = true; continue }
            for url in children {
                try Task.checkCancellation()
                guard let attrs = try? url.resourceValues(forKeys:keys), attrs.isSymbolicLink != true else { continue }
                if attrs.isDirectory == true {
                    if attrs.isPackage == true { continue }
                    if auto && (pinPaths.contains(url.path) || MacSearch.ignored.contains(url.lastPathComponent) ||
                        (dir.path == home.path && ["Library","Applications"].contains(url.lastPathComponent))) { continue }
                    dirs.append(url); continue
                }
                guard attrs.isRegularFile == true else { continue }
                let item = WorkFile(url:url,size:attrs.fileSize ?? 0,date:attrs.contentModificationDate?.timeIntervalSince1970 ?? 0)
                batch.append(item)
                result.files.append(item)
                if batch.count >= 256 { try await db.discover(batch,root:root); batch.removeAll(keepingCapacity:true) }
            }
        }
        if !batch.isEmpty { try await db.discover(batch,root:root) }
        return result
    }
    static func downloaded(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path,&info) == 0 && (info.st_flags & UInt32(SF_DATALESS)) == 0
    }
}

@MainActor final class Model: ObservableObject {
    @Published var paused = UserDefaults.standard.bool(forKey:"autoIndexPaused")
    @Published var folders: [String]
    @Published var query = ""
    @Published var filter = ""
    @Published var options = SearchFilters()
    @Published var hits: [Hit] = []
    @Published var searching = false
    @Published var busy = false
    @Published var count = 0
    @Published var pending = 0
    @Published var progress = ""
    @Published var issue = ""
    @Published var semanticNote = ""
    @Published var modelReady = false
    @Published var datesRevision = 0
    @Published var focus = 0
    @Published var hotKeyAvailable = true
    @Published var finishedQuery = ""
    private let db: SearchIndex?
    private let client = Ollama()
    private var searchTask: Task<Void,Never>?
    private var scanTask: Task<Void,Never>?
    private var restartAfterFolderChange = false
    private var spotTask: Task<Void,Never>?
    private var systemHits: [Hit] = []
    private var localHits: [Hit] = []
    private var queryCache: (String,[Float])?
    private var lastScan = Date.distantPast
    private var lastQueryRefresh = Date.distantPast
    private var hasStarted = false
    init() {
        folders = UserDefaults.standard.stringArray(forKey:"searchFolders") ?? []
        do {
            let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            db = try SearchIndex(directory:base.appendingPathComponent("LocalFind"))
        } catch { db = nil; issue = error.localizedDescription }
    }
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { await updateCount(); modelReady = await client.ready(); if !paused { refresh() } }
    }
    func activated() {
        datesRevision += 1
        focus += 1
        if hasStarted, Date().timeIntervalSince(lastScan)>120, !busy, !paused { refresh() }
    }
    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = "添加到搜索"; panel.message = "选择要在这台 Mac 上索引的文件夹"
        if panel.runModal() == .OK { add(panel.urls) }
    }
    func add(_ urls:[URL]) {
        var added = false
        for url in urls {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            if folders.contains(path) { continue }
            if folders.contains(where:{path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/")}) {
                issue = "所选文件夹与已有范围重叠。请移除重叠目录后再添加。"; continue
            }
            if path == "/" { issue = "请选择要搜索的资料文件夹。"; continue }
            folders.append(path); added = true
        }
        if added { foldersChanged() }
    }
    func remove(_ path:String) {
        guard folders.contains(path) else { return }
        folders.removeAll { $0 == path }
        foldersChanged()
    }
    private func foldersChanged() {
        UserDefaults.standard.set(folders,forKey:"searchFolders")
        guard !paused else { return }
        if busy {
            restartAfterFolderChange = true
            scanTask?.cancel()
        } else {
            refresh()
        }
    }
    func launchOllama() async {
        let ws = NSWorkspace.shared
        let url = ws.urlForApplication(withBundleIdentifier:"com.electron.ollama") ??
            ws.urlForApplication(withBundleIdentifier:"com.ollama.ollama") ?? URL(fileURLWithPath:"/Applications/Ollama.app")
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        _ = try? await ws.openApplication(at:url,configuration:cfg)
    }
    func updateCount() async {
        if let db, let counts = try? await db.counts() { count = counts.0; pending = counts.1 }
    }
    func refresh() {
        guard let db, !busy else { return }
        paused = false; UserDefaults.standard.set(false,forKey:"autoIndexPaused")
        busy = true; issue = ""; progress = "正在检查文件…"; lastScan = Date()
        let pins = folders
        let roots = pins + [MacSearch.autoRoot]
        scanTask = Task {
            var ready = await client.ready()
            if !ready && !Task.isCancelled {
                await launchOllama()
                for _ in 0..<8 {
                    if Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds:450_000_000)
                    if await client.ready() { ready = true; break }
                }
            }
            modelReady = ready
            var errors = 0, firstError = "", retryModel = ready
            func note(_ text:String) { errors += 1; if firstError.isEmpty { firstError = text } }
            do { try await db.demoteRemovedFolders(keeping:Set(pins)) }
            catch { note(error.localizedDescription) }
            for root in roots {
                do {
                    progress = root == MacSearch.autoRoot ? "正在发现个人文件…" : "正在检查优先文件夹…"
                    let listing = try await Scan.files(root,pins:pins,db:db)
                    try Task.checkCancellation()
                    let known = try await db.known(root)
                    if !listing.incomplete {
                        try await db.delete(Set(known.keys).subtracting(listing.files.map{$0.url.path}))
                    } else { note("部分目录无法读取") }
                    let changed = listing.files.filter{item in
                        guard Media.kind(item.url) != "file" else { return false }
                        guard let (stamp,done) = known[item.url.path] else { return true }
                        return stamp != item.stamp || (!done && ready)
                    }
                    let ordered = changed.sorted { $0.date > $1.date }
                    await updateCount(); if !query.isEmpty { runSearch(immediate:true) }
                    for (offset,item) in ordered.enumerated() {
                        try Task.checkCancellation()
                        progress = "\(offset + 1)/\(changed.count)　\(item.url.lastPathComponent)"
                        // Never trigger a cloud download to populate the background index.
                        guard Scan.downloaded(item.url) else { continue }
                        var complete = true, entries: [Entry] = []
                        do {
                            entries = try await Task.detached(priority:.utility){try Media.extract(item.url,size:item.size)}.value
                            try Task.checkCancellation()
                            if !entries.isEmpty {
                                complete = false
                                if retryModel {
                                    for start in stride(from:0,to:entries.count,by:8) {
                                        try Task.checkCancellation()
                                        let end = min(start+8,entries.count)
                                        let items = entries[start..<end].map { part in
                                            if let data = part.image { return EmbedItem(image:data) }
                                            return EmbedItem("title: " + item.url.deletingPathExtension().lastPathComponent + " | text: " + part.text)
                                        }
                                        let vectors = try await client.embed(items)
                                        for (i,v) in vectors.enumerated() { entries[start+i].vector = v }
                                    }
                                    complete = true
                                }
                            }
                        } catch {
                            try Task.checkCancellation()
                            note(item.url.lastPathComponent + "：" + error.localizedDescription)
                            complete = false
                            if let e = error as? URLError, [.cannotConnectToHost,.networkConnectionLost,.notConnectedToInternet].contains(e.code) {
                                retryModel = false; modelReady = false
                            }
                        }
                        try Task.checkCancellation()
                        try await db.save(item.url.path,root:root,stamp:item.stamp,kind:Media.kind(item.url),entries:entries,complete:complete)
                        if offset % 16 == 0 {
                            await updateCount()
                            if !query.isEmpty && !searching && Date().timeIntervalSince(lastQueryRefresh) > 20 {
                                lastQueryRefresh = Date(); runSearch(immediate:true)
                            }
                        }
                        if root == MacSearch.autoRoot { try await Task.sleep(nanoseconds:80_000_000) }
                    }
                } catch is CancellationError { break }
                catch { note(error.localizedDescription) }
            }
            if errors > 0 { issue = "\(errors) 项未完整处理 · " + firstError }
            else if !ready && !Task.isCancelled { issue = "Ollama 尚未就绪。文件名和正文仍可搜索，点刷新可补齐语义索引。" }
            progress = ""; busy = false
            if restartAfterFolderChange && !paused {
                restartAfterFolderChange = false
                refresh()
                return
            }
            await updateCount(); runSearch(immediate:true)
        }
    }
    func stop() {
        restartAfterFolderChange = false
        paused = true; UserDefaults.standard.set(true,forKey:"autoIndexPaused"); scanTask?.cancel()
    }
    func runSearch(immediate:Bool = false, reset:Bool = false) {
        searchTask?.cancel(); spotTask?.cancel()
        systemHits = []; localHits = []
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines), type = filter
        let criteria = options, terms = SearchTerms(term)
        if reset || finishedQuery != term { hits = []; finishedQuery = "" }
        semanticNote = ""
        guard !term.isEmpty || criteria.active else { hits = []; searching = false; return }
        spotTask = Task {
            if !immediate { try? await Task.sleep(nanoseconds:180_000_000) }
            guard !Task.isCancelled else { return }
            let found = await MacSearch.spotlight(term,kind:type,options:criteria)
            guard !Task.isCancelled else { return }
            systemHits = found; hits = MacSearch.merge(localHits,systemHits)
        }
        guard let db else { searching = false; return }
        searching = true
        searchTask = Task {
            do {
                if !immediate { try await Task.sleep(nanoseconds:110_000_000) }
                let names = try await db.filenameHits(terms,filter:type,options:criteria)
                try Task.checkCancellation(); localHits = names; hits = MacSearch.merge(names,systemHits)
                if !term.isEmpty {
                    let body = try await db.partHits(terms,vector:nil,filter:type,options:criteria)
                    try Task.checkCancellation(); localHits = MacSearch.merge(names,body); hits = MacSearch.merge(localHits,systemHits)
                }
                let wantsSemantic = !term.isEmpty && (!terms.shortToken || type == "image" || Media.photos.contains(criteria.ext))
                if count > 0 && wantsSemantic {
                    var qv: [Float]?
                    if let cache = queryCache, cache.0 == term { qv = cache.1 }
                    else if await client.ready() {
                        qv = try await client.embed([EmbedItem(term)]).first
                        try Task.checkCancellation()
                        if let qv { queryCache = (term,qv) }
                        modelReady = true
                    } else { modelReady = false; semanticNote = "Ollama 未连接 · 当前显示关键词结果" }
                    if let qv {
                        let ranked = try await db.partHits(terms,vector:qv,filter:type,options:criteria)
                        try Task.checkCancellation(); localHits = MacSearch.merge(localHits,ranked); hits = MacSearch.merge(localHits,systemHits)
                    }
                }
            } catch {
                if Task.isCancelled { return }
                semanticNote = "语义搜索暂不可用 · " + error.localizedDescription
            }
            if !Task.isCancelled && hits.isEmpty { await spotTask?.value }; if !Task.isCancelled { finishedQuery = term; searching = false }
        }
    }
    func open(_ hit:Hit) {
        if NSWorkspace.shared.open(hit.url) {
            FileDates.recordOpen(hit.url)
            datesRevision += 1
        } else { issue = "无法打开文件，请刷新索引或在 Finder 中检查文件位置。" }
    }
}
