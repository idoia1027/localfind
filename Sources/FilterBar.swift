import SwiftUI
import AppKit

struct FilterBar: View {
    @ObservedObject var model:Model
    @State private var customFormat = false
    @State private var typedExtension = ""
    private var locations:[String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var seen = Set<String>()
        return (["Desktop","Documents","Downloads"].map { home.appendingPathComponent($0).path } + model.folders + [model.options.folder])
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    private func locationName(_ path:String) -> String {
        if path.isEmpty { return "全部位置" }
        let home = FileManager.default.homeDirectoryForCurrentUser
        for (dir,title) in [("Desktop","桌面"),("Documents","文稿"),("Downloads","下载")] where home.appendingPathComponent(dir).path == path { return title }
        return (path as NSString).lastPathComponent
    }
    private func setFormat(_ ext:String) {
        if !model.filter.isEmpty && !ext.isEmpty && Media.kind(URL(fileURLWithPath:"file."+ext)) != model.filter { model.filter = "" }
        model.options.ext = ext
    }
    private var normalizedExtension:String {
        typedExtension.trimmingCharacters(in:.whitespacesAndNewlines).trimmingCharacters(in:CharacterSet(charactersIn:".")).lowercased()
    }
    private func option(_ name:String,selected:Bool,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            if selected { Label(name,systemImage:"checkmark") } else { Text(name) }
        }
    }
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.prompt = "限定搜索位置"
        if panel.runModal() == .OK, let url = panel.url { model.options.folder = url.standardizedFileURL.path }
    }
    var body:some View {
        HStack(spacing:12) {
            Menu {
                option("全部格式",selected:model.options.ext.isEmpty) { setFormat("") }
                ForEach([("表格",["xlsx","xls","csv","tsv","numbers"]),("文本文档",["pdf","docx","doc","pages","md","txt","json","html"]),("演示文稿",["pptx","ppt","key"]),("图片",["png","jpg","jpeg","heic","webp","gif"])],id:\.0) { group,formats in
                    Section(group) {
                        ForEach(formats,id:\.self) { ext in option(ext.uppercased(),selected:model.options.ext == ext) { setFormat(ext) } }
                    }
                }
                Button("其他扩展名…") { typedExtension = ""; customFormat = true }
            } label:{ Text(model.options.ext.isEmpty ? "文件格式" : model.options.ext.uppercased()) }
            .popover(isPresented:$customFormat) {
                let ext = normalizedExtension
                let valid = !ext.isEmpty && ext.count <= 20 && ext.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
                HStack {
                    TextField("扩展名，如 svg",text:$typedExtension)
                        .onSubmit { if valid { setFormat(ext); customFormat = false } }
                    Button("应用") { setFormat(ext); customFormat = false }.disabled(!valid)
                }.padding(12).frame(width:220)
            }
            Menu {
                ForEach([(0,"不限时间"),(1,"最近 24 小时"),(7,"最近 7 天"),(30,"最近 30 天"),(90,"最近 90 天")],id:\.0) { days,title in
                    option(title,selected:model.options.days == days) { model.options.days = days }
                }
            } label:{ Text(model.options.days == 0 ? "修改时间" : (model.options.days == 1 ? "最近 24 小时" : "最近 \(model.options.days) 天")) }
            Menu {
                option("全部位置",selected:model.options.folder.isEmpty) { model.options.folder = "" }
                ForEach(locations,id:\.self) { path in
                    option(locationName(path),selected:model.options.folder == path) { model.options.folder = path }
                }
                Button("选择其他文件夹…") { chooseFolder() }
            } label:{ Text(model.options.folder.isEmpty ? "搜索位置" : locationName(model.options.folder)).lineLimit(1).truncationMode(.middle) }
            if model.options.active { Button("清除筛选") { model.options = SearchFilters() }.buttonStyle(.link) }
            Spacer(minLength:0)
        }
        .menuStyle(.borderlessButton).controlSize(.small).font(.callout)
        .fixedSize(horizontal:false,vertical:true)
        .padding(.horizontal,26).padding(.bottom,6)
        .onChange(of:model.options) { _,_ in model.runSearch(immediate:true,reset:true) }
    }
}
