import UIKit

/// Khung gốc chứa UITabBarController và một trình phát nổi (WatchController) dùng chung,
/// cho phép thu nhỏ video xuống thanh mini-player phía trên tab bar như YouTube iPad.
final class RootController: UIViewController {
    static weak var shared: RootController?
    static let miniHeight: CGFloat = 64

    let tabs = UITabBarController()
    private var watch: WatchController?
    private(set) var isMinimized = false

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return Theme.dark ? .lightContent : .default
    }

    var selectedNav: UINavigationController? {
        return tabs.selectedViewController as? UINavigationController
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
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        tabs.view.frame = view.bounds
        if let w = watch {
            w.view.frame = isMinimized ? miniFrame() : view.bounds
        }
    }

    private func miniFrame() -> CGRect {
        let h = RootController.miniHeight
        let tabTop = tabs.tabBar.frame.minY > 0
            ? tabs.tabBar.frame.minY
            : (view.bounds.height - view.safeAreaInsets.bottom - 49)
        return CGRect(x: 0, y: tabTop - h, width: view.bounds.width, height: h)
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
        tabs.additionalSafeAreaInsets.bottom = 0
        addChild(w)
        let b = view.bounds
        w.view.frame = CGRect(x: 0, y: b.height, width: b.width, height: b.height)
        view.addSubview(w.view)
        w.didMove(toParent: self)
        UIView.animate(withDuration: 0.28, delay: 0, options: .curveEaseOut) {
            w.view.frame = b
        }
    }

    func minimize(animated: Bool = true) {
        guard let w = watch, !isMinimized else { return }
        isMinimized = true
        tabs.additionalSafeAreaInsets.bottom = RootController.miniHeight
        w.setMinimized(true)
        let target = miniFrame()
        let work = {
            w.view.frame = target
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
        let work = {
            w.view.frame = target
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
        tabs.additionalSafeAreaInsets.bottom = 0
        w.shutdown()
        w.willMove(toParent: nil)
        w.view.removeFromSuperview()
        w.removeFromParent()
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
