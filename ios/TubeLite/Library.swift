import Foundation

/// Dữ liệu lưu trên iPad: kênh theo dõi, lịch sử, xem sau, cài đặt.
final class Library {
    static let shared = Library()

    /// Chế độ SponsorBlock cho từng loại đoạn: skip (tự bỏ qua), ask (hiện nút), mark (chỉ đánh dấu), off.
    static let sbDefaults: [String: String] = [
        "sponsor": "skip", "selfpromo": "ask", "interaction": "ask", "intro": "mark", "outro": "mark",
        "preview": "mark", "hook": "mark", "music_offtopic": "ask", "filler": "off", "poi_highlight": "ask",
        "exclusive_access": "mark",
    ]

    private struct Store: Codable {
        var subs: [Channel] = []
        var history: [HistoryEntry] = []
        var later: [Video] = []
        var searches: [String] = []
        var quality = 720
        var mode = "auto"
        var backgroundAudio = true
        var audioOnly = false
        var autoplay = true
        var speedPerChannel = false
        var channelSpeeds: [String: Float] = [:]
        var sbEnabled = true
        var sbModes: [String: String] = [:]
        var dearrow = false
        var ryd = true
        var hideShorts = false
        var hideLive = false
        var hideWatched = false
        var blockedChannels: [Channel] = []
        var blockedWords: [String] = []
        var theme = "dark"
        var accent = 0
        var pauseHistory = false
        var normalizeVolume = true
        var hideMembers = true
        var dismissedIds: [String] = []

        init() {}

        // Đọc từng khoá nếu có, để bản cũ của tệp vẫn đọc được khi thêm tuỳ chọn mới.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Store()
            subs = (try? c.decodeIfPresent([Channel].self, forKey: .subs)) ?? nil ?? d.subs
            history = (try? c.decodeIfPresent([HistoryEntry].self, forKey: .history)) ?? nil ?? d.history
            later = (try? c.decodeIfPresent([Video].self, forKey: .later)) ?? nil ?? d.later
            searches = (try? c.decodeIfPresent([String].self, forKey: .searches)) ?? nil ?? d.searches
            quality = (try? c.decodeIfPresent(Int.self, forKey: .quality)) ?? nil ?? d.quality
            mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil ?? d.mode
            backgroundAudio = (try? c.decodeIfPresent(Bool.self, forKey: .backgroundAudio)) ?? nil ?? d.backgroundAudio
            audioOnly = (try? c.decodeIfPresent(Bool.self, forKey: .audioOnly)) ?? nil ?? d.audioOnly
            autoplay = (try? c.decodeIfPresent(Bool.self, forKey: .autoplay)) ?? nil ?? d.autoplay
            speedPerChannel = (try? c.decodeIfPresent(Bool.self, forKey: .speedPerChannel)) ?? nil ?? d.speedPerChannel
            channelSpeeds = (try? c.decodeIfPresent([String: Float].self, forKey: .channelSpeeds)) ?? nil ?? d.channelSpeeds
            sbEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .sbEnabled)) ?? nil ?? d.sbEnabled
            sbModes = (try? c.decodeIfPresent([String: String].self, forKey: .sbModes)) ?? nil ?? d.sbModes
            dearrow = (try? c.decodeIfPresent(Bool.self, forKey: .dearrow)) ?? nil ?? d.dearrow
            ryd = (try? c.decodeIfPresent(Bool.self, forKey: .ryd)) ?? nil ?? d.ryd
            hideShorts = (try? c.decodeIfPresent(Bool.self, forKey: .hideShorts)) ?? nil ?? d.hideShorts
            hideLive = (try? c.decodeIfPresent(Bool.self, forKey: .hideLive)) ?? nil ?? d.hideLive
            hideWatched = (try? c.decodeIfPresent(Bool.self, forKey: .hideWatched)) ?? nil ?? d.hideWatched
            blockedChannels = (try? c.decodeIfPresent([Channel].self, forKey: .blockedChannels)) ?? nil ?? d.blockedChannels
            blockedWords = (try? c.decodeIfPresent([String].self, forKey: .blockedWords)) ?? nil ?? d.blockedWords
            theme = (try? c.decodeIfPresent(String.self, forKey: .theme)) ?? nil ?? d.theme
            accent = (try? c.decodeIfPresent(Int.self, forKey: .accent)) ?? nil ?? d.accent
            pauseHistory = (try? c.decodeIfPresent(Bool.self, forKey: .pauseHistory)) ?? nil ?? d.pauseHistory
            normalizeVolume = (try? c.decodeIfPresent(Bool.self, forKey: .normalizeVolume)) ?? nil ?? d.normalizeVolume
            hideMembers = (try? c.decodeIfPresent(Bool.self, forKey: .hideMembers)) ?? nil ?? d.hideMembers
            dismissedIds = (try? c.decodeIfPresent([String].self, forKey: .dismissedIds)) ?? nil ?? d.dismissedIds
        }
    }

    private var d = Store()
    private var historyIndex: [String: HistoryEntry] = [:]
    private var blockedChannelIds = Set<String>()
    private let saveQueue = DispatchQueue(label: "tube.library.save", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let file: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("library.json")

    init() {
        if let data = try? Data(contentsOf: file), let v = try? JSONDecoder().decode(Store.self, from: data) {
            d = v
        }
        rebuildIndexes()
    }

    private func rebuildIndexes() {
        var h: [String: HistoryEntry] = [:]
        h.reserveCapacity(d.history.count)
        for e in d.history where h[e.video.id] == nil {
            h[e.video.id] = e
        }
        historyIndex = h
        blockedChannelIds = Set(d.blockedChannels.map { $0.id })
    }

    private func writeSnapshot(_ snapshot: Store) {
        saveQueue.async { [file] in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: file, options: .atomic)
            }
        }
    }

    private func save(notify: Bool = true, immediate: Bool = true) {
        pendingSave?.cancel()
        pendingSave = nil
        if immediate {
            writeSnapshot(d)
        } else {
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.pendingSave = nil
                self.writeSnapshot(self.d)
            }
            pendingSave = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
        }
        if notify {
            NotificationCenter.default.post(name: .libraryChanged, object: nil)
        }
    }

    func flush() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        writeSnapshot(d)
    }

    // MARK: Cài đặt
    var quality: Int { get { return d.quality } set { d.quality = newValue; save() } }
    var mode: String { get { return d.mode } set { d.mode = newValue; save() } }
    var backgroundAudio: Bool { get { return d.backgroundAudio } set { d.backgroundAudio = newValue; save() } }
    var audioOnly: Bool { get { return d.audioOnly } set { d.audioOnly = newValue; save() } }
    var autoplay: Bool { get { return d.autoplay } set { d.autoplay = newValue; save() } }
    var normalizeVolume: Bool { get { return d.normalizeVolume } set { d.normalizeVolume = newValue; save() } }
    var hideMembers: Bool { get { return d.hideMembers } set { d.hideMembers = newValue; save() } }

    var speedPerChannel: Bool { get { return d.speedPerChannel } set { d.speedPerChannel = newValue; save() } }
    var sbEnabled: Bool { get { return d.sbEnabled } set { d.sbEnabled = newValue; save() } }
    var dearrow: Bool { get { return d.dearrow } set { d.dearrow = newValue; save() } }
    var ryd: Bool { get { return d.ryd } set { d.ryd = newValue; save() } }
    var hideShorts: Bool { get { return d.hideShorts } set { d.hideShorts = newValue; save() } }
    var hideLive: Bool { get { return d.hideLive } set { d.hideLive = newValue; save() } }
    var hideWatched: Bool { get { return d.hideWatched } set { d.hideWatched = newValue; save() } }
    var theme: String { get { return d.theme } set { d.theme = newValue; save() } }
    var accent: Int { get { return d.accent } set { d.accent = newValue; save() } }
    var pauseHistory: Bool { get { return d.pauseHistory } set { d.pauseHistory = newValue; save() } }

    func speed(forChannel id: String?) -> Float? {
        guard d.speedPerChannel, let id = id else { return nil }
        return d.channelSpeeds[id]
    }

    func setSpeed(_ s: Float, forChannel id: String?) {
        guard d.speedPerChannel, let id = id, !id.isEmpty else { return }
        d.channelSpeeds[id] = s
        save(notify: false)
    }

    func sbMode(_ cat: String) -> String {
        return d.sbModes[cat] ?? Library.sbDefaults[cat] ?? "mark"
    }

    func setSbMode(_ cat: String, _ mode: String) {
        d.sbModes[cat] = mode
        save()
    }

    // MARK: Kênh
    var subs: [Channel] { return d.subs }

    func isSubscribed(_ id: String?) -> Bool {
        guard let id = id else { return false }
        return d.subs.contains { $0.id == id }
    }

    func toggleSub(_ c: Channel) {
        let on: Bool
        if let i = d.subs.firstIndex(of: c) {
            d.subs.remove(at: i)
            on = false
        } else {
            d.subs.append(c)
            sortSubs()
            on = true
        }
        save()
        // Đã đăng nhập: đăng ký / huỷ đăng ký trên tài khoản YouTube luôn
        if Account.shared.signedIn {
            Core.shared.call("subscribe", ["id": c.id, "on": on]) { _ in }
        }
    }

    /// Thêm nhiều kênh (khi nhập từ tệp). Trả về số kênh mới.
    func addSubs(_ list: [Channel]) -> Int {
        var n = 0
        for c in list where !d.subs.contains(c) {
            d.subs.append(c)
            n += 1
        }
        sortSubs()
        save()
        return n
    }

    private func sortSubs() {
        d.subs.sort { $0.name.lowercased() < $1.name.lowercased() }
    }

    func removeSub(at i: Int) {
        guard i < d.subs.count else { return }
        d.subs.remove(at: i)
        save()
    }

    // MARK: Chặn
    var blockedChannels: [Channel] { return d.blockedChannels }
    var blockedWords: [String] { return d.blockedWords }
    var dismissedIds: [String] { return d.dismissedIds }

    func dismiss(_ v: Video) {
        guard v.isVideo else { return }
        if !d.dismissedIds.contains(v.id) {
            d.dismissedIds.insert(v.id, at: 0)
            if d.dismissedIds.count > 500 { d.dismissedIds.removeLast(d.dismissedIds.count - 500) }
            save()
        }
        if Account.shared.signedIn, let tok = v.feedbackToken, !tok.isEmpty {
            Core.shared.call("not_interested", ["token": tok]) { _ in }
        }
    }

    func clearDismissed() {
        d.dismissedIds = []
        save()
    }

    func isBlocked(channelId: String?) -> Bool {
        guard let id = channelId, !id.isEmpty else { return false }
        return blockedChannelIds.contains(id)
    }

    func block(_ c: Channel) {
        guard !d.blockedChannels.contains(c) else { return }
        d.blockedChannels.append(c)
        blockedChannelIds.insert(c.id)
        save()
    }

    func unblock(at i: Int) {
        guard i < d.blockedChannels.count else { return }
        d.blockedChannels.remove(at: i)
        blockedChannelIds = Set(d.blockedChannels.map { $0.id })
        save()
    }

    func addBlockedWord(_ w: String) {
        let w = w.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !w.isEmpty, !d.blockedWords.contains(w) else { return }
        d.blockedWords.append(w)
        save()
    }

    func removeBlockedWord(at i: Int) {
        guard i < d.blockedWords.count else { return }
        d.blockedWords.remove(at: i)
        save()
    }

    // MARK: Lịch sử xem
    var history: [HistoryEntry] { return d.history }

    func position(of id: String) -> HistoryEntry? {
        return historyIndex[id]
    }

    /// Ghi vị trí đang xem. Không báo thay đổi (gọi liên tục khi đang phát) và gộp ghi đĩa 2 giây.
    func record(_ v: Video, position: Double, duration: Double) {
        guard !d.pauseHistory, !Account.shared.incognito, v.isVideo else { return }
        var e = HistoryEntry(video: v, position: position, duration: duration, watchedAt: Date().timeIntervalSince1970)
        if let i = d.history.firstIndex(where: { $0.video.id == v.id }) {
            if e.duration <= 0 { e.duration = d.history[i].duration }
            d.history.remove(at: i)
        }
        d.history.insert(e, at: 0)
        historyIndex[v.id] = e
        if d.history.count > 500 {
            d.history.removeLast(d.history.count - 500)
            rebuildIndexes()
        }
        save(notify: false, immediate: false)
    }

    func removeHistory(_ id: String) {
        d.history.removeAll { $0.video.id == id }
        historyIndex.removeValue(forKey: id)
        save()
    }

    func clearHistory() {
        d.history = []
        historyIndex.removeAll()
        save()
    }

    // MARK: Lịch sử tìm kiếm
    var searches: [String] { return d.searches }

    func addSearch(_ q: String) {
        guard !d.pauseHistory, !Account.shared.incognito else { return }
        d.searches.removeAll { $0.lowercased() == q.lowercased() }
        d.searches.insert(q, at: 0)
        if d.searches.count > 30 { d.searches.removeLast(d.searches.count - 30) }
        save(notify: false)
    }

    func removeSearch(_ q: String) {
        d.searches.removeAll { $0 == q }
        save(notify: false)
    }

    func clearSearches() {
        d.searches = []
        save(notify: false)
    }

    // MARK: Xem sau
    var later: [Video] { return d.later }

    func isLater(_ id: String) -> Bool { return accountLater.contains(id) || d.later.contains { $0.id == id } }

    /// Video trong "Xem sau" của tài khoản (lấy lúc mở tab Bạn) để biết nút Lưu đang bật hay tắt.
    var accountLater = Set<String>()

    func toggleLater(_ v: Video) {
        let add = !isLater(v.id)
        if let i = d.later.firstIndex(of: v) {
            d.later.remove(at: i)
        } else if add {
            d.later.insert(v, at: 0)
        }
        if Account.shared.signedIn {
            if add { accountLater.insert(v.id) } else { accountLater.remove(v.id) }
            // đồng bộ lên tài khoản YouTube
            Core.shared.call("later_edit", ["id": v.id, "add": add]) { r in
                if case .failure(let e) = r { Core.shared.log("[xem sau] lỗi đồng bộ: \(e.message)") }
            }
        }
        save()
    }

    // MARK: Lọc nội dung

    /// Bỏ những mục bị ẩn hoặc bị chặn theo cài đặt.
    func filter(_ items: [Video], allowShorts: Bool = false) -> [Video] {
        let words = d.blockedWords
        let dismissed = Set(d.dismissedIds)
        return items.filter { v in
            if v.isChannel { return !isBlocked(channelId: v.id) }
            if dismissed.contains(v.id) { return false }
            if isBlocked(channelId: v.channelId) { return false }
            let t = v.title.lowercased()
            if words.contains(where: { t.contains($0) }) { return false }
            if v.isPlaylist { return true }
            if d.hideShorts && !allowShorts && v.short == true { return false }
            if d.hideMembers && v.members == true { return false }
            if d.hideLive && v.live { return false }
            if d.hideWatched, let h = position(of: v.id), h.progress > 0.9 { return false }
            return true
        }
    }
}
