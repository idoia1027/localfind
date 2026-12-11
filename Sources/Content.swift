import AppKit
import PDFKit
import Vision
import ImageIO
import UniformTypeIdentifiers

enum Media {
    static let photos: Set<String> = ["png","jpg","jpeg","heic","heif","webp","gif","tif","tiff","bmp"]
    static let plain: Set<String> = ["txt","md","markdown","csv","tsv","log","json","yaml","yml"]
    static let documentFormats: Set<String> = ["pdf","doc","docx","ppt","pptx","rtf","xls","xlsx","xlsm","xlsb","numbers","pages","key","html","htm","ods","odt","odp"]
    static func kind(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if photos.contains(ext) { return "image" }
        if plain.contains(ext) || documentFormats.contains(ext) { return "document" }
        return "file"
    }
    static func thumbnail(_ url: URL, size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:size,kCGImageSourceCreateThumbnailWithTransform:true]
        return CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
    }
    static func jpeg(_ cg: CGImage) throws -> Data {
        guard let ctx = CGContext(data:nil,width:cg.width,height:cg.height,bitsPerComponent:8,bytesPerRow:0,
             space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Problem("图片解码失败") }
        let rect = CGRect(x:0,y:0,width:cg.width,height:cg.height)
        ctx.setFillColor(CGColor(gray:1,alpha:1)); ctx.fill(rect); ctx.draw(cg,in:rect)
        guard let flat = ctx.makeImage(),
              let jpg = NSBitmapImageRep(cgImage:flat).representation(using:.jpeg,properties:[.compressionFactor:0.83]) else { throw Problem("图片解码失败") }
        return jpg
    }
    static func ocr(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans","en-US"]
        guard (try? VNImageRequestHandler(cgImage:image).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ")
    }
    static func chunks(_ text: String, page: Int = 0) -> [Entry] {
        let clean = text.trimmingCharacters(in:.whitespacesAndNewlines)
        var start = clean.startIndex, entries: [Entry] = []
        while start < clean.endIndex {
            let end = clean.index(start,offsetBy:1000,limitedBy:clean.endIndex) ?? clean.endIndex
            entries.append(Entry(text:String(clean[start..<end]),page:page))
            if end == clean.endIndex { break }
            start = clean.index(end,offsetBy:-80)
        }
        return entries
    }
    static func extract(_ url: URL, size: Int) throws -> [Entry] {
        let ext = url.pathExtension.lowercased()
        if photos.contains(ext) {
            guard let cg = thumbnail(url,size:1200) else { throw Problem("无法读取图片") }
            return [Entry(text:ocr(cg),image:try jpeg(cg))]
        }
        if ext == "pdf" {
            guard let doc = PDFDocument(url:url), !doc.isLocked else { throw Problem("PDF 不可读或需要密码") }
            var result: [Entry] = []
            for n in 0..<doc.pageCount {
                try Task.checkCancellation()
                guard let page = doc.page(at:n) else { continue }
                let body = (page.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                if !body.isEmpty { result += chunks(body,page:n+1); continue }
                let part: Entry? = try autoreleasepool {
                    let thumb = page.thumbnail(of:NSSize(width:840,height:1000),for:.mediaBox)
                    guard let cg = thumb.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return nil }
                    return Entry(text:ocr(cg),page:n+1,image:try jpeg(cg))
                }
                if let part { result.append(part) }
            }
            return result
        }
        if ext == "docx" || ext == "pptx" { return try Office.extract(url) }
        if ext == "rtf" || plain.contains(ext) {
            guard size <= 16*1024*1024 else { throw Problem("文本超过 16 MB，仅索引文件名") }
            if ext == "rtf" {
                return chunks(try NSAttributedString(url:url,options:[.documentType:NSAttributedString.DocumentType.rtf],documentAttributes:nil).string)
            }
            var enc = String.Encoding.utf8
            return chunks(try String(contentsOf:url,usedEncoding:&enc))
        }
        return []
    }
}

private final class Office: NSObject, XMLParserDelegate {
    var body = "", inside = false
    func parser(_ parser: XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName qName:String?,attributes:[String:String]) {
        if elementName == "w:t" || elementName == "a:t" { inside = true }
    }
    func parser(_ parser: XMLParser,foundCharacters string:String) { if inside { body += string } }
    func parser(_ parser: XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName qName:String?) {
        if elementName == "w:t" || elementName == "a:t" { inside = false }
        if ["w:p","a:p","w:tab","a:br"].contains(elementName) { body += "\n" }
    }
    static func unzip(_ args: [String]) throws -> Data {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath:"/usr/bin/unzip"); p.arguments = args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem("Office 文档读取失败") }
        return data
    }
    static func extract(_ url: URL) throws -> [Entry] {
        var members = [(0,"word/document.xml")]
        if url.pathExtension.lowercased() == "pptx" {
            let names = String(decoding:try unzip(["-Z1",url.path]),as:UTF8.self).split(separator:"\n")
            members = names.compactMap { name -> (Int,String)? in
                let prefix = "ppt/slides/slide"
                guard name.hasPrefix(prefix),name.hasSuffix(".xml"),let n = Int(name.dropFirst(prefix.count).dropLast(4)) else { return nil }
                return (n,String(name))
            }.sorted{$0.0 < $1.0}
        }
        var output: [Entry] = []
        for (n,member) in members {
            try Task.checkCancellation()
            let parser = XMLParser(data:try unzip(["-p",url.path,member]))
            let reader = Office(); parser.delegate = reader; parser.shouldResolveExternalEntities = false
            guard parser.parse() else { throw Problem("Office 正文解析失败") }
            output += Media.chunks(reader.body,page:n)
        }
        return output
    }
}

struct EmbedItem: Encodable {
    var text: String?
    var image: String?
    init(_ text: String) { self.text = text }
    init(image: Data) { self.image = image.base64EncodedString() }
}
struct Ollama {
    static let model = "embeddinggemma-2:440m"
    let session: URLSession
    init(session: URLSession = .shared) { self.session = session }
    func ready() async -> Bool {
        var req = URLRequest(url:URL(string:"http://127.0.0.1:11434/api/tags")!)
        req.timeoutInterval = 2
        struct Tags: Decodable { struct Tag: Decodable { let name: String }; let models: [Tag] }
        do {
            let (data,_) = try await session.data(for:req)
            return try JSONDecoder().decode(Tags.self,from:data).models.contains { $0.name == Self.model }
        } catch { return false }
    }
    func embed(_ items:[EmbedItem]) async throws -> [[Float]] {
        struct Payload: Encodable { let model:String; let input:[EmbedItem] }
        struct Response: Decodable { let embeddings:[[Float]] }
        var req = URLRequest(url:URL(string:"http://127.0.0.1:11434/api/embed")!)
        req.httpMethod = "POST"; req.timeoutInterval = 180
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONEncoder().encode(Payload(model:Self.model,input:items))
        let (data,response) = try await session.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            struct Failure: Decodable { let error:String }
            throw Problem((try? JSONDecoder().decode(Failure.self,from:data).error) ?? "Ollama 未能生成向量")
        }
        let vectors = try JSONDecoder().decode(Response.self,from:data).embeddings
        guard vectors.count == items.count else { throw Problem("本地模型返回的向量数量异常") }
        return try vectors.map { vector in
            let norm = sqrt(vector.reduce(Float(0)){$0+$1*$1})
            guard vector.count == 768, norm.isFinite, norm > 0 else { throw Problem("本地模型返回的向量异常") }
            return vector.map{$0/norm}
        }
    }
}
