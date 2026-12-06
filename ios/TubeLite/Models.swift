import UIKit

struct Video: Codable, Equatable {
    var id: String
    var title: String
    var channel: String?
    var channelId: String?
    var avatar: String?
    var duration: Double?
    var views: Double?
    /// Lượt xem dạng chữ (dữ liệu tài khoản: "1,2 Tr lượt xem")
    var viewsText: String?
    var date: Double?
    var dateText: String?
    var live: Bool
    /// Chỉ dành cho hội viên của kênh.
    var members: Bool?
    var short: Bool?
    /// "video" (mặc định), "channel" hoặc "playlist" (kết quả tìm kiếm)
    var kind: String?
    var count: Double?
    var thumb: String?
    var subscribers: Double?
    /// Mốc ảnh bìa DeArrow (giây)
    var dearrowTime: Double?
    /// Token gửi phản hồi "Không quan tâm" (nếu có).
    var feedbackToken: String?

    var isChannel: Bool { return kind == "channel" }
    var isPlaylist: Bool { return kind == "playlist" }
    var isVideo: Bool { return !isChannel && !isPlaylist }

    init(id: String, title: String) {
        self.id = id
        self.title = title
        self.live = false
    }

    init?(_ any: Any?) {
        guard let d = any as? [String: Any], let id = d["id"] as? String else { return nil }
        self.id = id
        title = d["title"] as? String ?? ""
        channel = d["channel"] as? String
        channelId = d["channelId"] as? String
        avatar = d["avatar"] as? String
        duration = (d["duration"] as? NSNumber)?.doubleValue
        views = (d["views"] as? NSNumber)?.doubleValue
        viewsText = d["viewsText"] as? String
        date = (d["date"] as? NSNumber)?.doubleValue
        dateText = d["dateText"] as? String
        live = d["live"] as? Bool ?? false
        members = d["members"] as? Bool
        short = d["short"] as? Bool
        kind = d["type"] as? String
        count = (d["count"] as? NSNumber)?.doubleValue
        thumb = d["thumb"] as? String
        if count == nil, let t = d["countText"] as? String, let n = Double(t.filter { $0.isNumber }.prefix(6)) { count = n }
        subscribers = (d["subscribers"] as? NSNumber)?.doubleValue
        feedbackToken = d["feedbackToken"] as? String
    }

    static func list(_ any: Any?) -> [Video] {
        return (any as? [Any] ?? []).compactMap { Video($0) }
    }

    static func == (a: Video, b: Video) -> Bool { return a.id == b.id }

    /// Dòng phụ: kênh · lượt xem · thời gian
    var meta: String {
        if isChannel {
            return subscribers.map { Fmt.subscribers($0) } ?? "Kênh"
        }
        if isPlaylist {
            return "Playlist" + (count.map { " · \(Int($0)) video" } ?? "")
        }
        var parts: [String] = []
        if let v = views { parts.append(Fmt.views(v)) } else if let v = viewsText, !v.isEmpty { parts.append(v) }
        if live {
            parts.append("Đang trực tiếp")
        } else if let d = date {
            parts.append(Fmt.ago(d))
        } else if let t = dateText, !t.isEmpty {
            parts.append(t)
        }
        return parts.joined(separator: " · ")
    }
}

struct Channel: Codable, Equatable {
    var id: String
    var name: String
    var avatar: String?
    static func == (a: Channel, b: Channel) -> Bool { return a.id == b.id }
}

struct HistoryEntry: Codable {
    var video: Video
    var position: Double
    var duration: Double
    var watchedAt: Double

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

enum Fmt {
    static func duration(_ s: Double?) -> String {
        guard let s = s, s > 0 else { return "" }
        let t = Int(s)
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Số rút gọn như YouTube tiếng Việt: 3 chữ số có nghĩa, cắt bớt (không làm tròn lên):
    /// 1.234.567 → "1,23 Tr", 12.345 → "12,3 N", 999 → "999".
    private static func short(_ n: Double) -> String {
        func f(_ x: Double, _ unit: String) -> String {
            let digits = x >= 100 ? 0 : (x >= 10 ? 1 : 2)
            let p = pow(10, Double(digits))
            let v = floor(x * p + 1e-9) / p
            var s = String(format: "%.\(digits)f", v)
            if s.contains(".") {
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s.removeLast() }
            }
            return s.replacingOccurrences(of: ".", with: ",") + " " + unit
        }
        if n >= 1e9 { return f(n / 1e9, "T") }
        if n >= 1e6 { return f(n / 1e6, "Tr") }
        if n >= 1e3 { return f(n / 1e3, "N") }
        return String(Int(n))
    }

    /// Số đầy đủ, nhóm bằng dấu chấm: 11263 → "11.263".
    static func full(_ n: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "."
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: Int64(n))) ?? String(Int64(n))
    }

    static func views(_ n: Double) -> String { return short(n) + " lượt xem" }
    static func count(_ n: Double) -> String { return short(n) }
    static func subscribers(_ n: Double) -> String { return short(n) + " người đăng ký" }

    static func ago(_ ts: Double) -> String {
        let d = Date().timeIntervalSince1970 - ts
        if d < 60 { return "vừa xong" }
        let units: [(Double, String)] = [(31_536_000, "năm"), (2_592_000, "tháng"), (604_800, "tuần"), (86_400, "ngày"), (3_600, "giờ"), (60, "phút")]
        for (sec, name) in units where d >= sec {
            return "\(Int(d / sec)) \(name) trước"
        }
        return "vừa xong"
    }
}

/// Lấy mã video từ link YouTube (watch?v=, youtu.be/, shorts/, live/, embed/).
func youtubeID(from text: String) -> String? {
    let pattern = "(?:v=|youtu\\.be/|/shorts/|/live/|/embed/)([A-Za-z0-9_-]{11})"
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let ns = text as NSString
    guard let m = re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
    return ns.substring(with: m.range(at: 1))
}

/// Đổi "1:02:03" / "12:34" thành giây.
func parseTimestamp(_ s: String) -> Double? {
    let parts = s.split(separator: ":").compactMap { Double($0) }
    guard parts.count >= 2, parts.count <= 3 else { return nil }
    return parts.reduce(0) { $0 * 60 + $1 }
}

/// Bọc mốc thời gian (12:34, 1:02:03) trong văn bản thành liên kết tube-seek://giây.
func linkify(_ text: String, font: UIFont, color: UIColor, link: UIColor) -> NSAttributedString {
    let a = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    let ns = text as NSString
    if let re = try? NSRegularExpression(pattern: "(?<![\\d:])(\\d{1,2}:)?\\d{1,2}:\\d{2}(?![\\d:])", options: []) {
        for m in re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            if let t = parseTimestamp(ns.substring(with: m.range)), let u = URL(string: "tube-seek://\(Int(t))") {
                a.addAttributes([.link: u, .foregroundColor: link], range: m.range)
            }
        }
    }
    if let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
        for m in det.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            if let u = m.url { a.addAttributes([.link: u, .foregroundColor: link], range: m.range) }
        }
    }
    return a
}
