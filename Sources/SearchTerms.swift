import Foundation

struct SearchTerms {
    let text: String
    let shortToken: Bool
    private let tokenPattern: NSRegularExpression?

    init(_ text: String) {
        self.text = text
        shortToken = !text.isEmpty && text.utf8.count <= 5 &&
            text.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }
        if shortToken {
            // Allow LTV7, LTV_30 and Chinese text adjoining the acronym.
            let boundary = text.utf8.allSatisfy { (48...57).contains($0) } ? "A-Za-z0-9" : "A-Za-z"
            let literal = NSRegularExpression.escapedPattern(for:text)
            tokenPattern = try? NSRegularExpression(pattern:"(?<![\(boundary)])\(literal)(?![\(boundary)])",options:.caseInsensitive)
        } else { tokenPattern = nil }
    }

    var sqlSubstring: String {
        let literal = text.replacingOccurrences(of:"\\",with:"\\\\")
            .replacingOccurrences(of:"%",with:"\\%").replacingOccurrences(of:"_",with:"\\_")
        return "%" + literal + "%"
    }

    func bodyMatch(in body:String) -> Range<String.Index>? {
        guard let regex = tokenPattern else {
            return body.range(of:text,options:[.caseInsensitive,.diacriticInsensitive])
        }
        let whole = NSRange(body.startIndex...,in:body)
        for hit in regex.matches(in:body,range:whole) {
            guard let range = Range(hit.range,in:body) else { continue }
            // Check the surrounding run as chunks can contain base64 or identifiers.
            let chars = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-")
            let scalars = body.unicodeScalars
            var n = text.utf8.count, left = range.lowerBound, right = range.upperBound
            while n < 48 && left > scalars.startIndex {
                let prev = scalars.index(before:left)
                guard chars.contains(scalars[prev]) else { break }
                left = prev; n += 1
            }
            while n < 48 && right < scalars.endIndex && chars.contains(scalars[right]) {
                right = scalars.index(after:right); n += 1
            }
            if n < 48 { return range }
        }
        return nil
    }

    func snippet(_ body:String, at match:Range<String.Index>) -> String {
        let start = body.index(match.lowerBound,offsetBy:-35,limitedBy:body.startIndex) ?? body.startIndex
        return body[start...].prefix(180).split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
    }

    func filenameScore(_ url:URL) -> Double? {
        let name = url.lastPathComponent
        guard !name.hasPrefix("~$"), name.range(of:text,options:.caseInsensitive) != nil else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.caseInsensitiveCompare(text) == .orderedSame || name.caseInsensitiveCompare(text) == .orderedSame { return 10 }
        return stem.lowercased().hasPrefix(text.lowercased()) ? 8.5 : 8
    }
}

struct SearchFilters: Equatable {
    var ext = ""
    var days = 0
    var folder = ""
    var active: Bool { !ext.isEmpty || days > 0 || !folder.isEmpty }
    var cutoff: Date? { days == 0 ? nil : Calendar.current.date(byAdding:.day,value:-days,to:Date()) }

    private var folderPrefix:String { folder == "/" ? "/" : folder + "/" }

    func includes(_ url:URL, kind:String, cutoff:Date?) -> Bool {
        guard !url.lastPathComponent.hasPrefix("~$"),
              ext.isEmpty || url.pathExtension.caseInsensitiveCompare(ext) == .orderedSame,
              folder.isEmpty || url.path.hasPrefix(folderPrefix),
              kind.isEmpty || Media.kind(url) == kind else { return false }
        if let cutoff {
            guard let modified = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                  modified >= cutoff else { return false }
        }
        return true
    }

    // Filter SQLite candidates before Swift evaluates names, bodies or vectors.
    func pathConditions() -> (clauses:[String],args:[String]) {
        var clauses:[String] = [], args:[String] = []
        if !ext.isEmpty { clauses.append("files.path LIKE ? ESCAPE '\\'"); args.append("%." + ext) }
        if !folder.isEmpty {
            clauses.append("files.path LIKE ? ESCAPE '\\'")
            args.append(String(SearchTerms(folderPrefix).sqlSubstring.dropFirst().dropLast()) + "%")
        }
        return (clauses,args)
    }
}
