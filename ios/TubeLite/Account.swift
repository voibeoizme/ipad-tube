import UIKit

extension Notification.Name {
    static let accountChanged = Notification.Name("tube.accountChanged")
}

/// Trạng thái đăng nhập tài khoản Google (mã đăng nhập do lõi Rust giữ).
final class Account {
    static let shared = Account()
    private let ud = UserDefaults.standard
    /// Đã đăng nhập và không ở chế độ Ẩn danh.
    var signedIn: Bool { return stored && !incognito }
    /// Có tài khoản đã đăng nhập (kể cả đang Ẩn danh).
    private(set) var stored: Bool
    /// Ẩn danh (chỉ trong lần mở app này, như Stream Tube 1.0.5): ẩn tài khoản,
    /// không lưu lịch sử xem / tìm kiếm, không báo lịch sử lên YouTube.
    private(set) var incognito = false

    func setIncognito(_ on: Bool) {
        guard on != incognito else { return }
        incognito = on
        NotificationCenter.default.post(name: .accountChanged, object: nil)
    }
    private(set) var name: String?
    private(set) var avatar: String?

    private init() {
        stored = ud.bool(forKey: "account.signedIn")
        name = ud.string(forKey: "account.name")
        avatar = ud.string(forKey: "account.avatar")
    }

    /// Hỏi lõi xem còn đăng nhập không (lúc mở app).
    func check() {
        Core.shared.call("auth_status") { r in
            guard case .success(let v) = r, let d = v as? [String: Any] else { return }
            self.apply(d["signedIn"] as? Bool ?? false, d["account"] as? [String: Any])
        }
    }

    func apply(_ on: Bool, _ acc: [String: Any]?) {
        let changed = on != stored
        stored = on
        if on {
            if let n = acc?["name"] as? String { name = n }
            if let a = acc?["avatar"] as? String { avatar = a }
        } else {
            name = nil
            avatar = nil
        }
        ud.set(on, forKey: "account.signedIn")
        ud.set(name, forKey: "account.name")
        ud.set(avatar, forKey: "account.avatar")
        if changed { NotificationCenter.default.post(name: .accountChanged, object: nil) }
        if on && !synced { syncChannels() }
    }

    private var synced = false

    /// Tự lấy danh sách kênh đăng ký của tài khoản vào mục Kênh đăng ký (mỗi lần mở app).
    func syncChannels(done: ((Result<(added: Int, total: Int), CoreError>) -> Void)? = nil) {
        synced = true
        Core.shared.call("my_channels") { r in
            switch r {
            case .success(let v):
                let list = (v as? [[String: Any]] ?? []).compactMap { d -> Channel? in
                    guard let id = d["id"] as? String else { return nil }
                    return Channel(id: id, name: d["title"] as? String ?? "Kênh", avatar: d["avatar"] as? String)
                }
                let n = Library.shared.addSubs(list)
                if n > 0 { NotificationCenter.default.post(name: .libraryChanged, object: nil) }
                Core.shared.log("[account] đồng bộ kênh: \(list.count) kênh, thêm \(n)")
                done?(.success((n, list.count)))
            case .failure(let e):
                Core.shared.log("[account] đồng bộ kênh lỗi: \(e.message)")
                self.synced = false
                done?(.failure(e))
            }
        }
    }

    /// Mở màn hình tài khoản (đã đăng nhập) hoặc màn hình đăng nhập.
    static func open(from nav: UINavigationController?) {
        if shared.incognito {
            let a = UIAlertController(title: "Đang ở chế độ Ẩn danh",
                                      message: "Lịch sử xem và tìm kiếm không được lưu. Tài khoản tạm ẩn.", preferredStyle: .actionSheet)
            a.addAction(UIAlertAction(title: "Tắt Ẩn danh", style: .default) { _ in shared.setIncognito(false) })
            a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
            if let pop = a.popoverPresentationController, let v = nav?.topViewController?.navigationItem.rightBarButtonItems?.first {
                pop.barButtonItem = v
            } else if let pop = a.popoverPresentationController, let view = nav?.view {
                pop.sourceView = view
                pop.sourceRect = CGRect(x: view.bounds.maxX - 40, y: 60, width: 1, height: 1)
            }
            nav?.present(a, animated: true)
            return
        }
        let vc: UIViewController = shared.signedIn ? AccountController(style: .grouped) : LoginController()
        nav?.pushViewController(vc, animated: true)
    }
}

// MARK: - Đăng nhập bằng mã (giống Stream Tube: youtube.com/activate)

final class LoginController: UIViewController {
    private let stack = UIStackView()
    private let info = UILabel()
    private let codeLabel = UILabel()
    private let status = UILabel()
    private let openButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private let newButton = UIButton(type: .system)
    private let incognitoButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .whiteLarge)
    private var url: URL?
    private var code = ""
    private var timer: Timer?
    private var interval: Double = 5
    private var token = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Đăng nhập Google"
        view.backgroundColor = Theme.bg
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -30),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
        ])
        info.numberOfLines = 0
        info.textColor = Theme.text
        info.font = UIFont.systemFont(ofSize: 17)
        info.text = """
        Đăng nhập để xem trang chủ đề xuất riêng, video mới từ kênh bạn đăng ký, lịch sử, video đã thích, playlist, \
        và để video ít bị YouTube chặn hơn.

        1. Bấm “Mở trang đăng nhập” (hoặc trên điện thoại vào youtube.com/activate).
        2. Nhập mã bên dưới, chọn tài khoản rồi bấm Cho phép.
        3. Quay lại app: việc đăng nhập tự hoàn tất.
        """
        codeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 44, weight: .bold)
        codeLabel.textColor = Theme.text
        codeLabel.textAlignment = .center
        status.numberOfLines = 0
        status.textAlignment = .center
        status.textColor = Theme.sub
        status.font = UIFont.systemFont(ofSize: 15)
        for (b, t, a) in [(openButton, "Mở trang đăng nhập", #selector(openPage)),
                          (copyButton, "Sao chép mã", #selector(copyCode)),
                          (newButton, "Lấy mã mới", #selector(start))] {
            b.setTitle(t, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
            b.addTarget(self, action: a, for: .touchUpInside)
        }
        openButton.backgroundColor = Theme.accent
        openButton.setTitleColor(.white, for: .normal)
        openButton.layer.cornerRadius = 10
        openButton.contentEdgeInsets = UIEdgeInsets(top: 12, left: 26, bottom: 12, right: 26)
        spinner.color = Theme.sub
        spinner.hidesWhenStopped = true
        let row = UIStackView(arrangedSubviews: [copyButton, newButton])
        row.spacing = 28
        incognitoButton.setTitle("Bật Ẩn danh (không lưu lịch sử)", for: .normal)
        incognitoButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        incognitoButton.setTitleColor(Theme.sub, for: .normal)
        incognitoButton.addTarget(self, action: #selector(enableIncognito), for: .touchUpInside)
        [info, spinner, codeLabel, openButton, row, incognitoButton, status].forEach { stack.addArrangedSubview($0) }
        stack.setCustomSpacing(26, after: info)
        start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent {
            timer?.invalidate()
            token += 1
        }
    }

    @objc private func start() {
        timer?.invalidate()
        token += 1
        let t = token
        spinner.startAnimating()
        codeLabel.text = " "
        status.text = "Đang lấy mã…"
        openButton.isEnabled = false
        Core.shared.call("auth_start") { [weak self] r in
            guard let self = self, t == self.token else { return }
            self.spinner.stopAnimating()
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.code = d["code"] as? String ?? ""
                self.url = URL(string: d["url"] as? String ?? "")
                self.interval = max(3, (d["interval"] as? NSNumber)?.doubleValue ?? 5)
                self.codeLabel.text = self.code
                self.openButton.isEnabled = true
                self.status.text = "Đang chờ bạn cho phép…"
                self.schedulePoll()
            case .failure(let e):
                self.status.text = "Không lấy được mã: \(e.message)"
            }
        }
    }

    private func schedulePoll() {
        let t = token
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self = self, t == self.token else { return }
            self.poll()
        }
    }

    private func poll() {
        let t = token
        Core.shared.call("auth_poll") { [weak self] r in
            guard let self = self, t == self.token else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                if d["done"] as? Bool == true {
                    let acc = d["account"] as? [String: Any]
                    self.status.text = "Đã đăng nhập: \(acc?["name"] as? String ?? "")"
                    self.token += 1
                    Account.shared.apply(true, acc)
                } else {
                    self.schedulePoll()
                }
            case .failure(let e):
                let m = e.message.lowercased()
                if m.contains("expired") || m.contains("hết hạn") {
                    self.status.text = "Mã đã hết hạn. Bấm “Lấy mã mới”."
                } else if m.contains("denied") {
                    self.status.text = "Bạn đã từ chối. Bấm “Lấy mã mới” để thử lại."
                } else {
                    // lỗi mạng tạm thời: hỏi lại sau
                    self.status.text = "Đang chờ bạn cho phép… (\(e.message))"
                    self.schedulePoll()
                }
            }
        }
    }

    @objc private func openPage() {
        guard let u = url else { return }
        UIPasteboard.general.string = code
        UIApplication.shared.open(u, options: [:], completionHandler: nil)
    }

    @objc private func copyCode() {
        UIPasteboard.general.string = code
        toast(self, "Đã sao chép mã \(code)")
    }

    @objc private func enableIncognito() {
        Account.shared.setIncognito(true)
        navigationController?.popViewController(animated: true)
    }
}

// MARK: - Tài khoản đã đăng nhập

final class AccountController: UITableViewController {
    private let rows: [(String, String, [String: Any])] = [
        ("Đề xuất cho bạn", "my_feed", ["which": "home"]),
        ("Video mới từ kênh đăng ký", "my_feed", ["which": "subs"]),
        ("Lịch sử xem", "my_feed", ["which": "history"]),
        ("Video đã thích", "my_feed", ["which": "liked"]),
        ("Xem sau", "my_feed", ["which": "later"]),
        ("Âm nhạc cho bạn", "my_feed", ["which": "music"]),
        ("Playlist của bạn", "my_playlists", [:]),
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Account.shared.name ?? "Tài khoản"
        tableView.backgroundColor = Theme.bg
        tableView.separatorColor = Theme.line
    }

    override func numberOfSections(in tv: UITableView) -> Int { return 4 }

    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        return s == 0 ? rows.count : 1
    }

    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? {
        return s == 0 ? "Đã đăng nhập: \(Account.shared.name ?? "")" : nil
    }

    override func tableView(_ tv: UITableView, titleForFooterInSection s: Int) -> String? {
        return s == 1 ? "Thêm các kênh bạn đăng ký trên YouTube vào danh sách Kênh của app. Từ giờ bấm Theo dõi / Bỏ theo dõi trong app cũng đổi luôn trên tài khoản." : nil
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .default, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        switch ip.section {
        case 0:
            c.textLabel?.text = rows[ip.row].0
            c.accessoryType = .disclosureIndicator
        case 1:
            c.textLabel?.text = "Nhập kênh đã đăng ký vào app"
            c.textLabel?.textColor = Theme.accent
        case 2:
            c.textLabel?.text = "Bật Ẩn danh (không lưu lịch sử)"
            c.textLabel?.textColor = Theme.accent
        default:
            c.textLabel?.text = "Đăng xuất"
            c.textLabel?.textColor = .systemRed
        }
        return c
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        switch ip.section {
        case 0:
            let r = rows[ip.row]
            navigationController?.pushViewController(AccountFeedController(title: r.0, method: r.1, args: r.2), animated: true)
        case 1:
            importChannels()
        case 2:
            Account.shared.setIncognito(true)
            navigationController?.popViewController(animated: true)
        default:
            let a = UIAlertController(title: "Đăng xuất tài khoản Google?", message: nil, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
            a.addAction(UIAlertAction(title: "Đăng xuất", style: .destructive) { _ in
                Core.shared.call("auth_logout") { _ in Account.shared.apply(false, nil) }
            })
            present(a, animated: true)
        }
    }

    private func importChannels() {
        toast(self, "Đang lấy danh sách kênh…")
        Account.shared.syncChannels { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let x): toast(self, "Đã thêm \(x.added) kênh mới (tài khoản có \(x.total) kênh)")
            case .failure(let e): toast(self, "Lỗi: \(e.message)")
            }
        }
    }
}

/// Lưới video lấy từ tài khoản (trang chủ, lịch sử, đã thích, playlist…).
final class AccountFeedController: VideoGridController {
    private let method: String
    private let args: [String: Any]

    init(title: String, method: String, args: [String: Any]) {
        self.method = method
        self.args = args
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isList: Bool {
        return method == "my_playlist" || ["liked", "later"].contains(args["which"] as? String ?? "")
    }

    override func viewDidLoad() {
        applyFilters = method != "my_playlist" && args["which"] as? String != "history"
        super.viewDidLoad()
        if isList {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Phát tất cả", style: .done, target: self, action: #selector(playAll))
        }
        reload()
    }

    @objc private func playAll() {
        guard let first = items.first else { return }
        openVideo(first, start: nil, queue: items)
    }

    override func queue(startingAt index: Int) -> [Video] {
        return isList ? Array(items[index...]) : []
    }

    override func open(_ v: Video, index: Int) {
        if v.isPlaylist {
            navigationController?.pushViewController(
                AccountFeedController(title: v.title, method: "my_playlist", args: ["id": v.id]), animated: true)
        } else {
            super.open(v, index: index)
        }
    }

    override func reload() {
        showLoading()
        Core.shared.call(method, args) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                if let arr = v as? [Any] {
                    self.show(Video.list(arr), pager: nil, empty: "Chưa có gì ở đây.")
                } else {
                    let d = v as? [String: Any] ?? [:]
                    self.show(Video.list(d["items"]), pager: d["pager"] as? Int, empty: "Chưa có gì ở đây.")
                }
            case .failure(let e):
                self.showError(e)
            }
        }
    }
}
