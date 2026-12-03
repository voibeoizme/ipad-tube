import UIKit
import AVFoundation

/// Shorts: vuốt dọc, mỗi trang một video tự lặp.
final class ShortsController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let layout = UICollectionViewFlowLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var items: [Video] = []
    private var current = -1
    private let spinner = UIActivityIndicatorView(style: .whiteLarge)
    private let message = UILabel()
    private var loaded = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        collection.isPagingEnabled = true
        collection.backgroundColor = .black
        collection.showsVerticalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(ShortCell.self, forCellWithReuseIdentifier: "s")
        collection.contentInsetAdjustmentBehavior = .never
        collection.alwaysBounceVertical = true
        collection.decelerationRate = .fast
        if #available(iOS 10.0, *) { collection.isPrefetchingEnabled = false }
        view.addSubview(collection)
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)
        message.textColor = UIColor(white: 0.7, alpha: 1)
        message.numberOfLines = 0
        message.textAlignment = .center
        view.addSubview(message)
        Chrome.install(self, logo: true)
        NotificationCenter.default.addObserver(self, selector: #selector(pauseAll), name: .appBackground, object: nil)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let old = collection.frame.size
        collection.frame = view.bounds
        if old != view.bounds.size {
            layout.invalidateLayout()
            if current >= 0 {
                collection.layoutIfNeeded()
                collection.scrollToItem(at: IndexPath(item: current, section: 0), at: .top, animated: false)
            }
        }
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        message.frame = view.bounds.insetBy(dx: 40, dy: 80)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !loaded { reload() } else { playCurrent() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pauseAll()
    }

    @objc private func pauseAll() {
        collection.visibleCells.forEach { ($0 as? ShortCell)?.pause() }
    }

    @objc private func reload() {
        loaded = true
        spinner.startAnimating()
        message.text = nil
        let lib = Library.shared
        let watched = lib.history.filter { $0.progress > 0.8 }.map { $0.video.id }
        Core.shared.call("shorts", ["subs": lib.subs.map { $0.id }, "exclude": watched]) { [weak self] r in
            guard let self = self else { return }
            self.spinner.stopAnimating()
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.collection.visibleCells.forEach { ($0 as? ShortCell)?.stop() }
                self.items = lib.filter(Video.list(d["items"]), allowShorts: true)
                self.current = -1
                self.collection.reloadData()
                self.collection.setContentOffset(.zero, animated: false)
                if self.items.isEmpty { self.message.text = "Chưa tìm thấy Shorts nào." }
                DispatchQueue.main.async { self.settle() }
            case .failure(let e):
                self.message.text = e.message
            }
        }
    }

    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { return items.count }

    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let c = cv.dequeueReusableCell(withReuseIdentifier: "s", for: ip) as! ShortCell
        c.configure(items[ip.item])
        c.onChannel = { [weak self] v in
            guard let id = v.channelId, !id.isEmpty else { return }
            self?.navigationController?.pushViewController(ChannelController(id: id, name: v.channel), animated: true)
        }
        c.onOpen = { [weak self] v in
            self?.navigationController?.pushViewController(WatchController(video: v, start: nil), animated: true)
        }
        return c
    }

    func collectionView(_ cv: UICollectionView, layout l: UICollectionViewLayout, sizeForItemAt ip: IndexPath) -> CGSize {
        return cv.bounds.size
    }

    func collectionView(_ cv: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        (cell as? ShortCell)?.stop()
    }

    func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ s: UIScrollView) { settle() }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) { if !d { settle() } }

    func collectionView(_ cv: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt ip: IndexPath) {
        if ip.item >= items.count - 3 { loadMore() }
    }

    private var loadingMore = false
    private var page = 0

    /// Gần hết danh sách: tải thêm loạt Shorts mới để lướt tiếp.
    private func loadMore() {
        guard !loadingMore, !items.isEmpty else { return }
        loadingMore = true
        let lib = Library.shared
        let seen = items.map { $0.id } + lib.history.filter { $0.progress > 0.8 }.map { $0.video.id }
        page += 1
        Core.shared.call("shorts", ["subs": lib.subs.map { $0.id }.shuffled(), "exclude": seen, "page": page]) { [weak self] r in
            guard let self = self else { return }
            self.loadingMore = false
            guard case .success(let v) = r else { return }
            let d = v as? [String: Any] ?? [:]
            let have = Set(self.items.map { $0.id })
            let more = lib.filter(Video.list(d["items"]), allowShorts: true).filter { !have.contains($0.id) }
            guard !more.isEmpty else { return }
            let start = self.items.count
            self.items += more
            self.collection.insertItems(at: (start..<self.items.count).map { IndexPath(item: $0, section: 0) })
        }
    }

    private func settle() {
        guard collection.bounds.height > 0, !items.isEmpty else { return }
        let i = Int(round(collection.contentOffset.y / collection.bounds.height))
        guard i != current || !(cellAt(i)?.isPlaying ?? false) else { return }
        current = max(0, min(items.count - 1, i))
        playCurrent()
    }

    private func cellAt(_ i: Int) -> ShortCell? {
        return collection.cellForItem(at: IndexPath(item: i, section: 0)) as? ShortCell
    }

    private func playCurrent() {
        guard current >= 0, current < items.count else { return }
        for c in collection.visibleCells {
            if let s = c as? ShortCell, collection.indexPath(for: s)?.item != current { s.pause() }
        }
        cellAt(current)?.play()
    }
}

final class ShortCell: UICollectionViewCell {
    private let playerLayer = AVPlayerLayer()
    private let player = AVPlayer()
    private lazy var loader = StreamLoader(player: player)
    private let poster = UIImageView()
    private let title = UILabel()
    private let channel = UIButton(type: .custom)
    private let openButton = UIButton(type: .system)
    private let status = UILabel()
    private let progress = UIView()
    private var video: Video?
    private var loadedId: String?
    private var timeObs: Any?
    var onChannel: ((Video) -> Void)?
    var onOpen: ((Video) -> Void)?
    var isPlaying: Bool { return player.rate > 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .black
        poster.contentMode = .scaleAspectFit
        contentView.addSubview(poster)
        playerLayer.videoGravity = .resizeAspect
        playerLayer.player = player
        contentView.layer.addSublayer(playerLayer)
        title.textColor = .white
        title.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        title.numberOfLines = 3
        title.shadowColor = UIColor(white: 0, alpha: 0.6)
        title.shadowOffset = CGSize(width: 0, height: 1)
        channel.setTitleColor(.white, for: .normal)
        channel.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .bold)
        channel.contentHorizontalAlignment = .left
        channel.addTarget(self, action: #selector(channelTap), for: .touchUpInside)
        openButton.setTitle("Mở trình phát đầy đủ", for: .normal)
        openButton.setTitleColor(.white, for: .normal)
        openButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        openButton.backgroundColor = UIColor(white: 0, alpha: 0.5)
        openButton.layer.cornerRadius = 14
        openButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        openButton.addTarget(self, action: #selector(openTap), for: .touchUpInside)
        status.textColor = .white
        status.textAlignment = .center
        status.numberOfLines = 0
        status.font = UIFont.systemFont(ofSize: 14)
        progress.backgroundColor = UIColor(white: 1, alpha: 0.8)
        [title, channel, openButton, status, progress].forEach { contentView.addSubview($0) }
        contentView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(togglePlay)))
        loader.onStatus = { [weak self] t in self?.status.text = t }
        loader.onFail = { [weak self] m in self?.status.text = m }
        loader.onReady = { [weak self] in
            self?.poster.isHidden = true
            self?.player.play()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(ended(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 100), queue: .main) { [weak self] t in
            guard let self = self, let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 else { return }
            self.progress.frame.size.width = self.bounds.width * CGFloat(t.seconds / d)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let t = timeObs { player.removeTimeObserver(t) }
        NotificationCenter.default.removeObserver(self)
    }

    func configure(_ v: Video) {
        if video?.id != v.id { stop() }
        video = v
        poster.isHidden = false
        poster.setRemote(Core.shared.thumbURL(v.id, hq: true))
        title.text = v.title
        channel.setTitle(v.channel.map { "@\($0)" } ?? "", for: .normal)
        status.text = nil
        setNeedsLayout()
    }

    func play() {
        guard let v = video else { return }
        if loadedId == v.id, player.currentItem != nil {
            player.play()
            return
        }
        loadedId = v.id
        loader.load(id: v.id, quality: 720, audio: false)
    }

    func pause() { player.pause() }

    func stop() {
        loader.cancel()
        player.pause()
        if let v = video, player.currentItem != nil {
            let t = player.currentTime().seconds
            let d = player.currentItem?.duration.seconds ?? 0
            if t.isFinite, t > 1 { Library.shared.record(v, position: t, duration: d.isFinite ? d : 0) }
        }
        player.replaceCurrentItem(with: nil)
        loadedId = nil
        poster.isHidden = false
        progress.frame.size.width = 0
    }

    @objc private func togglePlay() {
        if player.rate > 0 { player.pause() } else if player.currentItem != nil { player.play() } else { play() }
    }

    @objc private func ended(_ n: Notification) {
        guard let item = n.object as? AVPlayerItem, item === player.currentItem else { return }
        player.seek(to: .zero)
        player.play()
    }

    @objc private func channelTap() { if let v = video { onChannel?(v) } }
    @objc private func openTap() {
        guard let v = video else { return }
        stop()
        onOpen?(v)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        poster.frame = b
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = b
        CATransaction.commit()
        let w = min(b.width - 32, 600)
        let ts = title.sizeThatFits(CGSize(width: w, height: 80))
        title.frame = CGRect(x: 16, y: b.height - ts.height - 30, width: w, height: ts.height)
        channel.frame = CGRect(x: 16, y: title.frame.minY - 30, width: w, height: 24)
        openButton.sizeToFit()
        openButton.frame.origin = CGPoint(x: b.width - openButton.bounds.width - 16, y: 16)
        status.frame = CGRect(x: 30, y: b.midY - 40, width: b.width - 60, height: 80)
        progress.frame = CGRect(x: 0, y: b.height - 3, width: progress.frame.width, height: 3)
    }
}
