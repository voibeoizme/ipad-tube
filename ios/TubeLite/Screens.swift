import UIKit

// MARK: - Trang chủ: video mới của các kênh đang theo dõi

final class HomeController: VideoGridController {
    private var dirty = true

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(pulled))
        NotificationCenter.default.addObserver(self, selector: #selector(libChanged), name: .libraryChanged, object: nil)
    }

    @objc private func libChanged() { dirty = true }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if dirty { reload() } else { collection.reloadData() } // cập nhật thanh tiến độ đã xem
    }

    override func actionTapped() {
        if Library.shared.subs.isEmpty {
            tabBarController?.selectedIndex = 1
        } else {
            reload()
        }
    }

    override func reload() {
        dirty = false
        let subs = Library.shared.subs
        if subs.isEmpty {
            show([], pager: nil)
            showMessage("Chưa theo dõi kênh nào.\nHãy tìm video, mở kênh rồi bấm “Theo dõi”. Video mới của các kênh sẽ hiện ở đây.", action: "Tìm video")
            return
        }
        showLoading()
        Core.shared.call("feed", ["ids": subs.map { $0.id }]) { [weak self] r in
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self?.show(Video.list(d["items"]), pager: nil, empty: "Chưa lấy được video mới. Kéo xuống để thử lại.")
            case .failure(let e):
                self?.showError(e)
            }
        }
    }
}

// MARK: - Tìm kiếm

final class SearchController: VideoGridController, UISearchBarDelegate {
    private let bar = UISearchBar()
    private var query = ""

    override func viewDidLoad() {
        allowsRefresh = false
        super.viewDidLoad()
        bar.placeholder = "Tìm trên YouTube hoặc dán link"
        bar.delegate = self
        bar.keyboardAppearance = .dark
        bar.autocapitalizationType = .none
        bar.returnKeyType = .search
        if let tf = bar.value(forKey: "searchField") as? UITextField { tf.textColor = Theme.text }
        navigationItem.titleView = bar
        showMessage("Gõ từ khoá, hoặc dán link video/kênh YouTube.")
        collection.keyboardDismissMode = .onDrag
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if items.isEmpty && query.isEmpty { bar.becomeFirstResponder() }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        let q = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = youtubeID(from: q), q.contains("/") {
            openVideo(Video(id: id, title: ""))
            return
        }
        query = q
        reload()
    }

    override func reload() {
        guard !query.isEmpty else { refresh.endRefreshing(); return }
        items = []
        collection.reloadData()
        showLoading()
        Core.shared.call("search", ["q": query]) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if let t = d["target"] as? [String: Any], let id = t["id"] as? String {
                    self.spinner.stopAnimating()
                    if t["type"] as? String == "channel" {
                        self.navigationController?.pushViewController(ChannelController(id: id, name: nil), animated: true)
                    } else {
                        self.openVideo(Video(id: id, title: ""), start: (t["t"] as? NSNumber)?.doubleValue)
                    }
                    return
                }
                self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Không tìm thấy video nào.")
                self.collection.setContentOffset(.zero, animated: false)
            case .failure(let e):
                self.showError(e)
            }
        }
    }
}

// MARK: - Kênh

final class ChannelController: VideoGridController {
    private var channelId: String
    private var name: String?
    private var avatar: String?

    init(id: String, name: String?) {
        channelId = id
        self.name = name
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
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

    override func reload() {
        showLoading()
        Core.shared.call("channel", ["id": channelId]) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if let id = d["id"] as? String { self.channelId = id }
                self.name = d["name"] as? String ?? self.name
                self.avatar = d["avatar"] as? String
                self.title = self.name
                if let s = (d["subscribers"] as? NSNumber)?.doubleValue {
                    self.navigationItem.prompt = nil
                    self.title = "\(self.name ?? "") · \(Fmt.subscribers(s))"
                }
                self.updateButton()
                self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Kênh chưa có video.")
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
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .libraryChanged, object: nil)
    }

    @objc private func changed() { tableView.reloadData() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
        tableView.backgroundView = Library.shared.subs.isEmpty ? emptyLabel() : nil
    }

    private func emptyLabel() -> UIView {
        let l = UILabel()
        l.text = "Chưa theo dõi kênh nào"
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
    private let seg = UISegmentedControl(items: ["Lịch sử", "Xem sau"])

    override func viewDidLoad() {
        allowsRefresh = false
        super.viewDidLoad()
        seg.selectedSegmentIndex = 0
        seg.addTarget(self, action: #selector(reloadLocal), for: .valueChanged)
        seg.frame.size.width = 240
        navigationItem.titleView = seg
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Cài đặt", style: .plain, target: self, action: #selector(openSettings))
        NotificationCenter.default.addObserver(self, selector: #selector(reloadLocal), name: .libraryChanged, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadLocal()
    }

    @objc private func reloadLocal() { reload() }

    override func reload() {
        let lib = Library.shared
        if seg.selectedSegmentIndex == 0 {
            show(lib.history.map { $0.video }, pager: nil, empty: "Chưa xem video nào.")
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
}
