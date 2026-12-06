import UIKit

/// Tab "Kênh đăng ký" kiểu YouTube: hàng ảnh kênh ở trên, bên dưới là video mới nhất
/// của tất cả kênh đã theo dõi, xếp thuần từ mới đến cũ theo ngày đăng RSS; chỉ dùng
/// bảng tin tài khoản (`FEsubscriptions`) khi chưa có danh sách kênh hoặc RSS trống.
final class SubsFeedController: VideoGridController {
    private let strip = ChannelStrip()
    private var dirty = true
    private var token = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        strip.onChannel = { [weak self] c in
            self?.navigationController?.pushViewController(ChannelController(id: c.id, name: c.name), animated: true)
        }
        strip.onAll = { [weak self] in
            let vc = SubscriptionsController()
            vc.title = "Tất cả kênh"
            self?.navigationController?.pushViewController(vc, animated: true)
        }
        topBarHeight = 104
        topBar = strip
        Chrome.install(self, logo: true)
        NotificationCenter.default.addObserver(self, selector: #selector(libChanged), name: .libraryChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(libChanged), name: .accountChanged, object: nil)
    }

    @objc private func libChanged() {
        strip.set(Library.shared.subs)
        dirty = true
        if view.window != nil { reload() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        strip.set(Library.shared.subs)
        if dirty { reload() } else { collection.reloadData() }
    }

    override func actionTapped() {
        if !Account.shared.signedIn && Library.shared.subs.isEmpty {
            Account.open(from: navigationController)
        } else {
            reload()
        }
    }

    override func reload() {
        dirty = false
        token += 1
        let t = token
        let subs = Library.shared.subs
        if !Account.shared.signedIn && subs.isEmpty {
            show([], pager: nil)
            showMessage("Chưa có kênh đăng ký.\nĐăng nhập để tự lấy kênh từ tài khoản, hoặc mở một kênh rồi bấm “Theo dõi”.", action: "Đăng nhập")
            return
        }
        showLoading()
        var avatarById: [String: String] = [:]
        for c in subs {
            if let a = c.avatar, !a.isEmpty { avatarById[c.id] = a }
        }
        let fromAccount = { [weak self] in
            guard let self = self else { return }
            Core.shared.call("my_feed", ["which": "subs"]) { [weak self] r in
                guard let self = self, t == self.token else { return }
                switch r {
                case .success(let v):
                    let d = v as? [String: Any] ?? [:]
                    let list = Video.list(d["items"]).filter { $0.isVideo }
                    self.show(list, pager: d["pager"] as? Int, empty: "Chưa có video mới.")
                case .failure(let e):
                    self.showError(e)
                }
            }
        }
        guard !subs.isEmpty else { fromAccount(); return }
        Core.shared.call("feed", ["ids": subs.map { $0.id }]) { [weak self] r in
            guard let self = self, t == self.token else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                var list = Video.list(d["items"])
                for i in list.indices {
                    if (list[i].avatar ?? "").isEmpty, let cid = list[i].channelId, let av = avatarById[cid] {
                        list[i].avatar = av
                    }
                }
                if list.isEmpty && Account.shared.signedIn {
                    fromAccount()
                } else {
                    self.show(list, pager: nil, empty: "Chưa có video mới.")
                }
            case .failure(let e):
                if Account.shared.signedIn {
                    fromAccount()
                } else {
                    self.showError(e)
                }
            }
        }
    }
}

/// Hàng ảnh kênh cuộn ngang, cuối hàng là nút "Tất cả".
final class ChannelStrip: UIView {
    private let scroll = UIScrollView()
    private let allButton = UIButton(type: .system)
    private var views: [UIView] = []
    private var channels: [Channel] = []
    var onChannel: ((Channel) -> Void)?
    var onAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.bg
        scroll.showsHorizontalScrollIndicator = false
        addSubview(scroll)
        allButton.setTitle("Tất cả", for: .normal)
        allButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        allButton.tintColor = UIColor(hex: 0x3ea6ff)
        allButton.backgroundColor = Theme.bg
        allButton.addTarget(self, action: #selector(all), for: .touchUpInside)
        addSubview(allButton)
        let line = UIView()
        line.backgroundColor = Theme.line
        line.tag = 99
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func all() { onAll?() }

    func set(_ list: [Channel]) {
        guard list.map({ $0.id }) != channels.map({ $0.id }) else { return }
        channels = list
        views.forEach { $0.removeFromSuperview() }
        views = list.enumerated().map { i, c in
            let b = UIButton(type: .custom)
            b.tag = i
            b.addTarget(self, action: #selector(tap(_:)), for: .touchUpInside)
            let img = UIImageView(frame: CGRect(x: 8, y: 0, width: 56, height: 56))
            img.layer.cornerRadius = 28
            img.clipsToBounds = true
            img.contentMode = .scaleAspectFill
            img.backgroundColor = VideoCell.color(for: c.id)
            img.isUserInteractionEnabled = false
            let ini = UILabel(frame: img.bounds)
            ini.text = c.name.first.map { String($0).uppercased() }
            ini.textColor = .white
            ini.textAlignment = .center
            ini.font = UIFont.systemFont(ofSize: 22, weight: .semibold)
            img.addSubview(ini)
            if let a = c.avatar, !a.isEmpty {
                img.setRemote(Core.shared.imageURL(a))
            }
            let l = UILabel(frame: CGRect(x: 0, y: 60, width: 72, height: 16))
            l.text = c.name
            l.font = UIFont.systemFont(ofSize: 11)
            l.textColor = Theme.sub
            l.textAlignment = .center
            l.isUserInteractionEnabled = false
            b.addSubview(img)
            b.addSubview(l)
            scroll.addSubview(b)
            return b
        }
        setNeedsLayout()
    }

    @objc private func tap(_ b: UIButton) {
        guard b.tag < channels.count else { return }
        onChannel?(channels[b.tag])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        allButton.sizeToFit()
        let aw = allButton.bounds.width + 32
        allButton.frame = CGRect(x: bounds.width - aw, y: 0, width: aw, height: bounds.height - 1)
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width - aw, height: bounds.height - 1)
        var x: CGFloat = 12
        for v in views {
            v.frame = CGRect(x: x, y: 12, width: 72, height: 80)
            x += 80
        }
        scroll.contentSize = CGSize(width: x + 8, height: scroll.bounds.height)
        viewWithTag(99)?.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1 / UIScreen.main.scale)
    }
}
