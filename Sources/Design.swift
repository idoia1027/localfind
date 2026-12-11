import SwiftUI
import AppKit

let accent = Color(red:0.54,green:0.20,blue:0.14)
let ink = Color(red:0.16,green:0.15,blue:0.13)
let muted = Color(red:0.38,green:0.36,blue:0.32)
let canvas = Color(red:0.985,green:0.977,blue:0.954)
let oat = Color(red:0.94,green:0.92,blue:0.87)
let rule = Color(red:0.82,green:0.79,blue:0.72)

struct SearchIdentity: View {
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            VStack(alignment:.leading,spacing:1) {
                Text("拾寻").font(.custom("Songti SC Bold",size:36)).foregroundStyle(ink)
                Text("本地文件搜索").font(.system(size:12,weight:.medium)).foregroundStyle(muted)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(.bottom,16)
        .overlay(alignment:.bottom){ Rectangle().fill(ink).frame(height:1.5) }
    }
}

struct FileMark: View {
    let url: URL
    let kind: String
    var body: some View {
        let ext = url.pathExtension.uppercased()
        let color = ext == "PDF" || ext == "PPTX" ? accent : (ext == "HTML" || ext == "MD" ? Color(red:0.36,green:0.39,blue:0.24) : muted)
        if url.hasDirectoryPath || ext.isEmpty {
            Image(systemName:"folder").font(.system(size:24,weight:.light)).foregroundStyle(color).frame(width:47,height:46)
        } else {
            VStack(alignment:.leading,spacing:4) {
                Rectangle().fill(color).frame(width:14,height:2)
                Text(String(ext.prefix(5))).font(.system(size:10,weight:.bold,design:.monospaced))
            }.padding(.horizontal,6).frame(width:42,height:40,alignment:.leading)
             .foregroundStyle(color).background(color.opacity(0.065),in:RoundedRectangle(cornerRadius:4))
             .overlay(RoundedRectangle(cornerRadius:4).strokeBorder(color.opacity(0.3),lineWidth:0.7))
        }
    }
}

struct OpenSearchPage: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:14) {
                Text("搜索这台 Mac").font(.custom("Songti SC Bold",size:36)).foregroundStyle(ink)
                    .fixedSize(horizontal:false,vertical:true)
                Text("记得文件名，或只记得一句话、一个画面，都可以从这里找。")
                    .font(.system(size:14)).foregroundStyle(muted).lineSpacing(4).frame(maxWidth:300,alignment:.leading)
                if model.paused { Text("语义索引已暂停").font(.caption).foregroundStyle(muted) }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.leading,24)

        }
        .frame(maxWidth:.infinity,minHeight:230).padding(.vertical,12)
        .background(oat.opacity(0.78))
        .overlay(alignment:.top){Rectangle().fill(ink).frame(height:1.5)}
        .overlay(alignment:.bottom){Rectangle().fill(rule).frame(height:1)}
    }
}
