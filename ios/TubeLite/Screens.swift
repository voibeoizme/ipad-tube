import UIKit

// MARK: - Trang chủ

final class HomeController: VideoGridController {
    private enum Source {
        case account, forYou, recent, subs
        case search(q: String, filter: [String: Any])
    }

    private lazy var sources: [(String, Source)] = {
        var list: [(String, Source)] = []
        if Account.shared.signedIn { list.append(("Đề xuất (tài khoản)", .account)) }
        return list + HomeController.baseSources
    }()

    private static let baseSources: [(String, Source)] = [
        ("Dành cho bạn", .forYou),
        ("Mới tải lên", .recent),
        ("Kênh theo dõi", .subs),
        ("Âm nhạc", .search(q: "nhạc", filter: ["type": "video"])),
        ("Trò chơi", .search(q: "gaming", filter: ["type": "video", "date": "week"])),
        ("Tin tức", .search(q: "tin tức", filter: ["type": "video", "date": "day"])),
        ("Công nghệ", .search(q: "công nghệ", filter: ["type": "video", "date": "month"])),
        ("Trực tiếp", .search(q: "live", filter: ["type": "video", "live": true])),
        ("Podcast", .search(q: "podcast", filter: ["type": "video", "length": "long"])),
    ]
    private var chips: ChipBar!
    private var dirty = true
    private var token = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        chips = ChipBar(titles: sources.map { $0.0 })
        chips.onChange = { [weak self] _ in self?.reload() }
        topBar = chips
        Chrome.install(self)
        NotificationCenter.default.addObserver(self, selector: #selector(libChanged), name: .libraryChanged, object: nil)
    }

    @objc private func libChanged() { dirty = true }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if dirty { reload() } else { collection.reloadData() }
    }

    override func actionTapped() {
        if Library.shared.subs.isEmpty && Library.shared.history.isEmpty {
            navigationController?.pushViewController(SearchController(), animated: true)
        } else {
            reload()
        }
    }

    override func reload() {
        dirty = false
        token += 1
        let t = token
        let lib = Library.shared
        items = []
        collection.reloadData()
        let done: (Result<Any, CoreError>, String) -> Void = { [weak self] r, empty in
            guard let self = self, t == self.token else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                var list = Video.list(d["items"])
                if case .recent = self.sources[self.chips.selected].1 {
                    let cutoff = Date().timeIntervalSince1970 - 14 * 86400
                    list = list.filter { ($0.date ?? 0) >= cutoff }
                }
                self.show(list, pager: d["pager"] as? Int, empty: empty)
            case .failure(let e):
                self.showError(e)
            }
        }
        switch sources[chips.selected].1 {
        case .account:
            showLoading()
            Core.shared.call("my_feed", ["which": "home"]) { done($0, "YouTube chưa có đề xuất. Kéo xuống để thử lại.") }
        case .forYou:
            if lib.subs.isEmpty && lib.history.isEmpty && lib.searches.isEmpty {
                show([], pager: nil)
                showMessage("Chào bạn! Hãy tìm vài video hoặc theo dõi kênh.\nTrang này sẽ gợi ý dựa trên những gì bạn xem.", action: "Tìm video")
                return
            }
            showLoading()
            let seeds = lib.history.filter { $0.video.short != true }.prefix(6).map { $0.video.id }
            let watched = lib.history.filter { $0.progress > 0.9 }.map { $0.video.id }
            Core.shared.call("foryou", ["seeds": Array(seeds), "queries": Array(lib.searches.prefix(2)),
                                        "subs": lib.subs.map { $0.id }, "exclude": watched]) { done($0, "Chưa có gợi ý. Kéo xuống để thử lại.") }
        case .recent, .subs:
            if lib.subs.isEmpty {
                show([], pager: nil)
                showMessage("Chưa theo dõi kênh nào.\nMở một kênh rồi bấm “Theo dõi”, hoặc nhập danh sách kênh trong Thư viện › Cài đặt.", action: "Tìm video")
                return
            }
            showLoading()
            Core.shared.call("feed", ["ids": lib.subs.map { $0.id }]) { done($0, "Không có video mới trong 2 tuần qua.") }
        case .search(let q, let filter):
            showLoading()
            var a = filter
            a["q"] = q
            Core.shared.call("search", a) { done($0, "Không có video nào.") }
        }
    }
}

// MARK: - Tìm kiếm

final class SearchController: VideoGridController, UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate {
    private let bar = UISearchBar()
    private var query = ""
    private var filter: [String: Any] = [:]
    private let suggestTable = UITableView(frame: .zero, style: .plain)
    private var suggestions: [String] = []
    private var showingHistory = true
    private var suggestToken = 0

    override func viewDidLoad() {
        allowsRefresh = false
        super.viewDidLoad()
        bar.placeholder = "Tìm trên YouTube hoặc dán link"
        bar.delegate = self
        bar.keyboardAppearance = Theme.dark ? .dark : .light
        bar.autocapitalizationType = .none
        bar.returnKeyType = .search
        if let tf = bar.value(forKey: "searchField") as? UITextField { tf.textColor = Theme.text }
        navigationItem.titleView = bar
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Lọc", style: .plain, target: self, action: #selector(openFilter(_:)))
        collection.keyboardDismissMode = .onDrag
        suggestTable.dataSource = self
        suggestTable.delegate = self
        suggestTable.backgroundColor = Theme.bg
        suggestTable.separatorStyle = .none
        suggestTable.rowHeight = 48
        suggestTable.keyboardDismissMode = .onDrag
        suggestTable.tableFooterView = UIView()
        suggestTable.register(SearchSuggestCell.self, forCellReuseIdentifier: "sg")
        suggestTable.isHidden = true
        view.addSubview(suggestTable)
        showMessage("Gõ từ khoá, hoặc dán link video, kênh, playlist YouTube.")
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        suggestTable.frame = view.bounds
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if items.isEmpty && query.isEmpty { bar.becomeFirstResponder() }
    }

    // Gợi ý & lịch sử tìm kiếm
    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        updateSuggestions(searchBar.text ?? "")
        suggestTable.isHidden = false
    }

    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        suggestTable.isHidden = true
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange text: String) {
        updateSuggestions(text)
    }

    private func updateSuggestions(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces)
        suggestToken += 1
        if q.isEmpty {
            showingHistory = true
            suggestions = Library.shared.searches
            suggestTable.reloadData()
            return
        }
        showingHistory = false
        let local = Library.shared.searches.filter { $0.lowercased().hasPrefix(q.lowercased()) }.prefix(3)
        suggestions = Array(local)
        suggestTable.reloadData()
        let t = suggestToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self, t == self.suggestToken else { return }
            Core.shared.call("suggest", ["q": q]) { [weak self] r in
                guard let self = self, t == self.suggestToken, case .success(let v) = r else { return }
                let remote = (v as? [String] ?? []).filter { s in !local.contains(s) }
                self.suggestions = Array(local) + remote
                self.suggestTable.reloadData()
            }
        }
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        return suggestions.count + (showingHistory && !suggestions.isEmpty ? 1 : 0)
    }

    func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        if ip.row == suggestions.count {
            let c = UITableViewCell(style: .default, reuseIdentifier: nil)
            c.backgroundColor = Theme.bg
            c.textLabel?.text = "Xoá lịch sử tìm kiếm"
            c.textLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            c.textLabel?.textColor = Theme.accent
            return c
        }
        let c = tv.dequeueReusableCell(withIdentifier: "sg", for: ip) as! SearchSuggestCell
        let text = suggestions[ip.row]
        let isHistory = Library.shared.searches.contains(text)
        c.configure(text: text, query: bar.text ?? "", isHistory: isHistory)
        c.onInsert = { [weak self] in
            guard let self = self else { return }
            self.bar.text = text
            self.updateSuggestions(text)
            self.bar.becomeFirstResponder()
        }
        return c
    }

    func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        if ip.row == suggestions.count {
            Library.shared.clearSearches()
            updateSuggestions("")
            return
        }
        bar.text = suggestions[ip.row]
        searchBarSearchButtonClicked(bar)
    }

    func tableView(_ tv: UITableView, canEditRowAt ip: IndexPath) -> Bool {
        return ip.row < suggestions.count && Library.shared.searches.contains(suggestions[ip.row])
    }

    func tableView(_ tv: UITableView, commit style: UITableViewCell.EditingStyle, forRowAt ip: IndexPath) {
        Library.shared.removeSearch(suggestions[ip.row])
        updateSuggestions(bar.text ?? "")
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        let q = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = youtubeID(from: q), q.contains("/") {
            openVideo(Video(id: id, title: ""))
            return
        }
        if !q.contains("/") { Library.shared.addSearch(q) }
        query = q
        reload()
    }

    @objc private func openFilter(_ sender: UIBarButtonItem) {
        let f = SearchFilterController(filter: filter)
        f.onDone = { [weak self] nf in
            self?.filter = nf
            sender.title = nf.isEmpty ? "Lọc" : "Lọc •"
            if !(self?.query.isEmpty ?? true) { self?.reload() }
        }
        let n = DarkNav(rootViewController: f)
        n.modalPresentationStyle = .popover
        n.popoverPresentationController?.barButtonItem = sender
        n.preferredContentSize = CGSize(width: 360, height: 560)
        present(n, animated: true, completion: nil)
    }

    override func reload() {
        guard !query.isEmpty else { refresh.endRefreshing(); return }
        items = []
        collection.reloadData()
        showLoading()
        var a = filter
        a["q"] = query
        Core.shared.call("search", a) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if let t = d["target"] as? [String: Any], let id = t["id"] as? String {
                    self.spinner.stopAnimating()
                    switch t["type"] as? String {
                    case "channel":
                        self.navigationController?.pushViewController(ChannelController(id: id, name: nil), animated: true)
                    case "playlist":
                        self.navigationController?.pushViewController(PlaylistController(id: id, name: nil), animated: true)
                    default:
                        self.openVideo(Video(id: id, title: ""), start: (t["t"] as? NSNumber)?.doubleValue)
                    }
                    return
                }
                self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Không tìm thấy kết quả nào.")
                if let c = d["corrected"] as? String, !c.isEmpty { toast(self, "Đang hiện kết quả cho “\(c)”") }
                self.collection.setContentOffset(.zero, animated: false)
            case .failure(let e):
                self.showError(e)
            }
        }
    }
}

/// Bộ lọc tìm kiếm.
final class SearchFilterController: UITableViewController {
    private var filter: [String: Any]
    var onDone: (([String: Any]) -> Void)?
    private let groups: [(key: String, title: String, options: [(String, String)])] = [
        ("sort", "Sắp xếp", [("", "Liên quan nhất"), ("date", "Mới nhất"), ("views", "Nhiều lượt xem"), ("rating", "Đánh giá cao")]),
        ("date", "Ngày tải lên", [("", "Bất kỳ"), ("hour", "Một giờ qua"), ("day", "Hôm nay"), ("week", "Tuần này"), ("month", "Tháng này"), ("year", "Năm nay")]),
        ("length", "Thời lượng", [("", "Bất kỳ"), ("short", "Dưới 4 phút"), ("medium", "4–20 phút"), ("long", "Trên 20 phút")]),
        ("type", "Loại", [("", "Tất cả"), ("video", "Video"), ("channel", "Kênh"), ("playlist", "Playlist")]),
    ]

    init(filter: [String: Any]) {
        self.filter = filter
        super.init(style: .grouped)
        title = "Bộ lọc"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = Theme.bg
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đặt lại", style: .plain, target: self, action: #selector(resetAll))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(done))
    }

    @objc private func resetAll() { filter = [:]; tableView.reloadData() }

    @objc private func done() {
        onDone?(filter)
        dismiss(animated: true, completion: nil)
    }

    override func numberOfSections(in tv: UITableView) -> Int { return groups.count + 1 }
    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? { return s < groups.count ? groups[s].title : "Đặc điểm" }
    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return s < groups.count ? groups[s].options.count : 2 }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .default, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        c.tintColor = Theme.accent
        if ip.section < groups.count {
            let g = groups[ip.section]
            let o = g.options[ip.row]
            c.textLabel?.text = o.1
            c.accessoryType = ((filter[g.key] as? String) ?? "") == o.0 ? .checkmark : .none
        } else {
            let key = ip.row == 0 ? "live" : "subtitles"
            c.textLabel?.text = ip.row == 0 ? "Đang trực tiếp" : "Có phụ đề"
            c.accessoryType = (filter[key] as? Bool) == true ? .checkmark : .none
        }
        return c
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        if ip.section < groups.count {
            let g = groups[ip.section]
            let v = g.options[ip.row].0
            if v.isEmpty { filter.removeValue(forKey: g.key) } else { filter[g.key] = v }
        } else {
            let key = ip.row == 0 ? "live" : "subtitles"
            if (filter[key] as? Bool) == true { filter.removeValue(forKey: key) } else { filter[key] = true }
        }
        tv.reloadData()
    }
}

// MARK: - Kênh

final class ChannelController: VideoGridController {
    private var channelId: String
    private var name: String?
    private var avatar: String?
    private let tabs = [("videos", "Video"), ("shorts", "Shorts"), ("live", "Trực tiếp"), ("playlists", "Playlist")]
    private var chips: ChipBar!
    private var token = 0

    init(id: String, name: String?) {
        channelId = id
        self.name = name
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        chips = ChipBar(titles: tabs.map { $0.1 })
        chips.onChange = { [weak self] _ in self?.reload() }
        topBar = chips
        updateButton()
        reload()
    }

    private func updateButton() {
        let subbed = Library.shared.isSubscribed(channelId)
        let b = UIBarButtonItem(title: subbed ? "Đã theo dõi ✓" : "Theo dõi", style: subbed ? .plain : .done,
                                target: self, action: #selector(toggleSub))
        b.isEnabled = channelId.count == 24
        navigationItem.rightBarButtonItem = b
    }

    @objc private func toggleSub() {
        Library.shared.toggleSub(Channel(id: channelId, name: name ?? "Kênh", avatar: avatar))
        updateButton()
    }

    override func queue(startingAt index: Int) -> [Video] {
        return tabs[chips.selected].0 == "videos" ? Array(items[index...].prefix(50)) : []
    }

    override func reload() {
        token += 1
        let t = token
        items = []
        collection.reloadData()
        showLoading()
        Core.shared.call("channel", ["id": channelId, "tab": tabs[chips.selected].0]) { [weak self] r in
            guard let self = self, t == self.token else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if let id = d["id"] as? String { self.channelId = id }
                self.name = d["name"] as? String ?? self.name
                self.avatar = d["avatar"] as? String ?? self.avatar
                self.title = self.name
                if let s = (d["subscribers"] as? NSNumber)?.doubleValue {
                    self.title = "\(self.name ?? "") · \(Fmt.subscribers(s))"
                }
                self.updateButton()
                self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Không có gì ở mục này.")
            case .failure(let e):
                self.showError(e)
            }
        }
    }
}

// MARK: - Playlist

final class PlaylistController: VideoGridController {
    private let playlistId: String

    init(id: String, name: String?) {
        playlistId = id
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        applyFilters = false
        super.viewDidLoad()
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "Phát tất cả", style: .done, target: self, action: #selector(playAll)),
            UIBarButtonItem(title: "Trộn", style: .plain, target: self, action: #selector(shuffle)),
        ]
        reload()
    }

    override func queue(startingAt index: Int) -> [Video] { return Array(items[index...]) }

    @objc private func playAll() {
        guard let first = items.first else { return }
        openVideo(first, start: nil, queue: items)
    }

    @objc private func shuffle() {
        let q = items.shuffled()
        guard let first = q.first else { return }
        openVideo(first, start: nil, queue: q)
    }

    override func reload() {
        showLoading()
        Core.shared.call("playlist", ["id": playlistId]) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if let n = d["name"] as? String {
                    self.title = n + ((d["count"] as? NSNumber).map { " · \($0.intValue) video" } ?? "")
                }
                self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Playlist trống.")
            case .failure(let e):
                self.showError(e)
            }
        }
    }
}

// MARK: - Danh sách kênh đang theo dõi

final class SubscriptionsController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = Theme.bg
        tableView.separatorColor = Theme.line
        tableView.rowHeight = 64
        tableView.tableFooterView = UIView()
        navigationItem.rightBarButtonItem = editButtonItem
        let rc = UIRefreshControl()
        rc.tintColor = Theme.sub
        rc.addTarget(self, action: #selector(pullSync(_:)), for: .valueChanged)
        refreshControl = rc
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .libraryChanged, object: nil)
    }

    @objc private func changed() {
        tableView.reloadData()
        tableView.backgroundView = Library.shared.subs.isEmpty ? emptyLabel() : nil
    }

    /// Kéo xuống: lấy lại danh sách kênh từ tài khoản Google.
    @objc private func pullSync(_ rc: UIRefreshControl) {
        guard Account.shared.signedIn else {
            rc.endRefreshing()
            return
        }
        Account.shared.syncChannels { [weak self] r in
            rc.endRefreshing()
            guard let self = self else { return }
            self.changed()
            switch r {
            case .success(let x): toast(self, x.added > 0 ? "Đã thêm \(x.added) kênh từ tài khoản" : "Đã cập nhật (\(x.total) kênh)")
            case .failure(let e): toast(self, "Lỗi: \(e.message)")
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
        tableView.backgroundView = Library.shared.subs.isEmpty ? emptyLabel() : nil
    }

    private func emptyLabel() -> UIView {
        let l = UILabel()
        l.text = Account.shared.signedIn
            ? "Đang lấy kênh đăng ký từ tài khoản…\nKéo xuống để thử lại."
            : "Chưa theo dõi kênh nào.\nĐăng nhập (ảnh tài khoản góc trên) để tự lấy kênh đăng ký."
        l.numberOfLines = 0
        l.textColor = Theme.sub
        l.textAlignment = .center
        return l
    }

    override func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { return Library.shared.subs.count }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = tv.dequeueReusableCell(withIdentifier: "ch") ?? UITableViewCell(style: .default, reuseIdentifier: "ch")
        let ch = Library.shared.subs[ip.row]
        c.backgroundColor = Theme.bg
        c.textLabel?.text = ch.name
        c.textLabel?.textColor = Theme.text
        c.accessoryType = .disclosureIndicator
        c.imageView?.image = placeholder
        c.imageView?.layer.cornerRadius = 22
        c.imageView?.clipsToBounds = true
        let tag = ch.id
        c.accessibilityIdentifier = tag
        ImageLoader.shared.load(Core.shared.imageURL(ch.avatar)) { img in
            guard let img = img, c.accessibilityIdentifier == tag else { return }
            c.imageView?.image = img.resized(to: CGSize(width: 44, height: 44))
            c.setNeedsLayout()
        }
        let sel = UIView()
        sel.backgroundColor = Theme.card
        c.selectedBackgroundView = sel
        return c
    }

    private lazy var placeholder: UIImage = {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 44, height: 44))
        return r.image { _ in
            Theme.card.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 44, height: 44)).fill()
        }
    }()

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let ch = Library.shared.subs[ip.row]
        navigationController?.pushViewController(ChannelController(id: ch.id, name: ch.name), animated: true)
    }

    override func tableView(_ tv: UITableView, commit style: UITableViewCell.EditingStyle, forRowAt ip: IndexPath) {
        guard style == .delete else { return }
        Library.shared.removeSub(at: ip.row)
    }

    override func tableView(_ tv: UITableView, titleForDeleteConfirmationButtonForRowAt ip: IndexPath) -> String? {
        return "Bỏ theo dõi"
    }
}

extension UIImage {
    func resized(to size: CGSize) -> UIImage {
        return UIGraphicsImageRenderer(size: size).image { _ in self.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

// MARK: - Thư viện: lịch sử + xem sau

final class LibraryController: VideoGridController {
    private let seg = UISegmentedControl(items: ["Lịch sử", "Xem sau", "Đã tải"])

    override func viewDidLoad() {
        allowsRefresh = false
        applyFilters = false
        super.viewDidLoad()
        seg.selectedSegmentIndex = 0
        seg.addTarget(self, action: #selector(segChanged), for: .valueChanged)
        seg.frame.size.width = 300
        navigationItem.titleView = seg
        let gear = ToolButton(image: Icons.gear()) { [weak self] in self?.openSettings() }
        Chrome.install(self, logo: false, extra: [UIBarButtonItem(customView: gear)])
        NotificationCenter.default.addObserver(self, selector: #selector(reloadLocal), name: .libraryChanged, object: nil)
    }

    @objc private func segChanged() {
        if seg.selectedSegmentIndex == 2 {
            seg.selectedSegmentIndex = 0
            navigationController?.pushViewController(DownloadsController(), animated: true)
        }
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // lúc này view chưa vào cửa sổ (window == nil) nên không qua reloadLocal
        reload()
    }

    @objc private func reloadLocal() {
        // đang ẩn (ví dụ đang xem video): không tải lại từ tài khoản liên tục
        if Account.shared.signedIn && view.window == nil { return }
        reload()
    }

    override func queue(startingAt index: Int) -> [Video] {
        return seg.selectedSegmentIndex == 1 ? Array(items[index...]) : []
    }

    private var token = 0

    /// Đã đăng nhập: Lịch sử và Xem sau lấy từ tài khoản YouTube (khớp với YouTube),
    /// chưa đăng nhập thì dùng danh sách lưu trong máy.
    override func reload() {
        let lib = Library.shared
        let which = seg.selectedSegmentIndex
        token += 1
        let t = token
        if Account.shared.signedIn {
            if items.isEmpty { showLoading() }
            Core.shared.call("my_feed", ["which": which == 0 ? "history" : "later"]) { [weak self] r in
                guard let self = self, t == self.token else { return }
                switch r {
                case .success(let v):
                    let d = v as? [String: Any] ?? [:]
                    let list = Video.list(d["items"])
                    if which == 1 { lib.accountLater = Set(list.map { $0.id }) }
                    self.show(list, pager: d["pager"] as? Int,
                              empty: which == 0 ? "Lịch sử xem trên tài khoản đang trống." : "Danh sách Xem sau trên tài khoản đang trống.")
                case .failure(let e):
                    Core.shared.log("[bạn] không tải được từ tài khoản: \(e.message)")
                    self.showLocal(which)
                    toast(self, "Không tải được từ tài khoản (\(e.message)), đang hiện bản trong máy")
                }
            }
            return
        }
        showLocal(which)
    }

    private func showLocal(_ which: Int) {
        let lib = Library.shared
        if which == 0 {
            show(lib.history.map { $0.video }, pager: nil,
                 empty: lib.pauseHistory ? "Đang tạm dừng lưu lịch sử (bật lại trong Cài đặt)." : "Chưa xem video nào.")
        } else {
            show(lib.later, pager: nil, empty: "Danh sách Xem sau đang trống.\nGiữ lâu một video để thêm vào.")
        }
    }

    override func extraActions(for v: Video) -> [UIAlertAction] {
        guard seg.selectedSegmentIndex == 0 else { return [] }
        return [UIAlertAction(title: "Xoá khỏi lịch sử", style: .destructive) { _ in Library.shared.removeHistory(v.id) }]
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(SettingsController(style: .grouped), animated: true)
    }

    @objc private func openAccount() { Account.open(from: navigationController) }
}

private final class SearchSuggestCell: UITableViewCell {
    private let iconView = UIImageView()
    private let label = UILabel()
    private let insertBtn = UIButton(type: .custom)
    var onInsert: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.bg
        let sel = UIView()
        sel.backgroundColor = Theme.card
        selectedBackgroundView = sel

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Theme.text
        label.font = UIFont.systemFont(ofSize: 15.5)
        label.textColor = Theme.text
        insertBtn.setImage(Icons.arrowUpLeft(), for: .normal)
        insertBtn.tintColor = Theme.sub
        insertBtn.addTarget(self, action: #selector(insertTap), for: .touchUpInside)
        [iconView, label, insertBtn].forEach { contentView.addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func insertTap() { onInsert?() }

    func configure(text: String, query: String, isHistory: Bool) {
        iconView.image = isHistory ? Icons.history() : Icons.search()
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let lower = text.lowercased()
        if !q.isEmpty, lower.hasPrefix(q), text.count > q.count {
            let a = NSMutableAttributedString(string: String(text.prefix(q.count)), attributes: [
                .font: UIFont.systemFont(ofSize: 15.5, weight: .regular),
                .foregroundColor: Theme.text,
            ])
            a.append(NSAttributedString(string: String(text.dropFirst(q.count)), attributes: [
                .font: UIFont.systemFont(ofSize: 15.5, weight: .semibold),
                .foregroundColor: Theme.text,
            ]))
            label.attributedText = a
        } else {
            label.attributedText = nil
            label.text = text
            label.font = UIFont.systemFont(ofSize: 15.5, weight: isHistory ? .regular : .medium)
            label.textColor = Theme.text
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        iconView.frame = CGRect(x: 16, y: (h - 20) / 2, width: 20, height: 20)
        insertBtn.frame = CGRect(x: w - 48, y: 0, width: 44, height: h)
        label.frame = CGRect(x: 52, y: 0, width: max(0, insertBtn.frame.minX - 58), height: h)
    }
}
