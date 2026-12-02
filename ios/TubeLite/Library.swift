import Foundation

/// Dữ liệu lưu trên iPad: kênh theo dõi, lịch sử, xem sau, cài đặt.
final class Library {
    static let shared = Library()

    private struct Data_: Codable {
        var subs: [Channel] = []
        var history: [HistoryEntry] = []
        var later: [Video] = []
        var quality: Int = 720
        var mode: String = "auto"
        var backgroundAudio: Bool = true
    }

    private var d = Data_()
    private let file: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("library.json")

    init() {
        if let data = try? Data(contentsOf: file), let v = try? JSONDecoder().decode(Data_.self, from: data) {
            d = v
        }
    }

    private func save(notify: Bool = true) {
        let snapshot = d
        DispatchQueue.global(qos: .utility).async { [file] in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: file, options: .atomic)
            }
        }
        if notify {
            NotificationCenter.default.post(name: .libraryChanged, object: nil)
        }
    }

    // MARK: Cài đặt
    var quality: Int {
        get { return d.quality }
        set { d.quality = newValue; save() }
    }
    var mode: String {
        get { return d.mode }
        set { d.mode = newValue; save() }
    }
    var backgroundAudio: Bool {
        get { return d.backgroundAudio }
        set { d.backgroundAudio = newValue; save() }
    }

    // MARK: Kênh
    var subs: [Channel] { return d.subs }

    func isSubscribed(_ id: String?) -> Bool {
        guard let id = id else { return false }
        return d.subs.contains { $0.id == id }
    }

    func toggleSub(_ c: Channel) {
        if let i = d.subs.firstIndex(of: c) {
            d.subs.remove(at: i)
        } else {
            d.subs.append(c)
            d.subs.sort { $0.name.lowercased() < $1.name.lowercased() }
        }
        save()
    }

    func removeSub(at i: Int) {
        guard i < d.subs.count else { return }
        d.subs.remove(at: i)
        save()
    }

    // MARK: Lịch sử
    var history: [HistoryEntry] { return d.history }

    func position(of id: String) -> HistoryEntry? {
        return d.history.first { $0.video.id == id }
    }

    /// Ghi vị trí đang xem. Không báo thay đổi (gọi liên tục khi đang phát).
    func record(_ v: Video, position: Double, duration: Double) {
        var e = HistoryEntry(video: v, position: position, duration: duration, watchedAt: Date().timeIntervalSince1970)
        if let i = d.history.firstIndex(where: { $0.video.id == v.id }) {
            if e.duration <= 0 { e.duration = d.history[i].duration }
            d.history.remove(at: i)
        }
        d.history.insert(e, at: 0)
        if d.history.count > 500 { d.history.removeLast(d.history.count - 500) }
        save(notify: false)
    }

    func removeHistory(_ id: String) {
        d.history.removeAll { $0.video.id == id }
        save()
    }

    func clearHistory() {
        d.history = []
        save()
    }

    // MARK: Xem sau
    var later: [Video] { return d.later }

    func isLater(_ id: String) -> Bool { return d.later.contains { $0.id == id } }

    func toggleLater(_ v: Video) {
        if let i = d.later.firstIndex(of: v) {
            d.later.remove(at: i)
        } else {
            d.later.insert(v, at: 0)
        }
        save()
    }
}
