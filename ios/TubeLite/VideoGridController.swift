import UIKit

/// Lưới video dùng chung cho Trang chủ, Tìm kiếm, Kênh, Thư viện.
/// Lớp con ghi đè `reload()` (và `loadMore()` nếu có trang tiếp).
class VideoGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    let layout = UICollectionViewFlowLayout()
    lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    let refresh = UIRefreshControl()
    let spinner = UIActivityIndicatorView(style: .whiteLarge)
    let messageLabel = UILabel()
    let actionButton = UIButton(type: .system)
    var items: [Video] = []
    var pager: Int?
    var loadingMore = false
    var allowsRefresh = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 10
        layout.sectionInset = UIEdgeInsets(top: 14, left: 16, bottom: 24, right: 16)
        collection.backgroundColor = Theme.bg
        collection.alwaysBounceVertical = true
        collection.dataSource = self
        collection.delegate = self
        collection.register(VideoCell.self, forCellWithReuseIdentifier: VideoCell.reuse)
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collection)
        if allowsRefresh {
            refresh.tintColor = Theme.sub
            refresh.addTarget(self, action: #selector(pulled), for: .valueChanged)
            collection.refreshControl = refresh
        }
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        messageLabel.textColor = Theme.sub
        messageLabel.font = UIFont.systemFont(ofSize: 16)
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        messageLabel.isHidden = true
        view.addSubview(messageLabel)
        actionButton.isHidden = true
        actionButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        view.addSubview(actionButton)
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        collection.addGestureRecognizer(lp)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let b = view.bounds
        spinner.center = CGPoint(x: b.midX, y: b.midY)
        let w = min(b.width - 64, 460)
        let ms = messageLabel.sizeThatFits(CGSize(width: w, height: 400))
        messageLabel.frame = CGRect(x: (b.width - w) / 2, y: b.midY - ms.height - 10, width: w, height: ms.height)
        actionButton.sizeToFit()
        actionButton.center = CGPoint(x: b.midX, y: messageLabel.frame.maxY + 28)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in self.layout.invalidateLayout() }, completion: nil)
    }

    // MARK: Trạng thái

    func showLoading() {
        messageLabel.isHidden = true
        actionButton.isHidden = true
        if items.isEmpty && !refresh.isRefreshing { spinner.startAnimating() }
    }

    func show(_ newItems: [Video], pager: Int?, empty: String = "Không có video nào") {
        spinner.stopAnimating()
        refresh.endRefreshing()
        items = newItems
        self.pager = pager
        collection.reloadData()
        if items.isEmpty { showMessage(empty) } else { messageLabel.isHidden = true; actionButton.isHidden = true }
    }

    func showError(_ e: CoreError) {
        spinner.stopAnimating()
        refresh.endRefreshing()
        if items.isEmpty {
            showMessage(e.message, action: "Thử lại")
        } else {
            toast(self, e.message)
        }
    }

    func showMessage(_ text: String, action: String? = nil) {
        messageLabel.text = text
        messageLabel.isHidden = false
        actionButton.setTitle(action, for: .normal)
        actionButton.isHidden = action == nil
        view.setNeedsLayout()
    }

    @objc func pulled() { reload() }
    @objc func actionTapped() { reload() }

    /// Lớp con ghi đè.
    func reload() { refresh.endRefreshing() }

    /// Mặc định: tải trang tiếp theo qua `more`.
    func loadMore() {
        guard let p = pager, !loadingMore else { return }
        loadingMore = true
        Core.shared.call("more", ["pager": p]) { [weak self] r in
            guard let self = self else { return }
            self.loadingMore = false
            if case .success(let v) = r, let d = v as? [String: Any] {
                let more = Video.list(d["items"]).filter { n in !self.items.contains(n) }
                self.pager = d["pager"] as? Int
                if !more.isEmpty {
                    let start = self.items.count
                    self.items += more
                    let paths = (start..<self.items.count).map { IndexPath(item: $0, section: 0) }
                    self.collection.insertItems(at: paths)
                }
            }
        }
    }

    // MARK: Collection

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { return items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: VideoCell.reuse, for: ip) as! VideoCell
        c.configure(items[ip.item])
        return c
    }

    func columns(for width: CGFloat) -> Int {
        if width >= 900 { return 4 }
        if width >= 600 { return 3 }
        if width >= 400 { return 2 }
        return 1
    }

    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, sizeForItemAt ip: IndexPath) -> CGSize {
        let width = cv.bounds.width - layout.sectionInset.left - layout.sectionInset.right
        let n = CGFloat(columns(for: cv.bounds.width))
        let w = floor((width - layout.minimumInteritemSpacing * (n - 1)) / n)
        return CGSize(width: w, height: VideoCell.height(forWidth: w))
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) {
        openVideo(items[ip.item])
    }

    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        if ip.item >= items.count - 6 { loadMore() }
    }

    func openVideo(_ v: Video, start: Double? = nil) {
        navigationController?.pushViewController(WatchController(video: v, start: start), animated: true)
    }

    @objc func longPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let ip = collection.indexPathForItem(at: g.location(in: collection)),
              let cell = collection.cellForItem(at: ip) else { return }
        videoMenu(items[ip.item], from: cell)
    }

    /// Menu khi giữ lâu một video. Lớp con có thể thêm mục.
    func extraActions(for v: Video) -> [UIAlertAction] { return [] }

    func videoMenu(_ v: Video, from source: UIView) {
        let a = UIAlertController(title: v.title, message: nil, preferredStyle: .actionSheet)
        let lib = Library.shared
        a.addAction(UIAlertAction(title: lib.isLater(v.id) ? "Bỏ khỏi Xem sau" : "Thêm vào Xem sau", style: .default) { _ in
            lib.toggleLater(v)
        })
        if let cid = v.channelId, !cid.isEmpty {
            a.addAction(UIAlertAction(title: "Mở kênh \(v.channel ?? "")", style: .default) { [weak self] _ in
                self?.navigationController?.pushViewController(ChannelController(id: cid, name: v.channel), animated: true)
            })
        }
        a.addAction(UIAlertAction(title: "Xem từ đầu", style: .default) { [weak self] _ in self?.openVideo(v, start: 0) })
        extraActions(for: v).forEach { a.addAction($0) }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        a.popoverPresentationController?.sourceView = source
        a.popoverPresentationController?.sourceRect = source.bounds
        present(a, animated: true, completion: nil)
    }
}

/// Thông báo ngắn ở cuối màn hình.
func toast(_ vc: UIViewController, _ text: String) {
    let l = PaddedLabel()
    l.inset = UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
    l.text = text
    l.numberOfLines = 3
    l.textColor = .white
    l.font = UIFont.systemFont(ofSize: 14)
    l.backgroundColor = UIColor(white: 0.2, alpha: 0.95)
    l.layer.cornerRadius = 10
    l.clipsToBounds = true
    let host: UIView = vc.view.window ?? vc.view
    let maxW = min(host.bounds.width - 40, 520)
    let s = l.sizeThatFits(CGSize(width: maxW, height: 200))
    l.frame = CGRect(x: (host.bounds.width - s.width) / 2, y: host.bounds.height - s.height - 80, width: s.width, height: s.height)
    l.alpha = 0
    host.addSubview(l)
    UIView.animate(withDuration: 0.2, animations: { l.alpha = 1 }) { _ in
        UIView.animate(withDuration: 0.3, delay: 2.5, options: [], animations: { l.alpha = 0 }) { _ in l.removeFromSuperview() }
    }
}
