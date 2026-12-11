import SwiftUI
import AppKit
import Carbon.HIToolbox

final class Shortcut {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    func install() -> Bool {
        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _,event,_ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,
                              MemoryLayout<EventHotKeyID>.size,nil,&id)
            guard id.signature == 0x4c464e44 else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps:true)
                NSApp.windows.first(where:{$0.canBecomeMain})?.makeKeyAndOrderFront(nil)
                NotificationCenter.default.post(name:.init("FindFocus"),object:nil)
            }
            return noErr
        },1,&spec,nil,&handler)
        guard status == noErr else { return false }
        return RegisterEventHotKey(UInt32(kVK_Space),UInt32(controlKey | optionKey),
            EventHotKeyID(signature:0x4c464e44,id:1),GetApplicationEventTarget(),0,&ref) == noErr
    }
    deinit { if let ref { UnregisterEventHotKey(ref) }; if let handler { RemoveEventHandler(handler) } }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    let shortcut = Shortcut()
    var registered = false
    func applicationDidFinishLaunching(_ notification:Notification) {
        registered = shortcut.install()
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
@main struct LocalFindApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        Window("拾寻",id:"main") {
            MainView(model:model)
                .frame(minWidth:780,minHeight:500)
                .preferredColorScheme(.light)
                .onAppear { model.start() }
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                    model.hotKeyAvailable = delegate.registered; model.activated()
                }
                .onReceive(NotificationCenter.default.publisher(for:.init("FindFocus"))) { _ in model.focus += 1 }
        }
        .defaultSize(width:980,height:650)
        .commands {
            CommandGroup(after:.textEditing) {
                Button("搜索文件"){ model.focus += 1 }.keyboardShortcut("f")
                Button("添加文件夹…"){ model.addFolder() }.keyboardShortcut("o")
                Button("刷新索引"){ model.refresh() }.keyboardShortcut("r").disabled(model.busy)
            }
        }
    }
}

struct MainView: View {
    @ObservedObject var model: Model
    @FocusState private var focus: Bool
    private let filters = [("","全部文件","square.grid.2x2"),("image","图片","photo"),("document","文档","doc.text")]
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:20) {
                SearchIdentity()
                VStack(spacing:4) {
                    ForEach(filters,id:\.0) { type,label,symbol in
                        Button {
                            model.filter = type
                            if !type.isEmpty && !model.options.ext.isEmpty && Media.kind(URL(fileURLWithPath:"file."+model.options.ext)) != type {
                                model.options.ext = ""
                            } else { model.runSearch(immediate:true,reset:true) }
                        } label:{
                            HStack(spacing:10){
                                Image(systemName:symbol).frame(width:22)
                                Text(label); Spacer()
                            }.padding(.vertical,9).padding(.horizontal,10)
                             .foregroundStyle(model.filter == type ? Color.white : ink)
                             .background(model.filter == type ? accent : .clear,in:RoundedRectangle(cornerRadius:4))
                        }.buttonStyle(.plain)
                    }
                }
                Rectangle().fill(rule).frame(height:1)
                HStack {
                    Text("优先索引的文件夹").font(.caption).foregroundStyle(muted)
                    Spacer()
                    Button { model.addFolder() } label:{Image(systemName:"plus").padding(3)}
                        .buttonStyle(.plain).help("添加文件夹")
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:13) {
                        ForEach(model.folders,id:\.self) { folder in
                            HStack(spacing:7) {
                                Image(systemName:"folder")
                                Text(URL(fileURLWithPath:folder).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:0)
                                Menu {
                                    Button("在 Finder 中显示"){ NSWorkspace.shared.selectFile(nil,inFileViewerRootedAtPath:folder) }
                                    Button("移出优先索引"){ model.remove(folder) }
                                } label:{Image(systemName:"ellipsis")}.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            }.font(.callout).help(folder)
                        }
                    }
                }
                if model.hotKeyAvailable { Label("⌃ ⌥ 空格　唤起搜索",systemImage:"keyboard").font(.caption).foregroundStyle(muted) }
            }
            .padding(.horizontal,17).padding(.vertical,24).frame(width:205)
            .foregroundStyle(ink).background(oat).overlay(alignment:.trailing){Rectangle().fill(rule).frame(width:1)}
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:12) {
                    Image(systemName:"magnifyingglass").font(.title2).foregroundStyle(accent)
                    TextField("搜索这台 Mac · 文件名、原文或画面描述",text:$model.query)
                        .textFieldStyle(.plain).font(.system(size:19)).focused($focus)
                        .onSubmit { model.runSearch(immediate:true) }
                        .onChange(of:model.query) { _,_ in model.runSearch() }
                    if !model.query.isEmpty {
                        Button { model.query = ""; focus = true } label:{Image(systemName:"xmark.circle.fill").foregroundStyle(muted)}.buttonStyle(.plain)
                    }
                }.padding(15).background(Color.white.opacity(0.70),in:RoundedRectangle(cornerRadius:5))
                 .overlay(RoundedRectangle(cornerRadius:5).stroke(focus ? accent : rule,lineWidth:1))
                 .padding(.horizontal,26).padding(.top,24).padding(.bottom,14)
                FilterBar(model:model)
                if !model.issue.isEmpty {
                    HStack(alignment:.top) {
                        Image(systemName:"info.circle")
                        Text(model.issue).lineLimit(3).textSelection(.enabled)
                        Spacer()
                        Button { model.issue = "" } label:{Image(systemName:"xmark")}.buttonStyle(.plain)
                    }.font(.caption).padding(9).background(Color.orange.opacity(0.12),in:RoundedRectangle(cornerRadius:6)).padding(.horizontal,26)
                }
                if model.query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !model.options.active {
                    startPage
                } else { results }
                Divider()
                HStack(spacing:9) {
                    if model.busy {
                        ProgressView().controlSize(.small)
                        Text(model.progress).lineLimit(1).truncationMode(.middle)
                    } else {
                        Circle().fill(model.modelReady ? accent : .secondary).frame(width:7,height:7)
                        Text(model.modelReady ? "Gemma 已连接" : "本地索引")
                        Text("·  \(model.count) 个文件")
                        if model.pending > 0 { Text("·  \(model.pending) 个待补全") }
                    }
                    Spacer(minLength:6)
                    if model.busy { Button("暂停"){model.stop()}.buttonStyle(.link) }
                    else { Button { model.refresh() } label:{Label(model.paused ? "继续索引" : "刷新",systemImage:"arrow.clockwise")}.buttonStyle(.link) }
                }.font(.caption).foregroundStyle(muted).padding(.horizontal,25).frame(height:36)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(canvas)
        }
        .tint(accent)
        .onChange(of:model.focus){ _,_ in focus = true }
        .onAppear { focus = true }

    }
    var startPage: some View {
        VStack {
            Spacer()
            OpenSearchPage(model:model)
            Spacer()
        }.padding(.horizontal,26).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    var results: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("搜索结果").font(.custom("Songti SC Bold",size:24)).foregroundStyle(ink)
                if model.searching { ProgressView().controlSize(.small) }
                Spacer()
                if !model.hits.isEmpty { Text(model.hits.count == 60 ? "显示前 60 项" : "\(model.hits.count) 项").font(.system(size:12,weight:.medium,design:.monospaced)).foregroundStyle(muted) }
            }
            Rectangle().fill(ink).frame(height:1.5)
            if !model.semanticNote.isEmpty { Text(model.semanticNote).font(.caption).foregroundStyle(muted).lineLimit(2) }
            if model.hits.isEmpty {
                VStack(alignment:.leading,spacing:12) {
                    if model.searching { Text("正在查找…") }
                    else if model.busy { Text("系统索引暂无匹配，个人文件的语义索引仍在建立。") }
                    else { Text("没有找到相关文件").font(.headline); Text("试试文件名中的几个字，或换一种描述。") }
                }.foregroundStyle(muted).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(model.hits) { hit in HitRow(hit:hit,datesRevision:model.datesRevision,open:{model.open(hit)}) }
                    }.padding(.vertical,3)
                }
            }
        }.padding(.horizontal,26).padding(.top,8).padding(.bottom,8).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
struct HitRow: View {
    let hit: Hit
    let datesRevision: Int
    let open: ()->Void
    @State private var hovered = false
    @State private var preview: NSImage?
    @State private var dates: FileDates?
    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"zh_CN")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
    private func dateText(_ date: Date?) -> String {
        if let date { return Self.dateFormat.string(from: date) }
        return dates == nil ? "…" : "暂无记录"
    }
    private var opened: some View { Text("最近打开 " + dateText(dates?.opened)) }
    private var modified: some View { Text("最后修改 " + dateText(dates?.modified)) }
    var body: some View {
        HStack(spacing:11) {
            Button(action:open) {
                HStack(spacing:12) {
                    ZStack {
                        if let preview { Image(nsImage:preview).resizable().scaledToFit() }
                        else { FileMark(url:hit.url,kind:hit.kind) }
                    }.frame(width:50,height:50)
                    VStack(alignment:.leading,spacing:4) {
                        Text(hit.url.lastPathComponent).font(.system(size:15,weight:.semibold)).foregroundStyle(ink).lineLimit(1).truncationMode(.middle)
                        if !hit.snippet.isEmpty { Text(hit.snippet).font(.callout).lineLimit(2).foregroundStyle(.secondary) }
                        Text((hit.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath + (hit.page > 0 ? "　·　第 \(hit.page) 页" : ""))
                            .font(.system(size:11)).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
                            .help(hit.url.deletingLastPathComponent().path)
                        ViewThatFits(in:.horizontal) {
                            HStack(spacing:14) { opened; modified }.fixedSize()
                            VStack(alignment:.leading,spacing:2) { opened; modified }
                        }.font(.caption.monospacedDigit()).foregroundStyle(muted)

                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("打开原文件")
            Button { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) } label:{ Image(systemName:"folder").padding(5) }
                .buttonStyle(.plain).foregroundStyle(muted).help("在 Finder 中显示")
        }.padding(.horizontal,6).padding(.vertical,9)
         .background(hovered ? oat.opacity(0.80) : .clear)
         .overlay(alignment:.bottom){Rectangle().fill(rule).frame(height:0.6)}
         .onHover { hovered = $0 }
         .task(id:datesRevision) {
            let url = hit.url
            let value = await Task.detached(priority:.utility) { FileDates.read(url) }.value
            if !Task.isCancelled { dates = value }
         }
         .task(id:hit.path) {
            preview = nil
            guard hit.kind == "image" else { return }
            let u = hit.url
            let cg = await Task.detached(priority:.utility){Media.thumbnail(u,size:150)}.value
            if let cg, !Task.isCancelled { preview = NSImage(cgImage:cg,size:.zero) }
         }
    }
}
