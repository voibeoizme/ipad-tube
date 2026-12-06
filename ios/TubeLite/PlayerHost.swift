import UIKit

/// Khung gốc chứa UITabBarController và một trình phát nổi (WatchController) dùng chung,
/// cho phép thu nhỏ video thành khung nổi hình chữ nhật ở góc dưới phải như YouTube.
final class RootController: UIViewController, UIGestureRecognizerDelegate {
    static weak var shared: RootController?
    static let miniInfoHeight: CGFloat = 54

    let tabs = UITabBarController()
    private let watchHost = UIView()
    private var watch: WatchController?
    private(set) var isMinimized = false
    private var miniOnLeft = false
    private lazy var miniPan: UIPanGestureRecognizer = {
        let g = UIPanGestureRecognizer(target: self, action: #selector(handleMiniPan(_:)))
        g.delegate = self
        g.isEnabled = false
        return g
    }()

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return Theme.dark ? .lightContent : .default
    }

    var selectedNav: UINavigationController? {
        return tabs.selectedViewController as? UINavigationController
    }

    var currentVideoId: String? {
        return watch?.currentVideoId
    }

    init(selectedTab: Int) {
        super.init(nibName: nil, bundle: nil)
        RootController.shared = self
        tabs.viewControllers = [
            nav(HomeController(), title: "Trang chủ", icon: Icons.home()),
            nav(SubsFeedController(), title: "Kênh đăng ký", icon: Icons.people()),
            nav(LibraryController(), title: "Bạn", icon: Icons.library()),
        ]
        tabs.selectedIndex = min(max(selectedTab, 0), (tabs.viewControllers?.count ?? 1) - 1)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func nav(_ vc: UIViewController, title: String, icon: UIImage) -> UINavigationController {
        vc.title = title
        let n = DarkNav(rootViewController: vc)
        n.tabBarItem = UITabBarItem(title: title, image: icon, selectedImage: nil)
        return n
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        addChild(tabs)
        tabs.view.frame = view.bounds
        tabs.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(tabs.view)
        tabs.didMove(toParent: self)

        watchHost.backgroundColor = .clear
        watchHost.addGestureRecognizer(miniPan)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        tabs.view.frame = view.bounds
        if watch != nil && miniPan.state == .possible {
            let target = isMinimized ? miniFrame() : view.bounds
            watchHost.frame = target
            if isMinimized {
                watchHost.layer.shadowPath = UIBezierPath(roundedRect: watchHost.bounds, cornerRadius: 12).cgPath
            }
        }
    }

    private func miniFrame() -> CGRect {
        let margin: CGFloat = 14
        let safeL = view.safeAreaInsets.left
        let safeR = view.safeAreaInsets.right
        let maxW = max(200, view.bounds.width - safeL - safeR - margin * 2)
        let preferredW: CGFloat = view.bounds.width >= 900 ? 336 : 288
        let w = min(preferredW, maxW)
        let videoH = round(w * 9 / 16)
        let h = videoH + RootController.miniInfoHeight
        let tabTop = tabs.tabBar.frame.minY > 0
            ? tabs.tabBar.frame.minY
            : (view.bounds.height - view.safeAreaInsets.bottom - 49)
        let x = miniOnLeft ? (safeL + margin) : (view.bounds.width - safeR - margin - w)
        let y = max(view.safeAreaInsets.top + margin, tabTop - margin - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func applyMiniChrome(_ minimized: Bool, size: CGSize) {
        if minimized {
            watch?.view.layer.cornerRadius = 12
            watch?.view.layer.masksToBounds = true
            watch?.view.layer.borderWidth = 1 / UIScreen.main.scale
            watch?.view.layer.borderColor = UIColor(white: Theme.dark ? 1 : 0, alpha: Theme.dark ? 0.16 : 0.12).cgColor
            watchHost.layer.shadowColor = UIColor.black.cgColor
            watchHost.layer.shadowOpacity = Theme.dark ? 0.55 : 0.25
            watchHost.layer.shadowRadius = 14
            watchHost.layer.shadowOffset = CGSize(width: 0, height: 6)
            watchHost.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 12).cgPath
            miniPan.isEnabled = true
        } else {
            watch?.view.layer.cornerRadius = 0
            watch?.view.layer.masksToBounds = false
            watch?.view.layer.borderWidth = 0
            watchHost.layer.shadowOpacity = 0
            watchHost.layer.shadowPath = nil
            miniPan.isEnabled = false
        }
    }

    func openVideo(_ v: Video, start: Double? = nil, queue: [Video] = [], audioOnly: Bool = false) {
        if let w = watch {
            w.open(v, start: start, queue: queue, audioOnly: audioOnly)
            expand(animated: true)
            return
        }
        let w = WatchController(video: v, start: start, queue: queue)
        w.audioOnly = audioOnly
        watch = w
        isMinimized = false
        miniOnLeft = false
        tabs.additionalSafeAreaInsets.bottom = 0
        let b = view.bounds
        watchHost.alpha = 1
        watchHost.frame = CGRect(x: 0, y: b.height, width: b.width, height: b.height)
        view.addSubview(watchHost)
        addChild(w)
        w.view.frame = watchHost.bounds
        w.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        watchHost.addSubview(w.view)
        w.didMove(toParent: self)
        applyMiniChrome(false, size: b.size)
        UIView.animate(withDuration: 0.28, delay: 0, options: .curveEaseOut) {
            self.watchHost.frame = b
        }
    }

    func minimize(animated: Bool = true) {
        guard let w = watch, !isMinimized else { return }
        isMinimized = true
        miniOnLeft = false
        tabs.additionalSafeAreaInsets.bottom = 0
        w.setMinimized(true)
        let target = miniFrame()
        applyMiniChrome(true, size: target.size)
        let work = {
            self.watchHost.frame = target
            w.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.26, delay: 0, options: .curveEaseInOut, animations: work)
        } else {
            work()
        }
    }

    func expand(animated: Bool = true) {
        guard let w = watch else { return }
        isMinimized = false
        tabs.additionalSafeAreaInsets.bottom = 0
        w.setMinimized(false)
        let target = view.bounds
        applyMiniChrome(false, size: target.size)
        let work = {
            self.watchHost.frame = target
            w.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.26, delay: 0, options: .curveEaseInOut, animations: work)
        } else {
            work()
        }
    }

    func closeWatch() {
        guard let w = watch else { return }
        watch = nil
        isMinimized = false
        miniOnLeft = false
        miniPan.isEnabled = false
        tabs.additionalSafeAreaInsets.bottom = 0
        watchHost.layer.shadowOpacity = 0
        watchHost.layer.shadowPath = nil
        w.shutdown()
        w.willMove(toParent: nil)
        w.view.removeFromSuperview()
        w.removeFromParent()
        watchHost.removeFromSuperview()
        watchHost.alpha = 1
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let cur = v, cur !== watchHost {
            if cur is UIControl { return false }
            v = cur.superview
        }
        return true
    }

    @objc private func handleMiniPan(_ g: UIPanGestureRecognizer) {
        guard isMinimized, watch != nil else { return }
        switch g.state {
        case .changed:
            let d = g.translation(in: view)
            watchHost.center = CGPoint(x: watchHost.center.x + d.x, y: watchHost.center.y + d.y)
            g.setTranslation(.zero, in: view)
        case .ended, .cancelled:
            let v = g.velocity(in: view)
            let ref = miniFrame()
            if v.y < -700 || watchHost.frame.minY < ref.minY - 120 {
                expand(animated: true)
            } else if (!miniOnLeft && (v.x > 650 || watchHost.frame.midX > view.bounds.width - 10))
                || (miniOnLeft && (v.x < -650 || watchHost.frame.midX < 10)) {
                miniPan.isEnabled = false
                let dir: CGFloat = miniOnLeft ? -1 : 1
                UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseIn, animations: {
                    self.watchHost.frame.origin.x += dir * (self.watchHost.bounds.width + 40)
                    self.watchHost.alpha = 0
                }) { _ in
                    self.closeWatch()
                }
            } else {
                miniOnLeft = watchHost.center.x < view.bounds.midX
                let snap = miniFrame()
                watchHost.layer.shadowPath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: snap.size), cornerRadius: 12).cgPath
                UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.4, options: .beginFromCurrentState) {
                    self.watchHost.frame = snap
                }
            }
        default:
            break
        }
    }

    func minimizeAndPush(_ vc: UIViewController) {
        minimize(animated: true)
        selectedNav?.pushViewController(vc, animated: true)
    }

    func enqueueNext(_ v: Video, from vc: UIViewController) {
        guard v.isVideo else { return }
        if let w = watch {
            w.enqueueNext(v)
            toast(vc, "Sẽ phát tiếp theo: \(v.title)")
        } else {
            openVideo(v)
        }
    }

    func enqueueEnd(_ v: Video, from vc: UIViewController) {
        guard v.isVideo else { return }
        if let w = watch {
            w.enqueueEnd(v)
            toast(vc, "Đã thêm vào hàng chờ: \(v.title)")
        } else {
            openVideo(v)
        }
    }
}

/// Chọn playlist để lưu video vào (Xem sau, các playlist hiện có trên tài khoản, hoặc tạo mới).
enum PlaylistPicker {
    static func show(for v: Video, from vc: UIViewController, source: UIView) {
        guard v.isVideo else { return }
        let lib = Library.shared
        guard Account.shared.signedIn else {
            lib.toggleLater(v)
            toast(vc, lib.isLater(v.id) ? "Đã thêm vào Xem sau" : "Đã bỏ khỏi Xem sau")
            return
        }
        let anchor: (UIAlertController) -> Void = { a in
            a.popoverPresentationController?.sourceView = source
            a.popoverPresentationController?.sourceRect = source.bounds
        }
        Core.shared.call("my_playlists") { r in
            guard vc.viewIfLoaded?.window != nil else { return }
            let playlists: [[String: Any]]
            if case .success(let val) = r, let list = val as? [[String: Any]] {
                playlists = list
            } else {
                playlists = []
            }
            let a = UIAlertController(title: "Lưu video vào…", message: nil, preferredStyle: .actionSheet)
            let later = lib.isLater(v.id)
            a.addAction(UIAlertAction(title: (later ? "✓ " : "") + "Xem sau", style: .default) { _ in
                lib.toggleLater(v)
                toast(vc, lib.isLater(v.id) ? "Đã lưu vào Xem sau" : "Đã bỏ khỏi Xem sau")
            })
            for p in playlists {
                guard let pid = p["id"] as? String, !pid.isEmpty, pid != "WL", pid != "LL" else { continue }
                let title = p["title"] as? String ?? "Playlist"
                a.addAction(UIAlertAction(title: title, style: .default) { _ in
                    Core.shared.call("playlist_edit", ["playlistId": pid, "id": v.id, "add": true]) { res in
                        switch res {
                        case .success: toast(vc, "Đã lưu vào “\(title)”")
                        case .failure(let e): toast(vc, "Không lưu được: \(e.message)")
                        }
                    }
                })
            }
            a.addAction(UIAlertAction(title: "+ Tạo playlist mới…", style: .default) { _ in
                promptCreate(for: v, from: vc)
            })
            a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
            anchor(a)
            vc.present(a, animated: true)
        }
    }

    private static func promptCreate(for v: Video, from vc: UIViewController) {
        let a = UIAlertController(title: "Tạo playlist mới", message: "Video sẽ được thêm vào playlist này.", preferredStyle: .alert)
        a.addTextField { tf in
            tf.placeholder = "Tên playlist"
            tf.autocapitalizationType = .sentences
        }
        for (label, priv) in [("Riêng tư", "PRIVATE"), ("Không công khai", "UNLISTED"), ("Công khai", "PUBLIC")] {
            a.addAction(UIAlertAction(title: "Tạo (\(label))", style: .default) { _ in
                let name = (a.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { toast(vc, "Hãy nhập tên playlist"); return }
                Core.shared.call("playlist_create", ["title": name, "privacy": priv, "id": v.id]) { res in
                    switch res {
                    case .success: toast(vc, "Đã tạo playlist “\(name)”")
                    case .failure(let e): toast(vc, "Không tạo được: \(e.message)")
                    }
                }
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        vc.present(a, animated: true)
    }
}
