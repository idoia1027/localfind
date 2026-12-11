import AppKit
import CoreServices

struct FileDates {
    var opened: Date?
    var modified: Date?

    // Identify an opened item across renames; a replacement at the same path gets its own history.
    private static func historyKey(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "lastOpened.\(info.st_dev).\(info.st_ino).\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)"
    }

    static func recordOpen(_ url: URL, at date: Date = Date(), defaults: UserDefaults = .standard) {
        if let key = historyKey(url) { defaults.set(date, forKey: key) }
    }

    static func read(_ url: URL, defaults: UserDefaults = .standard) -> Self {
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let item = MDItemCreateWithURL(nil, url as CFURL)
        let systemDate = item.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        let localDate = historyKey(url).flatMap { defaults.object(forKey: $0) as? Date }
        return Self(opened: [systemDate, localDate].compactMap { $0 }.max(), modified: modified)
    }
}
