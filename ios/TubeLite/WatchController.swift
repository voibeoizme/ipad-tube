import UIKit
import AVFoundation
import AVKit

/// Màn hình xem video.
final class WatchController: UIViewController {
    private var video: Video
    private let startAt: Double?
    private var resumeAt: Double = 0

    private let playerVC = AVPlayerViewController()
    private let player = AVPlayer()
    private let overlay = UIView()
    private let overlaySpinner = UIActivityIndicatorView(style: .whiteLarge)
    private let overlayLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let channelButton = UIButton(type: .custom)
    private let avatarView = UIImageView()
    private let subButton = UIButton(type: .system)
    private let laterButton = UIButton(type: .system)
    private let qualityButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let descLabel = UILabel()
    private let relatedStack = UIStackView()

    private var details: [String: Any] = [:]
    private var related: [Video] = []
    private var qualities: [Int] = []
    private var quality = Library.shared.quality
    private var speed: Float = 1
    private var sources: [[String: Any]] = []
    private var sourceIndex = 0
    private var refreshed = false
    private var statusObs: NSKeyValueObservation?
    private var rateObs: NSKeyValueObservation?
    private var timeObs: Any?
    private var readyTimer: Timer?
    private var lastSave: Double = 0
    private var playToken = 0

    init(video: Video, start: Double?) {
        self.video = video
        self.startAt = start
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = false
        title = video.title
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let t = timeObs { player.removeTimeObserver(t) }
        readyTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Dựng giao diện

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        navigationItem.largeTitleDisplayMode = .never

        playerVC.player = player
        playerVC.view.backgroundColor = .black
        addChild(playerVC)
        view.addSubview(playerVC.view)
        playerVC.didMove(toParent: self)

        overlay.backgroundColor = UIColor(white: 0, alpha: 0.55)
        overlayLabel.textColor = .white
        overlayLabel.font = UIFont.systemFont(ofSize: 15)
        overlayLabel.numberOfLines = 0
        overlayLabel.textAlignment = .center
        retryButton.setTitle("Thử lại", for: .normal)
        retryButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        [overlaySpinner, overlayLabel, retryButton].forEach { overlay.addSubview($0) }
        view.addSubview(overlay)

        scroll.alwaysBounceVertical = true
        scroll.indicatorStyle = .white
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 30, right: 16)
        scroll.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])

        titleLabel.font = UIFont.systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = Theme.text
        titleLabel.numberOfLines = 0
        metaLabel.font = UIFont.systemFont(ofSize: 14)
        metaLabel.textColor = Theme.sub
        metaLabel.numberOfLines = 0
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(metaLabel)

        // Hàng kênh
        let chRow = UIStackView()
        chRow.axis = .horizontal
        chRow.spacing = 10
        chRow.alignment = .center
        avatarView.backgroundColor = Theme.card
        avatarView.layer.cornerRadius = 20
        avatarView.clipsToBounds = true
        avatarView.contentMode = .scaleAspectFill
        avatarView.widthAnchor.constraint(equalToConstant: 40).isActive = true
        avatarView.heightAnchor.constraint(equalToConstant: 40).isActive = true
        channelButton.contentHorizontalAlignment = .left
        channelButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        channelButton.titleLabel?.numberOfLines = 2
        channelButton.setTitleColor(Theme.text, for: .normal)
        channelButton.addTarget(self, action: #selector(openChannel), for: .touchUpInside)
        styleChip(subButton)
        subButton.addTarget(self, action: #selector(toggleSub), for: .touchUpInside)
        chRow.addArrangedSubview(avatarView)
        chRow.addArrangedSubview(channelButton)
        chRow.addArrangedSubview(subButton)
        subButton.setContentHuggingPriority(.required, for: .horizontal)
        subButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(chRow)

        // Hàng nút
        let actions = UIStackView()
        actions.axis = .horizontal
        actions.spacing = 8
        actions.alignment = .leading
        [laterButton, qualityButton, speedButton].forEach { b in
            styleChip(b)
            actions.addArrangedSubview(b)
        }
        actions.addArrangedSubview(UIView())
        laterButton.addTarget(self, action: #selector(toggleLater), for: .touchUpInside)
        qualityButton.addTarget(self, action: #selector(chooseQuality), for: .touchUpInside)
        speedButton.addTarget(self, action: #selector(chooseSpeed), for: .touchUpInside)
        stack.addArrangedSubview(actions)

        descLabel.font = UIFont.systemFont(ofSize: 14)
        descLabel.textColor = UIColor(white: 0.85, alpha: 1)
        descLabel.numberOfLines = 4
        descLabel.isUserInteractionEnabled = true
        descLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleDesc)))
        let descBox = UIView()
        descBox.backgroundColor = Theme.card
        descBox.layer.cornerRadius = 10
        descBox.addSubview(descLabel)
        descLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            descLabel.topAnchor.constraint(equalTo: descBox.topAnchor, constant: 10),
            descLabel.bottomAnchor.constraint(equalTo: descBox.bottomAnchor, constant: -10),
            descLabel.leadingAnchor.constraint(equalTo: descBox.leadingAnchor, constant: 12),
            descLabel.trailingAnchor.constraint(equalTo: descBox.trailingAnchor, constant: -12),
        ])
        stack.addArrangedSubview(descBox)

        let relTitle = UILabel()
        relTitle.text = "Video liên quan"
        relTitle.font = UIFont.systemFont(ofSize: 17, weight: .bold)
        relTitle.textColor = Theme.text
        stack.setCustomSpacing(18, after: descBox)
        stack.addArrangedSubview(relTitle)
        relatedStack.axis = .vertical
        relatedStack.spacing = 10
        stack.addArrangedSubview(relatedStack)

        renderInfo()
        updateButtons()

        // Theo dõi trình phát
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self] _ in
            self?.saveProgress(force: false)
        }
        rateObs = player.observe(\.rate, options: [.new]) { [weak self] p, _ in
            guard let self = self else { return }
            // AVPlayerViewController đặt lại tốc độ 1x khi bấm phát: giữ tốc độ đã chọn
            if p.rate > 0 && abs(p.rate - self.speed) > 0.01 { p.rate = self.speed }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(didEnd), name: .AVPlayerItemDidPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(failedMidway(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(goBackground), name: .appBackground, object: nil)
        nc.addObserver(self, selector: #selector(goForeground), name: .appForeground, object: nil)

        if let s = startAt {
            resumeAt = s
        } else if let h = Library.shared.position(of: video.id), h.duration <= 0 || h.position < h.duration - 15 {
            resumeAt = h.position
        }
        loadDetails()
        startPlayback()
    }

    private func styleChip(_ b: UIButton) {
        b.backgroundColor = Theme.card
        b.layer.cornerRadius = 16
        b.contentEdgeInsets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
        b.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        b.setTitleColor(Theme.text, for: .normal)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let b = view.bounds
        let top = view.safeAreaInsets.top
        let bottom = view.safeAreaInsets.bottom
        // Màn ngang rộng: video chiếm gần hết chiều cao; màn dọc: 16:9 theo chiều ngang.
        var ph = round(b.width * 9 / 16)
        if b.width > b.height { ph = min(ph, (b.height - top - bottom) * 0.72) }
        let pf = CGRect(x: 0, y: top, width: b.width, height: ph)
        playerVC.view.frame = pf
        overlay.frame = pf
        overlaySpinner.center = CGPoint(x: pf.width / 2, y: pf.height / 2 - 20)
        let lw = min(pf.width - 40, 520)
        let ls = overlayLabel.sizeThatFits(CGSize(width: lw, height: 200))
        overlayLabel.frame = CGRect(x: (pf.width - lw) / 2, y: pf.height / 2 + 4, width: lw, height: ls.height)
        retryButton.sizeToFit()
        retryButton.center = CGPoint(x: pf.width / 2, y: overlayLabel.frame.maxY + 22)
        scroll.frame = CGRect(x: 0, y: pf.maxY, width: b.width, height: b.height - pf.maxY)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent {
            saveProgress(force: true)
            player.pause()
            readyTimer?.invalidate()
            playToken += 1
            player.replaceCurrentItem(with: nil)
        }
    }

    // MARK: Thông tin video

    private func loadDetails() {
        Core.shared.call("video", ["id": video.id]) { [weak self] r in
            guard let self = self else { return }
            guard case .success(let v) = r, let d = v as? [String: Any] else { return }
            self.details = d
            if let t = d["title"] as? String, !t.isEmpty { self.video.title = t; self.title = t }
            if let c = d["channel"] as? String { self.video.channel = c }
            if let c = d["channelId"] as? String { self.video.channelId = c }
            if let a = d["avatar"] as? String { self.video.avatar = a }
            if let n = d["views"] as? NSNumber { self.video.views = n.doubleValue }
            if let n = d["date"] as? NSNumber { self.video.date = n.doubleValue }
            if let t = d["dateText"] as? String { self.video.dateText = t }
            if let l = d["live"] as? Bool { self.video.live = l }
            self.related = Video.list(d["related"])
            self.renderInfo()
            self.updateButtons()
        }
    }

    private func renderInfo() {
        titleLabel.text = video.title.isEmpty ? "Đang tải…" : video.title
        var meta = video.meta
        if let likes = (details["likes"] as? NSNumber)?.intValue, likes > 0 {
            meta += (meta.isEmpty ? "" : " · ") + "\(likes) thích"
        }
        metaLabel.text = meta
        var ch = video.channel ?? ""
        if let s = (details["subscribers"] as? NSNumber)?.doubleValue { ch += "\n" + Fmt.subscribers(s) }
        channelButton.setTitle(ch, for: .normal)
        avatarView.setRemote(Core.shared.imageURL(video.avatar))
        let desc = (details["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        descLabel.text = desc.isEmpty ? "Không có mô tả." : desc
        descLabel.superview?.isHidden = details.isEmpty

        relatedStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for v in related.prefix(30) {
            let row = RelatedRow(video: v)
            row.addTarget(self, action: #selector(openRelated(_:)), for: .touchUpInside)
            relatedStack.addArrangedSubview(row)
        }
        relatedStack.superview?.isHidden = false
    }

    private func updateButtons() {
        let subbed = Library.shared.isSubscribed(video.channelId)
        subButton.setTitle(subbed ? "Đã theo dõi" : "Theo dõi", for: .normal)
        subButton.backgroundColor = subbed ? Theme.card : Theme.accent
        subButton.isHidden = (video.channelId ?? "").count != 24
        laterButton.setTitle(Library.shared.isLater(video.id) ? "✓ Xem sau" : "+ Xem sau", for: .normal)
        qualityButton.setTitle("Chất lượng: \(quality)p", for: .normal)
        speedButton.setTitle("Tốc độ: \(speed == 1 ? "1" : String(format: "%g", speed))x", for: .normal)
    }

    @objc private func toggleDesc() {
        descLabel.numberOfLines = descLabel.numberOfLines == 0 ? 4 : 0
    }

    @objc private func openChannel() {
        guard let id = video.channelId, !id.isEmpty else { return }
        navigationController?.pushViewController(ChannelController(id: id, name: video.channel), animated: true)
    }

    @objc private func toggleSub() {
        guard let id = video.channelId else { return }
        Library.shared.toggleSub(Channel(id: id, name: video.channel ?? "Kênh", avatar: video.avatar))
        updateButtons()
    }

    @objc private func toggleLater() {
        Library.shared.toggleLater(video)
        updateButtons()
    }

    @objc private func openRelated(_ row: RelatedRow) {
        navigationController?.pushViewController(WatchController(video: row.video, start: nil), animated: true)
    }

    // MARK: Phát

    private func setOverlay(_ text: String?, busy: Bool = true, retry: Bool = false) {
        overlay.isHidden = text == nil
        overlayLabel.text = text
        if busy { overlaySpinner.startAnimating() } else { overlaySpinner.stopAnimating() }
        retryButton.isHidden = !retry
        view.setNeedsLayout()
    }

    @objc private func retry() {
        refreshed = false
        startPlayback(refresh: true)
    }

    private func startPlayback(refresh: Bool = false) {
        playToken += 1
        let token = playToken
        setOverlay("Đang lấy luồng video…")
        Core.shared.call("play", ["id": video.id, "q": quality, "mode": Library.shared.mode, "refresh": refresh]) { [weak self] r in
            guard let self = self, token == self.playToken else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.sources = d["sources"] as? [[String: Any]] ?? []
                self.qualities = (d["qualities"] as? [NSNumber] ?? []).map { $0.intValue }
                if self.video.duration == nil, let dur = (d["duration"] as? NSNumber)?.doubleValue, dur > 0 {
                    self.video.duration = dur
                }
                self.sourceIndex = 0
                self.tryCurrentSource()
            case .failure(let e):
                self.setOverlay("Không phát được: \(e.message)", busy: false, retry: true)
            }
        }
    }

    private func tryCurrentSource() {
        readyTimer?.invalidate()
        guard sourceIndex < sources.count else {
            if !refreshed {
                // Có thể link đã hết hạn: lấy lại thông tin luồng một lần.
                refreshed = true
                startPlayback(refresh: true)
            } else {
                setOverlay("Không phát được video này trên iPad.\nThử đổi “Cách phát” trong Thư viện › Cài đặt.", busy: false, retry: true)
            }
            return
        }
        let src = sources[sourceIndex]
        guard let s = src["url"] as? String, let url = URL(string: s) else { sourceIndex += 1; tryCurrentSource(); return }
        NSLog("tube: thử nguồn %@ %@", (src["kind"] as? String) ?? "?", s)
        setOverlay("Đang mở video…")
        let token = playToken
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 20
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, token == self.playToken, it === self.player.currentItem else { return }
                switch it.status {
                case .readyToPlay:
                    self.readyTimer?.invalidate()
                    self.setOverlay(nil)
                    if self.resumeAt > 3 {
                        self.player.seek(to: CMTime(seconds: self.resumeAt, preferredTimescale: 600))
                        self.resumeAt = 0
                    }
                    self.player.playImmediately(atRate: self.speed)
                case .failed:
                    NSLog("tube: nguồn lỗi %@", it.error?.localizedDescription ?? "")
                    self.sourceIndex += 1
                    self.tryCurrentSource()
                default:
                    break
                }
            }
        }
        player.replaceCurrentItem(with: item)
        readyTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            guard let self = self, token == self.playToken, self.player.currentItem?.status != .readyToPlay else { return }
            NSLog("tube: nguồn quá lâu, thử nguồn khác")
            self.sourceIndex += 1
            self.tryCurrentSource()
        }
    }

    @objc private func failedMidway(_ n: Notification) {
        guard let item = n.object as? AVPlayerItem, item === player.currentItem else { return }
        // Đang xem thì lỗi: thử lại từ vị trí hiện tại bằng nguồn kế tiếp.
        resumeAt = player.currentTime().seconds
        sourceIndex += 1
        tryCurrentSource()
    }

    @objc private func didEnd(_ n: Notification) {
        guard let item = n.object as? AVPlayerItem, item === player.currentItem else { return }
        let d = item.duration.seconds
        if d.isFinite { Library.shared.record(video, position: d, duration: d) }
    }

    private func saveProgress(force: Bool) {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let t = player.currentTime().seconds
        guard t.isFinite, t > 1 else { return }
        let now = Date().timeIntervalSince1970
        if !force && now - lastSave < 5 { return }
        lastSave = now
        var d = item.duration.seconds
        if !d.isFinite { d = video.duration ?? 0 }
        Library.shared.record(video, position: t, duration: d)
    }

    @objc private func goBackground() {
        saveProgress(force: true)
        // Tách trình phát khỏi màn hình để iOS cho phát tiếp phần tiếng khi khoá máy.
        if Library.shared.backgroundAudio && player.rate > 0 { playerVC.player = nil }
    }

    @objc private func goForeground() {
        if playerVC.player == nil { playerVC.player = player }
    }

    @objc private func chooseQuality() {
        let list = qualities.isEmpty ? [360, 480, 720, 1080] : qualities.filter { $0 <= 1080 }
        let a = UIAlertController(title: "Chất lượng", message: "iPad Air 1 xem mượt nhất ở 720p.", preferredStyle: .actionSheet)
        for q in list.reversed() {
            a.addAction(UIAlertAction(title: "\(q)p" + (q == quality ? " ✓" : ""), style: .default) { [weak self] _ in
                guard let self = self else { return }
                self.quality = q
                Library.shared.quality = q
                let t = self.player.currentTime().seconds
                if t.isFinite && t > 1 { self.resumeAt = t }
                self.refreshed = false
                self.updateButtons()
                self.startPlayback()
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        present(sheet: a, from: qualityButton)
    }

    @objc private func chooseSpeed() {
        let a = UIAlertController(title: "Tốc độ phát", message: nil, preferredStyle: .actionSheet)
        for s: Float in [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] {
            a.addAction(UIAlertAction(title: String(format: "%gx", s) + (s == speed ? " ✓" : ""), style: .default) { [weak self] _ in
                guard let self = self else { return }
                self.speed = s
                if self.player.rate > 0 { self.player.rate = s }
                self.updateButtons()
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        present(sheet: a, from: speedButton)
    }

    private func present(sheet a: UIAlertController, from v: UIView) {
        a.popoverPresentationController?.sourceView = v
        a.popoverPresentationController?.sourceRect = v.bounds
        present(a, animated: true, completion: nil)
    }
}

/// Một dòng video liên quan: ảnh nhỏ + tiêu đề + kênh.
final class RelatedRow: UIControl {
    let video: Video
    private let thumb = UIImageView()
    private let title = UILabel()
    private let sub = UILabel()
    private let dur = PaddedLabel()

    init(video: Video) {
        self.video = video
        super.init(frame: .zero)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = 6
        thumb.backgroundColor = Theme.card
        thumb.isUserInteractionEnabled = false
        thumb.setRemote(Core.shared.thumbURL(video.id))
        title.text = video.title
        title.numberOfLines = 2
        title.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Theme.text
        sub.text = [video.channel ?? "", video.meta].filter { !$0.isEmpty }.joined(separator: "\n")
        sub.numberOfLines = 2
        sub.font = UIFont.systemFont(ofSize: 13)
        sub.textColor = Theme.sub
        dur.text = video.live ? "TRỰC TIẾP" : Fmt.duration(video.duration)
        dur.isHidden = dur.text?.isEmpty ?? true
        dur.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        dur.textColor = .white
        dur.backgroundColor = UIColor(white: 0, alpha: 0.75)
        dur.layer.cornerRadius = 3
        dur.clipsToBounds = true
        [thumb, title, sub].forEach { addSubview($0); $0.isUserInteractionEnabled = false }
        thumb.addSubview(dur)
        heightAnchor.constraint(equalToConstant: 96).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let tw: CGFloat = 170, th: CGFloat = 96
        thumb.frame = CGRect(x: 0, y: 0, width: tw, height: th)
        dur.sizeToFit()
        dur.frame.origin = CGPoint(x: tw - dur.frame.width - 4, y: th - dur.frame.height - 4)
        let x = tw + 12, w = bounds.width - x
        let ts = title.sizeThatFits(CGSize(width: w, height: 40))
        title.frame = CGRect(x: x, y: 2, width: w, height: min(ts.height, 40))
        sub.frame = CGRect(x: x, y: title.frame.maxY + 4, width: w, height: 34)
    }
}
