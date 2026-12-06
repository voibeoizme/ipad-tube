import UIKit

/// Lưới video dùng chung cho Trang chủ, Tìm kiếm, Kênh, Playlist, Thư viện.
/// Lớp con ghi đè `reload()`; trang tiếp theo tự tải qua `more` khi có `pager`.
class VideoGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDataSourcePrefetching {
    let layout = UICollectionViewFlowLayout()
    lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    let refresh = UIRefreshControl()
    let spinner = UIActivityIndicatorView(style: .whiteLarge)
    let messageLabel = UILabel()
    let actionButton = UIButton(type: .system)
    var items: [Video] = []
    var pager: Int?
    var loadingMore = false
    private var prefetchTokens: [IndexPath: [UUID]] = [:]
    var allowsRefresh = true
    /// Áp dụng bộ lọc nội dung (ẩn Shorts, kênh bị chặn…)
    var applyFilters = true
    var topBarHeight: CGFloat = 50
    /// Thanh nằm trên lưới (chip chọn mục)
    var topBar: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let b = topBar { view.addSubview(b) }
            view.setNeedsLayout()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        layout.minimumInteritemSpacing = 16
        layout.minimumLineSpacing = 18
        layout.sectionInset = UIEdgeInsets(top: 8, left: 20, bottom: 28, right: 20)
        collection.backgroundColor = Theme.bg
        collection.alwaysBounceVertical = true
        collection.dataSource = self
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.register(VideoCell.self, forCellWithReuseIdentifier: VideoCell.reuse)
        collection.indicatorStyle = Theme.dark ? .white : .black
        view.addSubview(collection)
        if allowsRefresh {
            refresh.tintColor = Theme.sub
            refresh.addTarget(self, action: #selector(pulled), for: .valueChanged)
            collection.refreshControl = refresh
        }
        spinner.hidesWhenStopped = true
        spinner.color = Theme.sub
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
        var top: CGFloat = 0
        if let bar = topBar {
            bar.frame = CGRect(x: 0, y: 0, width: b.width, height: topBarHeight)
            top = topBarHeight
        }
        let old = collection.frame.width
        collection.frame = CGRect(x: 0, y: top, width: b.width, height: b.height - top)
        if old != collection.frame.width { layout.invalidateLayout() }
        let cb = collection.frame
        spinner.center = CGPoint(x: cb.midX, y: cb.midY)
        let w = min(b.width - 64, 460)
        let ms = messageLabel.sizeThatFits(CGSize(width: w, height: 400))
        messageLabel.frame = CGRect(x: (b.width - w) / 2, y: cb.midY - ms.height - 10, width: w, height: ms.height)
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

    func prepare(_ list: [Video]) -> [Video] {
        return applyFilters ? Library.shared.filter(list) : list
    }

    func show(_ newItems: [Video], pager: Int?, empty: String = "Không có video nào") {
        cancelAllPrefetches()
        spinner.stopAnimating()
        refresh.endRefreshing()
        items = Branding.shared.apply(prepare(newItems))
        self.pager = pager
        collection.reloadData()
        if items.isEmpty {
            showMessage(empty)
            if pager != nil { loadMore() } // cả trang bị lọc hết: thử trang sau
        } else {
            messageLabel.isHidden = true
            actionButton.isHidden = true
        }
        fetchBranding(items)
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

    func append(_ more: [Video]) {
        let fresh = Branding.shared.apply(prepare(more).filter { n in !items.contains(n) })
        guard !fresh.isEmpty else { return }
        let start = items.count
        items += fresh
        if start == 0 {
            messageLabel.isHidden = true
            collection.reloadData()
        } else {
            collection.insertItems(at: (start..<items.count).map { IndexPath(item: $0, section: 0) })
        }
        fetchBranding(fresh)
    }

    func loadMore() {
        guard let p = pager, !loadingMore else { return }
        loadingMore = true
        Core.shared.call("more", ["pager": p]) { [weak self] r in
            guard let self = self else { return }
            self.loadingMore = false
            if case .success(let v) = r, let d = v as? [String: Any] {
                self.pager = d["pager"] as? Int
                let list = Video.list(d["items"])
                let before = self.items.count
                self.append(list)
                if self.items.count == before && self.pager != nil { self.loadMore() }
            }
        }
    }

    /// DeArrow: đổi tiêu đề/ảnh bìa theo cộng đồng (nếu bật).
    private func fetchBranding(_ list: [Video]) {
        Branding.shared.fetch(list) { [weak self] in
            guard let self = self else { return }
            self.items = Branding.shared.apply(self.items)
            for c in self.collection.visibleCells {
                if let ip = self.collection.indexPath(for: c), ip.item < self.items.count {
                    (c as? VideoCell)?.configure(self.items[ip.item])
                }
            }
        }
    }

    // MARK: Collection

    deinit { cancelAllPrefetches() }

    private func cancelAllPrefetches() {
        for toks in prefetchTokens.values {
            for t in toks { ImageLoader.shared.cancel(t) }
        }
        prefetchTokens.removeAll()
    }

    func collectionView(_ cv: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths where ip.item < items.count {
            guard prefetchTokens[ip] == nil else { continue }
            let v = items[ip.item]
            let thumbURL: URL?
            if v.isChannel {
                thumbURL = Core.shared.imageURL(v.avatar)
            } else if v.isPlaylist {
                thumbURL = Core.shared.imageURL(v.thumb)
            } else if let t = v.dearrowTime {
                thumbURL = Core.shared.local("/dthumb/\(v.id)?t=\(t)")
            } else {
                thumbURL = Core.shared.thumbURL(v.id)
            }
            var toks: [UUID] = []
            if let t = ImageLoader.shared.load(thumbURL, maxPixel: 640, priority: URLSessionTask.lowPriority, done: { _ in }) { toks.append(t) }
            if !v.isChannel, let a = v.avatar, !a.isEmpty,
               let t = ImageLoader.shared.load(Core.shared.imageURL(a), maxPixel: 96, priority: URLSessionTask.lowPriority, done: { _ in }) {
                toks.append(t)
            }
            if !toks.isEmpty { prefetchTokens[ip] = toks }
        }
    }

    func collectionView(_ cv: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            if let toks = prefetchTokens.removeValue(forKey: ip) {
                for t in toks { ImageLoader.shared.cancel(t) }
            }
        }
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { return items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: VideoCell.reuse, for: ip) as! VideoCell
        let v = items[ip.item]
        c.configure(v)
        c.onMore = { [weak self] src in self?.itemMenu(v, from: src) }
        return c
    }

    /// Như YouTube trên iPad: dọc 2 cột, ngang 3 cột.
    func columns(for width: CGFloat) -> Int {
        if width >= 900 { return 3 }
        if width >= 500 { return 2 }
        return 1
    }

    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, sizeForItemAt ip: IndexPath) -> CGSize {
        let width = cv.bounds.width - layout.sectionInset.left - layout.sectionInset.right
        let n = CGFloat(columns(for: cv.bounds.width))
        let w = floor((width - layout.minimumInteritemSpacing * (n - 1)) / n)
        return CGSize(width: w, height: VideoCell.height(forWidth: w))
    }

    func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) {
        open(items[ip.item], index: ip.item)
    }

    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        if ip.item >= items.count - 6 { loadMore() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        retryVisibleCells()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { retryVisibleCells() }
    }

    private func retryVisibleCells() {
        for cell in collection.visibleCells {
            (cell as? VideoCell)?.retryMissingImages()
        }
    }

    /// Hàng chờ khi mở một video từ lưới này (lớp con như Playlist ghi đè).
    func queue(startingAt index: Int) -> [Video] { return [] }

    func open(_ v: Video, index: Int) {
        if v.isChannel {
            navigationController?.pushViewController(ChannelController(id: v.id, name: v.title), animated: true)
        } else if v.isPlaylist {
            navigationController?.pushViewController(PlaylistController(id: v.id, name: v.title), animated: true)
        } else {
            openVideo(v, queue: queue(startingAt: index))
        }
    }

    func openVideo(_ v: Video, start: Double? = nil, queue: [Video] = []) {
        RootController.shared?.openVideo(v, start: start, queue: queue)
    }

    @objc func longPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let ip = collection.indexPathForItem(at: g.location(in: collection)),
              let cell = collection.cellForItem(at: ip) else { return }
        itemMenu(items[ip.item], from: cell)
    }

    /// Menu khi giữ lâu. Lớp con có thể thêm mục.
    func extraActions(for v: Video) -> [UIAlertAction] { return [] }

    func itemMenu(_ v: Video, from source: UIView) {
        let a = UIAlertController(title: v.title, message: nil, preferredStyle: .actionSheet)
        let lib = Library.shared
        if v.isVideo {
            a.addAction(UIAlertAction(title: "Phát tiếp theo", style: .default) { [weak self] _ in
                guard let self = self else { return }
                RootController.shared?.enqueueNext(v, from: self)
            })
            a.addAction(UIAlertAction(title: "Thêm vào hàng chờ", style: .default) { [weak self] _ in
                guard let self = self else { return }
                RootController.shared?.enqueueEnd(v, from: self)
            })
            a.addAction(UIAlertAction(title: lib.isLater(v.id) ? "Bỏ khỏi Xem sau" : "Thêm vào Xem sau", style: .default) { _ in
                lib.toggleLater(v)
            })
            if Account.shared.signedIn {
                a.addAction(UIAlertAction(title: "Lưu vào playlist…", style: .default) { [weak self] _ in
                    guard let self = self else { return }
                    PlaylistPicker.show(for: v, from: self, source: source)
                })
            }
            if !v.live && Downloads.shared.entry(v.id) == nil && !Downloads.shared.isActive(v.id) {
                a.addAction(UIAlertAction(title: "Tải xuống", style: .default) { [weak self] _ in
                    guard let self = self else { return }
                    Downloads.shared.ask(v, from: self, source: source)
                })
            }
            a.addAction(UIAlertAction(title: "Xem từ đầu", style: .default) { [weak self] _ in self?.openVideo(v, start: 0) })
            a.addAction(UIAlertAction(title: "Chỉ nghe tiếng", style: .default) { _ in
                RootController.shared?.openVideo(v, start: nil, queue: [], audioOnly: true)
            })
            a.addAction(UIAlertAction(title: "Không quan tâm", style: .destructive) { [weak self] _ in
                lib.dismiss(v)
                guard let self = self else { return }
                self.items.removeAll { $0.id == v.id }
                self.collection.reloadData()
                toast(self, "Đã ẩn video này")
            })
        }
        let cid = v.isChannel ? v.id : (v.channelId ?? "")
        let cname = v.isChannel ? v.title : (v.channel ?? "")
        if !cid.isEmpty {
            if !v.isChannel {
                a.addAction(UIAlertAction(title: "Mở kênh \(cname)", style: .default) { [weak self] _ in
                    self?.navigationController?.pushViewController(ChannelController(id: cid, name: cname), animated: true)
                })
            }
            a.addAction(UIAlertAction(title: "Chặn kênh \(cname)", style: .destructive) { [weak self] _ in
                lib.block(Channel(id: cid, name: cname, avatar: nil))
                guard let self = self else { return }
                self.items = lib.filter(self.items)
                self.collection.reloadData()
                toast(self, "Đã chặn \(cname). Bỏ chặn trong Cài đặt › Lọc nội dung.")
            })
        }
        a.addAction(UIAlertAction(title: "Chia sẻ link", style: .default) { [weak self] _ in
            self?.share(v, from: source)
        })
        extraActions(for: v).forEach { a.addAction($0) }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        a.popoverPresentationController?.sourceView = source
        a.popoverPresentationController?.sourceRect = source.bounds
        present(a, animated: true, completion: nil)
    }

    func share(_ v: Video, from source: UIView) {
        let link: String
        if v.isChannel { link = "https://www.youtube.com/channel/\(v.id)" }
        else if v.isPlaylist { link = "https://www.youtube.com/playlist?list=\(v.id)" }
        else { link = "https://youtu.be/\(v.id)" }
        guard let url = URL(string: link) else { return }
        let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        s.popoverPresentationController?.sourceView = source
        s.popoverPresentationController?.sourceRect = source.bounds
        present(s, animated: true, completion: nil)
    }
}

/// Bộ nhớ DeArrow: tiêu đề và mốc ảnh bìa đã lấy.
final class Branding {
    static let shared = Branding()
    private var cache: [String: (title: String?, time: Double?)] = [:]
    private var asked = Set<String>()

    func apply(_ list: [Video]) -> [Video] {
        guard Library.shared.dearrow else { return list }
        return list.map { v in
            guard v.isVideo, let b = cache[v.id] else { return v }
            var n = v
            if let t = b.title, !t.isEmpty { n.title = t }
            n.dearrowTime = b.time
            return n
        }
    }

    func fetch(_ list: [Video], done: @escaping () -> Void) {
        guard Library.shared.dearrow else { return }
        let ids = list.filter { $0.isVideo && !asked.contains($0.id) }.map { $0.id }
        guard !ids.isEmpty else { return }
        ids.forEach { asked.insert($0) }
        Core.shared.call("branding", ["ids": ids]) { [weak self] r in
            guard let self = self, case .success(let v) = r, let map = v as? [String: Any] else { return }
            for (id, any) in map {
                if let d = any as? [String: Any] {
                    self.cache[id] = (d["title"] as? String, (d["thumbTime"] as? NSNumber)?.doubleValue)
                }
            }
            if !map.isEmpty { done() }
        }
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
