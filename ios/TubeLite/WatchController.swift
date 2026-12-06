import UIKit
import AVFoundation
import AVKit

/// Màn hình xem video (trình phát nổi của RootController: toàn màn hình, thu nhỏ, mini-player, PiP).
final class WatchController: UIViewController, UITextViewDelegate, UIScrollViewDelegate, AVPictureInPictureControllerDelegate, UIGestureRecognizerDelegate {
    private var video: Video
    private var startAt: Double?
    private var resumeAt: Double = 0
    /// Hàng chờ (playlist hoặc danh sách đang xem) và vị trí hiện tại trong đó.
    private var queue: [Video]
    private var queueIndex = 0
    var audioOnly = Library.shared.audioOnly
    private var loop = false
    private var isMinimized = false
    private var pip: AVPictureInPictureController?
    private var holdSavedSpeed: Float?

    private let topBar = UIView()
    private let minButton = UIButton(type: .custom)
    private let topTitle = UILabel()
    private let topMore = UIButton(type: .custom)
    private let topLine = UIView()

    private let miniBar = UIView()
    private let miniTitle = UILabel()
    private let miniChannel = UILabel()
    private let miniVideoCover = UIView()
    private let miniControls = UIView()
    private let miniScrim = UIView()
    private let miniExpand = UIButton(type: .custom)
    private let miniClose = UIButton(type: .custom)
    private let miniPlay = UIButton(type: .custom)
    private let miniNext = UIButton(type: .custom)
    private let miniTime = UILabel()
    private let miniTrack = UIView()
    private let miniProgress = UIView()
    private var miniControlsShown = true
    private var miniHideTimer: Timer?

    private let player = AVPlayer()
    private lazy var playerView = PlayerView(player: player)
    private lazy var loader = StreamLoader(player: player)
    private var poster: UIImageView { return playerView.poster }
    /// Toàn màn hình (bấm nút ở góc trình phát).
    private var isFull = false
    /// Video đã báo "bắt đầu xem" về tài khoản YouTube (để ghi Lịch sử xem).
    private var reportedId: String?
    /// Nơi neo bảng chọn (nút cài đặt trên trình phát khi mở từ đó).
    private var sheetAnchor: UIView?
    private let overlay = UIView()
    private let overlaySpinner = UIActivityIndicatorView(style: .whiteLarge)
    private let overlayLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let skipButton = UIButton(type: .custom)
    private let segBar = SegmentBar()
    /// Dòng tên chương đang xem (bấm để mở danh sách chương), như YouTube.
    private let chapterLine = UIButton(type: .custom)

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    /// Khung chứa trình phát + thanh tua: nằm trong trang (cuộn cùng trang như YouTube),
    /// chuyển ra ngoài khi toàn màn hình.
    private let host = UIView()
    /// Cột phải (ngang, iPad): hàng chờ + video liên quan.
    private let side = UIStackView()
    /// Cột phải cuộn riêng (video cố định, mô tả/bình luận và đề xuất cuộn độc lập như YouTube iPad).
    private let sideScroll = UIScrollView()
    private var twoColumns = false
    /// Bình luận hiện sẵn trong trang.
    private let comments = InlineComments()
    private let titleLabel = UILabel()
    private let metaLabel = UILabel()
    private let channelButton = UIButton(type: .custom)
    private let avatarView = UIImageView()
    private let subButton = UIButton(type: .system)
    private let actionsScroll = UIScrollView()
    private let actions = UIStackView()
    private let laterButton = UIButton(type: .system)
    private let likeButton = UIButton(type: .system)
    private let dislikeButton = UIButton(type: .system)
    private let downloadButton = UIButton(type: .system)
    private let chatButton = UIButton(type: .system)
    private var liked = false
    private var disliked = false
    private let qualityButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let commentsButton = UIButton(type: .system)
    private let chaptersButton = UIButton(type: .system)
    private let audioButton = UIButton(type: .system)
    private let contentsPanel = VideoContentsPanel()
    private var keyboardHeight: CGFloat = 0
    private let descView = UITextView()
    private let descBox = UIView()
    private let queueTitle = UILabel()
    private let queueStack = UIStackView()
    private let relatedTitle = UILabel()
    private let relatedStack = UIStackView()

    private var details: [String: Any] = [:]
    private var related: [Video] = []
    private var chapters: [(title: String, t: Double)] = []
    private var qualities: [Int] = []
    private var quality = Library.shared.quality
    private var speed: Float = 1
    private var segments: [[String: Any]] = []
    private var handledSegments = Set<String>()
    private var askSegment: [String: Any]?
    private var votes: [String: Any]?
    private var rateObs: NSKeyValueObservation?
    private var timeObs: Any?
    private var stallTimer: Timer?
    private var stallSeconds = 0
    /// Tạm dừng lâu (≥ 10 phút) thì link luồng có thể đã hết hạn: lúc phát lại mà
    /// đứng 6 giây là nạp lại ngay, không đợi 30 giây (Stream Tube 1.0.5, #448).
    private var pausedSince: Date?
    private var resumedAfterLongPause: Date?
    private var stalled = 0
    private var lastBuffered = 0.0
    /// Vị trí đang xem gần nhất (cập nhật 0,4 giây một lần, kể cả khi tua)
    private var lastPos = 0.0
    private var lastTick = 0.0
    private var fastObs: Any?
    private var lastSave: Double = 0
    private var descExpanded = false
    private var renderedDesc: String?
    private var renderedQueueSig = ""
    private var renderedRelatedIds: [String] = []
    private var prefetchedNextId: String?

    var currentVideoId: String { return video.id }

    init(video: Video, start: Double?, queue: [Video] = []) {
        self.video = video
        self.startAt = start
        self.queue = queue
        super.init(nibName: nil, bundle: nil)
        if let i = queue.firstIndex(of: video) { queueIndex = i }
        title = video.title
    }

    required init?(coder: NSCoder) { fatalError() }

    func loadThumbIfNeeded() {
        if thumb.image != nil || thumb.isLoadingRemote { return }
        if let t = video.dearrowTime {
            thumb.setRemote(Core.shared.local("/dthumb/\(video.id)?t=\(t)"), fallback: Core.shared.thumbURL(video.id), maxPixel: 640)
        } else {
            thumb.setRemote(Core.shared.thumbURL(video.id), maxPixel: 640)
        }
    }

    func cancelThumb() {
        thumb.cancelRemote()
    }

    /// Trang xem đang giữ quyền phát (mỗi lúc chỉ một).
    private static weak var active: WatchController?

    private func claimPlayback() {
        guard WatchController.active !== self else { return }
        WatchController.active?.yieldPlayback()
        WatchController.active = self
    }

    /// Trang khác bắt đầu phát: dừng video này (vẫn giữ chỗ đang xem để phát tiếp).
    private func yieldPlayback() {
        saveProgress(force: true)
        reportProgress(stop: true)
        playerView.upNext.stop()
        upNextVideo = nil
        playerView.endScreen.suppressed = false
        player.pause()
        loader.cancel()
    }

    deinit {
        if let t = timeObs { player.removeTimeObserver(t) }
        if let t = fastObs { player.removeTimeObserver(t) }
        stallTimer?.invalidate()
        miniHideTimer?.invalidate()
        if isViewLoaded { playerView.upNext.stop() }
        loader.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func open(_ v: Video, start: Double?, queue: [Video] = [], audioOnly: Bool = false) {
        self.queue = queue
        self.queueIndex = queue.firstIndex(of: v) ?? 0
        self.audioOnly = audioOnly
        self.holdSavedSpeed = nil
        if isFull { toggleFull() }
        if isViewLoaded {
            load(v, start: start)
        } else {
            self.video = v
            self.startAt = start
        }
    }

    func setMinimized(_ on: Bool) {
        isMinimized = on
        if on && isFull {
            isFull = false
            playerView.isFullscreen = false
            UIApplication.shared.isStatusBarHidden = false
        }
        view.backgroundColor = on ? Theme.card : Theme.bg
        playerView.hideOtherVideos()
        playerView.controls.isHidden = on
        playerView.isUserInteractionEnabled = !on
        miniVideoCover.isHidden = !on
        miniBar.isHidden = !on
        if on {
            showMiniControls(autoHide: player.rate > 0)
        } else {
            miniHideTimer?.invalidate()
            miniHideTimer = nil
            segBar.isHidden = false
            chapterLine.isHidden = chapters.isEmpty
            overlay.isHidden = (overlayLabel.text == nil)
            skipButton.isHidden = (askSegment == nil)
            DispatchQueue.main.async { [weak self] in self?.loadVisibleRelatedThumbs() }
        }
        updateMiniBar()
        view.setNeedsLayout()
    }

    func enqueueNext(_ v: Video) {
        if queue.isEmpty { queue = [video] }
        let at = min(queueIndex + 1, queue.count)
        queue.insert(v, at: at)
        renderInfo()
        updateButtons()
        updateNowPlaying(force: true)
    }

    func enqueueEnd(_ v: Video) {
        if queue.isEmpty { queue = [video] }
        queue.append(v)
        renderInfo()
        updateButtons()
        updateNowPlaying(force: true)
    }

    func shutdown() {
        reportProgress(stop: true)
        saveProgress(force: true)
        if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
        NowPlaying.shared.clear()
        miniHideTimer?.invalidate()
        miniHideTimer = nil
        stallTimer?.invalidate()
        stallTimer = nil
        if isViewLoaded { playerView.upNext.stop() }
        upNextVideo = nil
        player.pause()
        loader.cancel()
        player.replaceCurrentItem(with: nil)
        if WatchController.active === self { WatchController.active = nil }
    }

    // MARK: Dựng giao diện

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg

        topBar.backgroundColor = Theme.bar
        minButton.setImage(Icons.chevronDown(), for: .normal)
        minButton.tintColor = Theme.text
        minButton.addTarget(self, action: #selector(minimizeTap), for: .touchUpInside)
        topTitle.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        topTitle.textColor = Theme.text
        topMore.setImage(Icons.more(), for: .normal)
        topMore.tintColor = Theme.text
        topMore.addTarget(self, action: #selector(moreMenu(_:)), for: .touchUpInside)
        topLine.backgroundColor = Theme.line
        [minButton, topTitle, topMore, topLine].forEach { topBar.addSubview($0) }
        view.addSubview(topBar)

        miniBar.backgroundColor = Theme.card
        miniBar.isHidden = true
        miniTitle.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        miniTitle.textColor = Theme.text
        miniChannel.font = UIFont.systemFont(ofSize: 12)
        miniChannel.textColor = Theme.sub
        [miniTitle, miniChannel].forEach { miniBar.addSubview($0) }
        let miniTap = UITapGestureRecognizer(target: self, action: #selector(expandTap))
        miniTap.delegate = self
        miniBar.addGestureRecognizer(miniTap)
        let miniSwipe = UISwipeGestureRecognizer(target: self, action: #selector(expandTap))
        miniSwipe.direction = .up
        miniBar.addGestureRecognizer(miniSwipe)
        view.addSubview(miniBar)

        host.addSubview(playerView)
        playerView.onSeek = { [weak self] t in self?.seek(to: t, scrollTop: false) }
        playerView.onPlayPause = { [weak self] in self?.togglePlay() }
        playerView.onNext = { [weak self] in self?.playNext() }
        playerView.onPrev = { [weak self] in self?.playPrev() }
        playerView.onFullscreen = { [weak self] in self?.toggleFull() }
        playerView.onPiP = { [weak self] in self?.togglePiP() }
        playerView.onHoldSpeed = { [weak self] on in self?.setHoldSpeed(on) }
        playerView.onSwipeUp = { [weak self] in
            guard let self = self, !self.isFull, !self.isMinimized else { return }
            self.toggleFull()
        }
        playerView.onSwipeDown = { [weak self] in
            guard let self = self else { return }
            if self.isFull { self.toggleFull() } else { RootController.shared?.minimize() }
        }
        playerView.onSettings = { [weak self] v in self?.playerSettings(from: v) }
        playerView.onLike = { [weak self] in self?.toggleLike() }
        playerView.onDislike = { [weak self] in self?.toggleDislike() }
        playerView.onSave = { [weak self] in self?.toggleLater() }
        playerView.onShare = { [weak self] v in self?.shareVideo(from: v) }
        playerView.onMore = { [weak self] v in self?.moreMenu(v) }
        playerView.onComments = { [weak self] in self?.showCommentsFromFull() }
        playerView.onOtherVideos = { [weak self] in self?.otherVideos() }
        playerView.onControlsChanged = { [weak self] shown in
            guard let self = self, self.isFull else { return }
            UIView.animate(withDuration: 0.2) { self.segBar.alpha = shown ? 1 : 0 }
        }
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer: playerView.playerLayer)
            pip?.delegate = self
        }

        overlay.backgroundColor = UIColor(white: 0, alpha: 0.55)
        overlayLabel.textColor = .white
        overlayLabel.font = UIFont.systemFont(ofSize: 15)
        overlayLabel.numberOfLines = 0
        overlayLabel.textAlignment = .center
        retryButton.setTitle("Thử lại", for: .normal)
        retryButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        retryButton.addTarget(self, action: #selector(retry), for: .touchUpInside)
        [overlaySpinner, overlayLabel, retryButton].forEach { overlay.addSubview($0) }
        host.addSubview(overlay)

        skipButton.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        skipButton.setTitleColor(.white, for: .normal)
        skipButton.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        skipButton.contentEdgeInsets = UIEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        skipButton.layer.cornerRadius = 8
        skipButton.layer.borderColor = UIColor(white: 1, alpha: 0.3).cgColor
        skipButton.layer.borderWidth = 1
        skipButton.isHidden = true
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)
        host.addSubview(skipButton)
        host.addSubview(segBar)
        segBar.onSeek = { [weak self] t in self?.seek(to: t) }
        chapterLine.contentHorizontalAlignment = .left
        chapterLine.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        chapterLine.setTitleColor(Theme.text, for: .normal)
        chapterLine.titleLabel?.lineBreakMode = .byTruncatingTail
        chapterLine.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        chapterLine.addTarget(self, action: #selector(showChapters), for: .touchUpInside)
        chapterLine.isHidden = true
        host.addSubview(chapterLine)

        scroll.alwaysBounceVertical = true
        scroll.indicatorStyle = Theme.dark ? .white : .black
        view.addSubview(scroll)
        view.addSubview(host)
        scroll.contentInsetAdjustmentBehavior = .never
        sideScroll.contentInsetAdjustmentBehavior = .never
        sideScroll.alwaysBounceVertical = true
        sideScroll.delegate = self
        sideScroll.indicatorStyle = scroll.indicatorStyle
        side.axis = .vertical
        side.spacing = 10
        sideScroll.addSubview(side)
        view.addSubview(sideScroll)

        miniVideoCover.isHidden = true
        miniVideoCover.backgroundColor = .clear
        miniScrim.backgroundColor = UIColor(white: 0, alpha: 0.32)
        miniScrim.isUserInteractionEnabled = false
        miniExpand.setImage(Icons.expandPlayer(), for: .normal)
        miniExpand.tintColor = .white
        miniExpand.addTarget(self, action: #selector(expandTap), for: .touchUpInside)
        miniClose.setImage(Icons.close(), for: .normal)
        miniClose.tintColor = .white
        miniClose.addTarget(self, action: #selector(miniCloseTap), for: .touchUpInside)
        miniPlay.setImage(Icons.play(), for: .normal)
        miniPlay.tintColor = .white
        miniPlay.backgroundColor = UIColor(white: 0, alpha: 0.45)
        miniPlay.layer.cornerRadius = 24
        miniPlay.addTarget(self, action: #selector(miniPlayTap), for: .touchUpInside)
        miniNext.setImage(Icons.next(), for: .normal)
        miniNext.tintColor = .white
        miniNext.addTarget(self, action: #selector(miniNextTap), for: .touchUpInside)
        miniTime.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        miniTime.textColor = .white
        miniTime.shadowColor = UIColor(white: 0, alpha: 0.75)
        miniTime.shadowOffset = CGSize(width: 0, height: 1)
        miniTrack.backgroundColor = UIColor(white: 1, alpha: 0.25)
        miniTrack.isUserInteractionEnabled = false
        miniProgress.backgroundColor = Theme.accent
        miniProgress.isUserInteractionEnabled = false
        [miniScrim, miniExpand, miniClose, miniPlay, miniNext, miniTime].forEach { miniControls.addSubview($0) }
        [miniControls, miniTrack, miniProgress].forEach { miniVideoCover.addSubview($0) }
        let miniCoverTap = UITapGestureRecognizer(target: self, action: #selector(miniVideoTap))
        miniCoverTap.delegate = self
        miniVideoCover.addGestureRecognizer(miniCoverTap)
        view.addSubview(miniVideoCover)
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 12, left: 16, bottom: 30, right: 16)
        scroll.addSubview(stack)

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
        chip(subButton)
        subButton.addTarget(self, action: #selector(toggleSub), for: .touchUpInside)
        chRow.addArrangedSubview(avatarView)
        chRow.addArrangedSubview(channelButton)
        chRow.addArrangedSubview(subButton)
        subButton.setContentHuggingPriority(.required, for: .horizontal)
        subButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(chRow)

        // Hàng nút (cuộn ngang)
        actions.axis = .horizontal
        actions.spacing = 8
        actions.alignment = .center
        for b in [chatButton, likeButton, dislikeButton, downloadButton, laterButton, qualityButton, speedButton, audioButton, chaptersButton, commentsButton] {
            chip(b)
            actions.addArrangedSubview(b)
        }
        laterButton.addTarget(self, action: #selector(toggleLater), for: .touchUpInside)
        likeButton.addTarget(self, action: #selector(toggleLike), for: .touchUpInside)
        dislikeButton.addTarget(self, action: #selector(toggleDislike), for: .touchUpInside)
        downloadButton.addTarget(self, action: #selector(download), for: .touchUpInside)
        chatButton.addTarget(self, action: #selector(openChat), for: .touchUpInside)
        NotificationCenter.default.addObserver(self, selector: #selector(downloadsChanged), name: .downloadsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyVolume), name: .volumeSettingChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        playerView.endScreen.onOpen = { [weak self] c in self?.openEndCard(c) }
        playerView.upNext.onPlay = { [weak self] in self?.playUpNext() }
        playerView.upNext.onCancel = { [weak self] in
            self?.upNextVideo = nil
            self?.playerView.endScreen.suppressed = false
        }
        qualityButton.addTarget(self, action: #selector(chooseQuality), for: .touchUpInside)
        speedButton.addTarget(self, action: #selector(chooseSpeed), for: .touchUpInside)
        audioButton.addTarget(self, action: #selector(toggleAudio), for: .touchUpInside)
        chaptersButton.addTarget(self, action: #selector(showChapters), for: .touchUpInside)
        commentsButton.addTarget(self, action: #selector(openComments), for: .touchUpInside)
        actionsScroll.showsHorizontalScrollIndicator = false
        actionsScroll.addSubview(actions)
        actions.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            actions.topAnchor.constraint(equalTo: actionsScroll.topAnchor),
            actions.bottomAnchor.constraint(equalTo: actionsScroll.bottomAnchor),
            actions.leadingAnchor.constraint(equalTo: actionsScroll.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo: actionsScroll.trailingAnchor),
            actions.heightAnchor.constraint(equalTo: actionsScroll.heightAnchor),
            actionsScroll.heightAnchor.constraint(equalToConstant: 36),
        ])
        stack.addArrangedSubview(actionsScroll)

        // Mô tả
        descView.isEditable = false
        descView.isScrollEnabled = false
        descView.backgroundColor = .clear
        descView.textContainerInset = .zero
        descView.textContainer.lineFragmentPadding = 0
        descView.textContainer.maximumNumberOfLines = 4
        descView.textContainer.lineBreakMode = .byTruncatingTail
        descView.delegate = self
        descView.linkTextAttributes = [.foregroundColor: Theme.accent]
        descView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleDesc)))
        descBox.backgroundColor = Theme.card
        descBox.layer.cornerRadius = 10
        descBox.addSubview(descView)
        descView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            descView.topAnchor.constraint(equalTo: descBox.topAnchor, constant: 10),
            descView.bottomAnchor.constraint(equalTo: descBox.bottomAnchor, constant: -10),
            descView.leadingAnchor.constraint(equalTo: descBox.leadingAnchor, constant: 12),
            descView.trailingAnchor.constraint(equalTo: descBox.trailingAnchor, constant: -12),
        ])
        stack.addArrangedSubview(descBox)

        for (l, s) in [(queueTitle, queueStack), (relatedTitle, relatedStack)] {
            l.font = UIFont.systemFont(ofSize: 17, weight: .bold)
            l.textColor = Theme.text
            s.axis = .vertical
            s.spacing = 10
            stack.addArrangedSubview(l)
            stack.addArrangedSubview(s)
        }
        stack.addArrangedSubview(comments)
        stack.setCustomSpacing(18, after: descBox)
        stack.setCustomSpacing(18, after: queueStack)
        stack.setCustomSpacing(18, after: relatedStack)
        comments.onSeek = { [weak self] t in self?.seek(to: t) }
        comments.onLayout = { [weak self] in self?.view.setNeedsLayout() }
        comments.onToast = { [weak self] msg in
            guard let self = self else { return }
            toast(self, msg)
        }
        comments.onFocusInput = { [weak self] input in
            guard let self = self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                let rect = input.convert(input.bounds, to: self.scroll)
                self.scroll.scrollRectToVisible(rect.insetBy(dx: 0, dy: -20), animated: true)
            }
        }
        comments.onPostComment = { [weak self] text, done in
            self?.postComment(text: text, done: done)
        }
        comments.onPostReply = { [weak self] parentId, text, done in
            self?.postReply(parentId: parentId, text: text, done: done)
        }
        comments.onCommentAction = { [weak self] parentId, commentId, kind, done in
            self?.performCommentAction(parentId: parentId, commentId: commentId, kind: kind, done: done)
        }
        comments.onReplies = { [weak self] r, c in
            let vc = CommentsController(replies: r, parent: c)
            vc.onSeek = { t in
                self?.seek(to: t)
                RootController.shared?.expand(animated: true)
            }
            RootController.shared?.minimizeAndPush(vc)
        }
        contentsPanel.isHidden = true
        contentsPanel.onSeek = { [weak self] t in self?.seek(to: t, scrollTop: false) }
        contentsPanel.onClose = { [weak self] in self?.hideContentsPanel() }
        view.insertSubview(contentsPanel, belowSubview: miniVideoCover)
        scroll.keyboardDismissMode = .interactive
        scroll.delegate = self
        relatedTitle.text = "Video liên quan"

        // Trình phát
        loader.onStatus = { [weak self] t in self?.setOverlay(t) }
        loader.onFail = { [weak self] m in self?.setOverlay("Không phát được: \(m)", busy: false, retry: true) }
        loader.onInfo = { [weak self] d in self?.gotPlayInfo(d) }
        loader.onReady = { [weak self] in self?.ready() }
        loader.onMidwayFail = { [weak self] in
            self?.rememberPosition()
            self?.setOverlay("Đang nối lại…")
        }
        loader.preferFreshRecovery = { [weak self] in
            guard let self = self, self.isAfterLongPause else { return false }
            self.resumedAfterLongPause = nil
            return true
        }
        timeObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1), queue: .main) { [weak self] _ in
            self?.saveProgress(force: false)
            self?.reportProgress(stop: false)
        }
        fastObs = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 10), queue: .main) { [weak self] t in
            self?.tick(t.seconds)
        }
        rateObs = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let p = self.player
                // chỉ một video phát cùng lúc: trang này phát thì trang khác dừng
                if p.rate > 0 { self.claimPlayback() }
                if p.rate == 0 {
                    if self.pausedSince == nil { self.pausedSince = Date() }
                    self.saveProgress(force: false)
                } else {
                    if let since = self.pausedSince, Date().timeIntervalSince(since) >= 600 {
                        self.resumedAfterLongPause = Date()
                        Core.shared.log("phát lại sau khi dừng \(Int(Date().timeIntervalSince(since) / 60)) phút")
                    }
                    self.pausedSince = nil
                }
                // AVPlayerViewController đặt lại 1x khi bấm phát: giữ tốc độ đã chọn
                if p.rate > 0 && abs(p.rate - self.speed) > 0.01 { p.rate = self.speed }
                self.updateMiniBar()
                if self.isMinimized {
                    if p.rate == 0 {
                        self.showMiniControls(autoHide: false)
                    } else if self.miniControlsShown {
                        self.showMiniControls(autoHide: true)
                    }
                }
                self.updateNowPlaying(force: true)
            }
        }
        stallTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.watchdog() }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(didEnd(_:)), name: .AVPlayerItemDidPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(failedMidway(_:)), name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(goBackground), name: .appBackground, object: nil)
        nc.addObserver(self, selector: #selector(goForeground), name: .appForeground, object: nil)

        setupNowPlaying()
        load(video, start: startAt)
    }

    private func chip(_ b: UIButton) {
        b.backgroundColor = Theme.card
        b.layer.cornerRadius = 16
        b.contentEdgeInsets = UIEdgeInsets(top: 7, left: 13, bottom: 7, right: 13)
        b.imageEdgeInsets = UIEdgeInsets(top: 0, left: -3, bottom: 0, right: 5)
        b.titleEdgeInsets = UIEdgeInsets(top: 0, left: 2, bottom: 0, right: -2)
        b.imageView?.contentMode = .scaleAspectFit
        b.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        b.setTitleColor(Theme.text, for: .normal)
        b.tintColor = Theme.text
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let b = view.bounds
        if isMinimized {
            topBar.isHidden = true
            scroll.isHidden = true
            sideScroll.isHidden = true
            contentsPanel.isHidden = true
            segBar.isHidden = true
            chapterLine.isHidden = true
            overlay.isHidden = true
            skipButton.isHidden = true
            let infoH = RootController.miniInfoHeight
            let videoH = max(0, b.height - infoH)
            host.frame = CGRect(x: 0, y: 0, width: b.width, height: videoH)
            layoutPlayer(host.bounds)
            playerView.layer.cornerRadius = 0
            miniVideoCover.isHidden = false
            miniVideoCover.frame = host.frame
            miniControls.frame = miniVideoCover.bounds
            miniScrim.frame = miniControls.bounds
            miniExpand.frame = CGRect(x: 4, y: 4, width: 36, height: 36)
            miniClose.frame = CGRect(x: b.width - 40, y: 4, width: 36, height: 36)
            miniPlay.frame = CGRect(x: (b.width - 48) / 2, y: (videoH - 48) / 2, width: 48, height: 48)
            miniNext.frame = CGRect(x: miniPlay.frame.maxX + 12, y: (videoH - 36) / 2, width: 36, height: 36)
            miniTime.frame = CGRect(x: 8, y: max(0, videoH - 22), width: max(0, b.width - 16), height: 16)
            let pH: CGFloat = 2.5
            miniTrack.frame = CGRect(x: 0, y: max(0, videoH - pH), width: b.width, height: pH)
            let frac = segBar.duration > 0 ? CGFloat(max(0, min(1, segBar.position / segBar.duration))) : 0
            miniProgress.frame = CGRect(x: 0, y: miniTrack.frame.minY, width: b.width * frac, height: pH)
            miniBar.isHidden = false
            miniBar.frame = CGRect(x: 0, y: videoH, width: b.width, height: infoH)
            miniTitle.frame = CGRect(x: 12, y: 9, width: max(0, b.width - 24), height: 18)
            miniChannel.frame = CGRect(x: 12, y: 29, width: max(0, b.width - 24), height: 16)
            return
        }
        miniVideoCover.isHidden = true
        miniBar.isHidden = true
        let top = view.safeAreaInsets.top
        let bottom = view.safeAreaInsets.bottom
        let barH: CGFloat = segBar.isHidden ? 0 : SegmentBar.height
        if isFull {
            topBar.isHidden = true
            sideScroll.isHidden = true
            host.frame = b
            playerView.layer.cornerRadius = 0
            overlay.layer.cornerRadius = 0
            let inset = max(bottom, 12)
            layoutPlayer(CGRect(origin: .zero, size: b.size))
            let rowH = PlayerView.actionRowHeight
            segBar.frame = CGRect(x: 20, y: b.height - inset - rowH - barH, width: b.width - 40, height: barH)
            playerView.bottomInset = inset + rowH + barH
            scroll.isHidden = true
            chapterLine.alpha = 0
            if !contentsPanel.isHidden {
                let pw = min(380, b.width * 0.44)
                let py = max(top, 16)
                contentsPanel.frame = CGRect(x: b.width - pw - 12, y: py, width: pw, height: max(200, b.height - py - max(bottom, 12)))
            }
            return
        }
        topBar.isHidden = false
        let topBarH = top + 44
        topBar.frame = CGRect(x: 0, y: 0, width: b.width, height: topBarH)
        minButton.frame = CGRect(x: 8, y: top, width: 44, height: 44)
        topMore.frame = CGRect(x: b.width - 52, y: top, width: 44, height: 44)
        topTitle.frame = CGRect(x: 56, y: top, width: max(0, b.width - 112), height: 44)
        topLine.frame = CGRect(x: 0, y: topBarH - 1 / UIScreen.main.scale, width: b.width, height: 1 / UIScreen.main.scale)

        scroll.isHidden = false
        chapterLine.alpha = 1
        segBar.alpha = 1
        playerView.bottomInset = 0

        // Video cố định ở trên. Ngang trên iPad: hai cột như YouTube, phần dưới video
        // (mô tả, bình luận) và cột đề xuất bên phải cuộn riêng.
        let wide = b.width >= 900
        if wide != twoColumns { setColumns(wide) }
        sideScroll.isHidden = !wide
        let m: CGFloat = wide ? 20 : 0
        let sideW: CGFloat = wide ? min(400, floor(b.width * 0.36)) : 0
        let leftW = wide ? b.width - sideW - m * 3 : b.width
        var ph = round(leftW * 9 / 16)
        if b.width > b.height { ph = min(ph, (b.height - topBarH - bottom) * (wide ? 0.62 : 0.72)) }
        let pw = wide ? round(min(leftW, ph * 16 / 9)) : leftW
        let chH: CGFloat = chapterLine.isHidden ? 0 : 30
        host.frame = CGRect(x: m, y: topBarH + (wide ? 12 : 0), width: leftW, height: ph + barH + chH)
        layoutPlayer(CGRect(x: (leftW - pw) / 2, y: 0, width: pw, height: ph))
        playerView.layer.cornerRadius = wide ? 12 : 0
        overlay.layer.cornerRadius = playerView.layer.cornerRadius
        overlay.clipsToBounds = true
        segBar.frame = CGRect(x: 0, y: ph, width: leftW, height: barH)
        chapterLine.frame = CGRect(x: 0, y: ph + barH, width: leftW, height: chH)

        scroll.frame = CGRect(x: m, y: host.frame.maxY, width: leftW, height: b.height - host.frame.maxY)
        scroll.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: keyboardHeight, right: 0)
        scroll.scrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottom + keyboardHeight, right: 0)
        let sz = stack.systemLayoutSizeFitting(CGSize(width: leftW, height: 0),
                                               withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        stack.frame = CGRect(x: 0, y: 0, width: leftW, height: sz.height)
        scroll.contentSize = CGSize(width: leftW, height: sz.height + bottom)
        if wide {
            sideScroll.frame = CGRect(x: m * 2 + leftW, y: topBarH, width: sideW, height: b.height - topBarH)
            sideScroll.scrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottom, right: 0)
            let ss = side.systemLayoutSizeFitting(CGSize(width: sideW, height: 0),
                                                  withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            side.frame = CGRect(x: 0, y: 12, width: sideW, height: ss.height)
            sideScroll.contentSize = CGSize(width: sideW, height: side.frame.maxY + 24 + bottom)
            if !contentsPanel.isHidden {
                contentsPanel.frame = CGRect(x: m * 2 + leftW, y: topBarH + 12, width: sideW, height: max(200, b.height - topBarH - 12 - max(bottom, 12)))
            }
        } else if !contentsPanel.isHidden {
            contentsPanel.frame = CGRect(x: 12, y: host.frame.maxY + 8, width: max(200, b.width - 24), height: max(200, b.height - host.frame.maxY - 8 - max(bottom, 12)))
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !isMinimized && !isFull {
            loadVisibleRelatedThumbs()
        }
    }

    /// Trình phát và lớp phủ (đang tải, nút bỏ qua) trong khung `pf` của `host`.
    private func layoutPlayer(_ pf: CGRect) {
        playerView.frame = pf
        overlay.frame = pf
        overlaySpinner.center = CGPoint(x: pf.width / 2, y: pf.height / 2 - 20)
        let lw = min(pf.width - 40, 520)
        let ls = overlayLabel.sizeThatFits(CGSize(width: lw, height: 200))
        overlayLabel.frame = CGRect(x: (pf.width - lw) / 2, y: pf.height / 2 + 4, width: lw, height: ls.height)
        retryButton.sizeToFit()
        retryButton.center = CGPoint(x: pf.width / 2, y: overlayLabel.frame.maxY + 22)
        skipButton.sizeToFit()
        skipButton.frame.origin = CGPoint(x: pf.maxX - skipButton.bounds.width - 14, y: pf.maxY - skipButton.bounds.height - 60)
    }

    /// Chuyển hàng chờ + video liên quan sang cột phải (hai cột) hoặc về dưới thông tin video.
    private func setColumns(_ two: Bool) {
        twoColumns = two
        let moving: [UIView] = [queueTitle, queueStack, relatedTitle, relatedStack]
        for v in moving + [comments] {
            (v.superview as? UIStackView)?.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        // hai cột: bình luận ngay dưới mô tả (cột trái); một cột: sau video liên quan
        let target = two ? side : stack
        if two { stack.addArrangedSubview(comments) }
        moving.forEach { target.addArrangedSubview($0) }
        if !two { stack.addArrangedSubview(comments) }
        stack.setCustomSpacing(18, after: descBox)
        stack.setCustomSpacing(18, after: relatedStack)
        if !two { stack.setCustomSpacing(18, after: queueStack) } else { side.setCustomSpacing(18, after: queueStack) }
        side.isHidden = !two
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isFull {
            isFull = false
            playerView.isFullscreen = false
            UIApplication.shared.isStatusBarHidden = false
        }
    }

    // MARK: Nạp video (lần đầu, hoặc khi tự phát video tiếp theo)

    private func load(_ v: Video, start: Double?) {
        saveProgress(force: true)
        reportProgress(stop: true)
        view.endEditing(true)
        contentsPanel.isHidden = true
        playerView.isLocked = false
        comments.clear()
        video = v
        liked = false
        disliked = false
        lastPos = 0
        title = v.title
        topTitle.text = v.title
        playerView.title = v.title
        playerView.hideOtherVideos()
        details = [:]
        related = []
        chapters = []
        segments = []
        handledSegments = []
        askSegment = nil
        votes = nil
        player.isMuted = false
        loudnessDb = nil
        applyVolume()
        upNextVideo = nil
        pausedSince = nil
        resumedAfterLongPause = nil
        holdSavedSpeed = nil
        renderedDesc = nil
        renderedQueueSig = ""
        renderedRelatedIds = []
        prefetchedNextId = nil
        playerView.upNext.stop()
        playerView.endScreen.suppressed = false
        playerView.endScreen.set([])
        skipButton.isHidden = true
        segBar.segments = []
        segBar.chapters = []
        segBar.chapterTitles = []
        chapterLine.isHidden = true
        segBar.duration = v.duration ?? 0
        if let s = start {
            resumeAt = s
        } else if let h = Library.shared.position(of: v.id), h.duration <= 0 || h.position < h.duration - 15 {
            resumeAt = h.position
        } else {
            resumeAt = 0
        }
        speed = Library.shared.speed(forChannel: v.channelId) ?? speed
        poster.setRemote(Core.shared.thumbURL(v.id, hq: true), maxPixel: 1280)
        renderInfo()
        updateButtons()
        updateMiniBar()
        updateNowPlaying(force: true)
        scroll.setContentOffset(.zero, animated: false)
        sideScroll.setContentOffset(.zero, animated: false)
        startPlayback()
        loadDetails()
        let id = v.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self = self, self.video.id == id else { return }
            self.loadExtras()
            self.loadSponsor()
            self.loadVotes()
        }
    }

    // MARK: Thẻ cuối video, Video tiếp theo, âm lượng (theo Stream Tube 1.0.5 / Android 1.2.0)

    private var loudnessDb: Double?
    private var upNextVideo: Video?

    private func loadExtras(attempt: Int = 0) {
        let id = video.id
        Core.shared.call("player_extras", ["id": id]) { [weak self] r in
            guard let self = self, self.video.id == id else { return }
            guard case .success(let v) = r, let d = v as? [String: Any] else {
                if attempt < 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self = self, self.video.id == id else { return }
                        self.loadExtras(attempt: attempt + 1)
                    }
                }
                return
            }
            self.loudnessDb = (d["loudnessDb"] as? NSNumber)?.doubleValue
            self.applyVolume()
            self.playerView.endScreen.set(d["endscreen"] as? [[String: Any]] ?? [])
        }
    }

    /// YouTube chỉ giảm tiếng video quá to (loudnessDb > 0), không tăng video nhỏ.
    @objc private func applyVolume() {
        var v: Float = 1
        if Library.shared.normalizeVolume, let db = loudnessDb, db.isFinite, db > 0 {
            v = Float(pow(10, -min(db, 24) / 20))
        }
        player.volume = v
    }

    private func openEndCard(_ c: EndScreenView.Card) {
        switch c.kind {
        case "video":
            switchTo(Video(id: c.target, title: c.title))
        case "channel":
            RootController.shared?.minimizeAndPush(ChannelController(id: c.target, name: c.title.isEmpty ? nil : c.title))
        default:
            RootController.shared?.minimizeAndPush(PlaylistController(id: c.target, name: c.title.isEmpty ? nil : c.title))
        }
    }

    private func playUpNext() {
        guard let v = upNextVideo else { return }
        upNextVideo = nil
        playerView.endScreen.suppressed = false
        if let i = queue.firstIndex(of: v) { queueIndex = i }
        load(v, start: 0)
    }

    private func loadDetails(attempt: Int = 0) {
        let id = video.id
        Core.shared.call("video", ["id": id]) { [weak self] r in
            guard let self = self, self.video.id == id else { return }
            guard case .success(let v) = r, let d = v as? [String: Any] else {
                // trước đây lỗi là bỏ luôn: trang xem thiếu đề xuất / kênh mãi mãi
                if case .failure(let e) = r { Core.shared.log("[trang xem] \(id): \(e.message)") }
                if attempt < 3 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + [2.0, 5.0, 10.0][attempt]) { [weak self] in
                        guard let self = self, self.video.id == id else { return }
                        self.loadDetails(attempt: attempt + 1)
                    }
                }
                return
            }
            // thiếu đề xuất (trang xem chưa đọc được): hỏi lại một lần sau ít giây
            if attempt < 3, (d["related"] as? [Any])?.isEmpty ?? true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self = self, self.video.id == id, self.related.isEmpty else { return }
                    self.loadDetails(attempt: 3)
                }
            }
            self.details = d
            self.comments.reset(videoId: id, count: (d["commentCount"] as? NSNumber)?.doubleValue,
                                top: d["topComments"] as? Int, latest: d["latestComments"] as? Int)
            if let t = d["title"] as? String, !t.isEmpty {
                self.video.title = t
                self.title = t
                self.topTitle.text = t
                self.playerView.title = t
            }
            if let c = d["channel"] as? String { self.video.channel = c }
            if let c = d["channelId"] as? String {
                self.video.channelId = c
                if let s = Library.shared.speed(forChannel: c) { self.setSpeed(s, remember: false) }
            }
            if let a = d["avatar"] as? String { self.video.avatar = a }
            if let n = d["views"] as? NSNumber { self.video.views = n.doubleValue }
            if let n = d["date"] as? NSNumber { self.video.date = n.doubleValue }
            if let t = d["dateText"] as? String { self.video.dateText = t }
            if let l = d["live"] as? Bool { self.video.live = l }
            self.related = Branding.shared.apply(Library.shared.filter(Video.list(d["related"])))
            self.playerView.hasNext = self.queueIndex + 1 < self.queue.count || !self.related.isEmpty
            self.chapters = (d["chapters"] as? [[String: Any]] ?? []).compactMap { c in
                guard let t = (c["t"] as? NSNumber)?.doubleValue else { return nil }
                return (c["title"] as? String ?? "", t)
            }
            self.segBar.chapters = self.chapters.map { $0.t }
            self.segBar.chapterTitles = self.chapters.map { $0.title }
            if !self.isMinimized { self.chapterLine.isHidden = self.chapters.isEmpty }
            self.view.setNeedsLayout()
            self.renderInfo()
            self.updateButtons()
            self.updateMiniBar()
            self.updateNowPlaying(force: true)
        }
    }

    private func loadSponsor() {
        guard Library.shared.sbEnabled else { return }
        let id = video.id
        let cats = Library.sbDefaults.keys.filter { Library.shared.sbMode($0) != "off" }
        Core.shared.call("sponsor", ["id": id, "categories": Array(cats)]) { [weak self] r in
            guard let self = self, self.video.id == id, case .success(let v) = r else { return }
            self.segments = v as? [[String: Any]] ?? []
            self.segBar.segments = self.segments.filter { ($0["action"] as? String) != "full" }
            self.renderInfo()
        }
    }

    private func loadVotes() {
        guard Library.shared.ryd else { return }
        let id = video.id
        Core.shared.call("votes", ["id": id]) { [weak self] r in
            guard let self = self, self.video.id == id, case .success(let v) = r else { return }
            self.votes = v as? [String: Any]
            self.renderInfo()
        }
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        if !isMinimized && !isFull { loadVisibleRelatedThumbs() }
        guard s === scroll else { return }
        if s.contentOffset.y + s.bounds.height > s.contentSize.height - 800 { comments.loadMore() }
    }

    func scrollViewDidEndDecelerating(_ s: UIScrollView) {
        if !isMinimized && !isFull { loadVisibleRelatedThumbs() }
    }

    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate && !isMinimized && !isFull { loadVisibleRelatedThumbs() }
    }

    private func loadVisibleRelatedThumbs() {
        let rows: [(RelatedRow, UIScrollView)] =
            queueStack.arrangedSubviews.compactMap { $0 as? RelatedRow }.map { ($0, twoColumns ? sideScroll : scroll) }
            + relatedStack.arrangedSubviews.compactMap { $0 as? RelatedRow }.map { ($0, twoColumns ? sideScroll : scroll) }
        for (row, container) in rows {
            guard container.bounds.height > 0, row.bounds.height > 0 else { continue }
            let visible = container.bounds.insetBy(dx: 0, dy: -450)
            let rect = row.convert(row.bounds, to: container)
            if rect.intersects(visible) {
                row.loadThumbIfNeeded()
            }
        }
    }

    // MARK: Hiển thị

    private func renderInfo() {
        titleLabel.text = video.title.isEmpty ? "Đang tải…" : video.title
        var parts: [String] = []
        // trang xem: số lượt xem đầy đủ như YouTube ("11.263 lượt xem")
        if let n = video.views, !video.live {
            var m = Fmt.full(n) + " lượt xem"
            if let d = video.date { m += " · " + Fmt.ago(d) } else if let t = video.dateText, !t.isEmpty { m += " · " + t }
            parts.append(m)
        } else if !video.meta.isEmpty { parts.append(video.meta) }
        if let v = votes, let likes = (v["likes"] as? NSNumber)?.doubleValue, let dis = (v["dislikes"] as? NSNumber)?.doubleValue {
            parts.append("\(Fmt.count(likes)) thích · \(Fmt.count(dis)) không thích")
        } else if let likes = (details["likes"] as? NSNumber)?.doubleValue, likes > 0 {
            parts.append("\(Fmt.count(likes)) lượt thích")
        }
        if let full = segments.first(where: { ($0["action"] as? String) == "full" }) {
            parts.append("Toàn bộ video: \(full["name"] as? String ?? "")")
        }
        metaLabel.text = parts.joined(separator: " · ")
        var ch = video.channel ?? ""
        if let s = (details["subscribers"] as? NSNumber)?.doubleValue { ch += "\n" + Fmt.subscribers(s) }
        channelButton.setTitle(ch, for: .normal)
        avatarView.setRemote(Core.shared.imageURL(video.avatar), maxPixel: 96)
        let desc = (details["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let descText = desc.isEmpty ? "Không có mô tả." : desc
        if renderedDesc != descText {
            renderedDesc = descText
            descView.attributedText = linkify(descText, font: UIFont.systemFont(ofSize: 14),
                                              color: Theme.text, link: Theme.accent)
        }
        descBox.isHidden = details.isEmpty

        renderQueue()
        renderRelated()
        view.setNeedsLayout()
    }

    private func renderQueue() {
        let sig = "\(queueIndex):\(loop):" + queue.dropFirst(queueIndex + 1).prefix(10).map { $0.id }.joined(separator: ",")
        guard sig != renderedQueueSig else { return }
        renderedQueueSig = sig
        queueStack.arrangedSubviews.forEach {
            ($0 as? RelatedRow)?.cancelThumb()
            $0.removeFromSuperview()
        }
        if queue.count > 1 {
            queueTitle.text = "Hàng chờ · \(queueIndex + 1)/\(queue.count)" + (loop ? " · Đang lặp" : "")
            for (i, v) in queue.enumerated().dropFirst(queueIndex + 1).prefix(10) {
                let row = RelatedRow(video: v)
                row.tag = i
                row.addTarget(self, action: #selector(openQueued(_:)), for: .touchUpInside)
                queueStack.addArrangedSubview(row)
            }
        }
        queueTitle.isHidden = queue.count <= 1
        queueStack.isHidden = queue.count <= 1
    }

    private func renderRelated() {
        let ids = related.prefix(30).map { $0.id }
        guard ids != renderedRelatedIds else { return }
        renderedRelatedIds = ids
        relatedStack.arrangedSubviews.forEach {
            ($0 as? RelatedRow)?.cancelThumb()
            $0.removeFromSuperview()
        }
        for v in related.prefix(30) {
            let row = RelatedRow(video: v)
            row.addTarget(self, action: #selector(openRelated(_:)), for: .touchUpInside)
            relatedStack.addArrangedSubview(row)
        }
        relatedTitle.isHidden = related.isEmpty
    }

    private func updateButtons() {
        let subbed = Library.shared.isSubscribed(video.channelId)
        subButton.setTitle(subbed ? "Đã theo dõi" : "Theo dõi", for: .normal)
        subButton.backgroundColor = subbed ? Theme.card : Theme.accent
        subButton.setTitleColor(subbed ? Theme.text : .white, for: .normal)
        subButton.isHidden = (video.channelId ?? "").count != 24
        likeButton.isHidden = !Account.shared.signedIn
        dislikeButton.isHidden = !Account.shared.signedIn
        chatButton.setImage(Icons.liveChat(), for: .normal)
        chatButton.setTitle("Trò chuyện", for: .normal)
        chatButton.isHidden = !video.live
        let dl = Downloads.shared
        let savedOffline = dl.entry(video.id) != nil
        downloadButton.setImage(savedOffline ? Icons.check() : Icons.download(), for: .normal)
        downloadButton.setTitle(savedOffline ? "Đã tải" : dl.isActive(video.id) ? "Đang tải…" : "Tải xuống", for: .normal)
        downloadButton.isHidden = video.live
        likeButton.setImage(Icons.thumbUp(filled: liked), for: .normal)
        likeButton.setTitle(liked ? "Đã thích" : "Thích", for: .normal)
        likeButton.tintColor = liked ? UIColor(hex: 0x3ea6ff) : Theme.text
        likeButton.setTitleColor(liked ? UIColor(hex: 0x3ea6ff) : Theme.text, for: .normal)
        dislikeButton.setImage(Icons.thumbDown(filled: disliked), for: .normal)
        dislikeButton.setTitle("Không thích", for: .normal)
        dislikeButton.tintColor = disliked ? UIColor(hex: 0x3ea6ff) : Theme.text
        dislikeButton.setTitleColor(disliked ? UIColor(hex: 0x3ea6ff) : Theme.text, for: .normal)
        let savedLater = Library.shared.isLater(video.id)
        laterButton.setImage(Icons.bookmark(filled: savedLater), for: .normal)
        laterButton.setTitle(savedLater ? "Đã lưu" : "Lưu", for: .normal)
        qualityButton.setImage(Icons.sliders(), for: .normal)
        qualityButton.setTitle("\(quality)p", for: .normal)
        qualityButton.isHidden = audioOnly
        speedButton.setImage(Icons.speed(), for: .normal)
        speedButton.setTitle("\(String(format: "%g", speed))x", for: .normal)
        audioButton.setImage(Icons.headphones(), for: .normal)
        audioButton.setTitle(audioOnly ? "Đang chỉ nghe" : "Chỉ nghe", for: .normal)
        audioButton.tintColor = audioOnly ? UIColor(hex: 0x3ea6ff) : Theme.text
        audioButton.setTitleColor(audioOnly ? UIColor(hex: 0x3ea6ff) : Theme.text, for: .normal)
        chaptersButton.setImage(Icons.chapters(), for: .normal)
        chaptersButton.setTitle(chapters.isEmpty ? "Bản chép lời" : "Phân cảnh (\(chapters.count))", for: .normal)
        chaptersButton.isHidden = false
        let n = (details["commentCount"] as? NSNumber)?.doubleValue
        commentsButton.setTitle("Bình luận" + (n.map { " (\(Fmt.count($0)))" } ?? ""), for: .normal)
        commentsButton.isHidden = true // bình luận đã hiện sẵn trong trang
        poster.isHidden = !audioOnly
        playerView.channel = video.channel
        let nextV = queueIndex + 1 < queue.count ? queue[queueIndex + 1] : related.first
        playerView.setActions(liked: liked ? 1 : (disliked ? -1 : 0), saved: Library.shared.isLater(video.id),
                              nextThumbURL: nextV.flatMap { Core.shared.thumbURL($0.id) })
    }

    @objc private func toggleDesc() {
        descExpanded.toggle()
        descView.textContainer.maximumNumberOfLines = descExpanded ? 0 : 4
        descView.invalidateIntrinsicContentSize()
        descView.setNeedsLayout()
        view.setNeedsLayout()
    }

    func textView(_ textView: UITextView, shouldInteractWith url: URL, in range: NSRange, interaction: UITextItemInteraction) -> Bool {
        if url.scheme == "tube-seek", let t = Double(url.host ?? "") {
            seek(to: t)
            return false
        }
        if let id = youtubeID(from: url.absoluteString) {
            switchTo(Video(id: id, title: ""))
            return false
        }
        return true
    }

    // MARK: Thao tác

    @objc private func openChannel() {
        guard let id = video.channelId, !id.isEmpty else { return }
        RootController.shared?.minimizeAndPush(ChannelController(id: id, name: video.channel))
    }

    @objc private func toggleSub() {
        guard let id = video.channelId else { return }
        Library.shared.toggleSub(Channel(id: id, name: video.channel ?? "Kênh", avatar: video.avatar))
        updateButtons()
    }

    @objc private func download() {
        if Downloads.shared.entry(video.id) != nil {
            let a = UIAlertController(title: "Đã tải video này", message: "Video phát từ bản trên máy, không cần mạng.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Xoá bản đã tải", style: .destructive) { [weak self] _ in
                guard let self = self else { return }
                Downloads.shared.delete(self.video.id)
            })
            a.addAction(UIAlertAction(title: "Đóng", style: .cancel))
            present(a, animated: true)
            return
        }
        Downloads.shared.ask(video, from: self, source: downloadButton)
    }

    @objc private func downloadsChanged() { updateButtons() }

    @objc private func openChat() {
        let n = DarkNav(rootViewController: LiveChatController(id: video.id))
        n.modalPresentationStyle = .formSheet
        present(n, animated: true)
    }

    /// Thích / bỏ thích trên tài khoản YouTube (cần đăng nhập).
    @objc private func toggleDislike() {
        guard Account.shared.signedIn else { toast(self, "Đăng nhập để dùng nút không thích"); return }
        let kind = disliked ? "removelike" : "dislike"
        disliked.toggle()
        if disliked { liked = false }
        updateButtons()
        Core.shared.call("like", ["id": video.id, "kind": kind]) { [weak self] r in
            guard let self = self else { return }
            if case .failure(let e) = r {
                self.disliked.toggle()
                self.updateButtons()
                toast(self, "Không thực hiện được: \(e.message)")
            }
        }
    }

    private func shareVideo(from v: UIView) {
        let url = URL(string: "https://youtu.be/\(video.id)")!
        let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        s.popoverPresentationController?.sourceView = v
        s.popoverPresentationController?.sourceRect = v.bounds
        present(s, animated: true, completion: nil)
    }

    /// Nút bình luận ở chế độ toàn màn hình: thoát toàn màn hình rồi cuộn tới bình luận.
    private func showCommentsFromFull() {
        if isFull { toggleFull() }
        view.layoutIfNeeded()
        let y = min(max(0, comments.frame.minY - 8), max(0, scroll.contentSize.height - scroll.bounds.height))
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    /// "Video khác" ở chế độ toàn màn hình: dải thẻ ngang có ảnh bìa.
    private func otherVideos() {
        let list = (queueIndex + 1 < queue.count ? Array(queue[(queueIndex + 1)...]) : []) + related
        guard !list.isEmpty else { return }
        playerView.showOtherVideos(list) { [weak self] v in
            self?.switchTo(v)
        }
    }

    @objc private func toggleLike() {
        guard Account.shared.signedIn else { toast(self, "Đăng nhập để thích video"); return }
        let kind = liked ? "removelike" : "like"
        liked.toggle()
        if liked { disliked = false }
        updateButtons()
        Core.shared.call("like", ["id": video.id, "kind": kind]) { [weak self] r in
            guard let self = self else { return }
            if case .failure(let e) = r {
                self.liked.toggle()
                self.updateButtons()
                toast(self, "Không thích được: \(e.message)")
            }
        }
    }

    @objc private func toggleLater() {
        if Account.shared.signedIn {
            let src: UIView = isFull ? playerView : laterButton
            PlaylistPicker.show(for: video, from: self, source: src)
            return
        }
        Library.shared.toggleLater(video)
        updateButtons()
    }

    /// Như YouTube: bấm video đề xuất thì đổi hẳn sang video đó ngay trong trang này.
    @objc private func openRelated(_ row: RelatedRow) {
        switchTo(row.video)
    }

    private func switchTo(_ v: Video) {
        player.pause()
        loader.cancel()
        load(v, start: nil)
    }

    @objc private func openQueued(_ row: RelatedRow) {
        queueIndex = row.tag
        load(queue[queueIndex], start: nil)
    }

    @objc private func openComments() {
        guard let top = details["topComments"] as? Int else { return }
        let c = CommentsController(top: top, latest: details["latestComments"] as? Int)
        c.onSeek = { [weak self] t in
            self?.seek(to: t)
            RootController.shared?.expand(animated: true)
        }
        RootController.shared?.minimizeAndPush(c)
    }

    @objc private func showChapters() {
        openContentsPanel(preferTranscript: chapters.isEmpty)
    }

    private func openContentsPanel(preferTranscript: Bool = false) {
        let cur = player.currentTime().seconds
        contentsPanel.configure(videoId: video.id, chapters: chapters, currentTime: cur.isFinite ? cur : lastPos, preferTranscript: preferTranscript)
        contentsPanel.isHidden = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    private func hideContentsPanel() {
        contentsPanel.isHidden = true
    }

    @objc private func moreMenu(_ sender: Any) {
        let a = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        a.addAction(UIAlertAction(title: loop ? "Tắt lặp lại" : "Lặp lại video", style: .default) { [weak self] _ in
            self?.loop.toggle()
            self?.renderInfo()
        })
        a.addAction(UIAlertAction(title: audioOnly ? "Xem cả hình" : "Chỉ nghe tiếng", style: .default) { [weak self] _ in
            self?.toggleAudio()
        })
        a.addAction(UIAlertAction(title: "Chia sẻ link (tại thời điểm này)", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let t = Int(self.player.currentTime().seconds.isFinite ? self.player.currentTime().seconds : 0)
            guard let url = URL(string: "https://youtu.be/\(self.video.id)" + (t > 5 ? "?t=\(t)" : "")) else { return }
            let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let b = sender as? UIBarButtonItem {
                s.popoverPresentationController?.barButtonItem = b
            } else if let v = sender as? UIView {
                s.popoverPresentationController?.sourceView = v
                s.popoverPresentationController?.sourceRect = v.bounds
            }
            self.present(s, animated: true, completion: nil)
        })
        a.addAction(UIAlertAction(title: "Bản chép lời (.txt / .srt)", style: .default) { [weak self] _ in
            guard let self = self else { return }
            RootController.shared?.minimizeAndPush(TranscriptController(id: self.video.id, title: self.video.title))
        })
        if video.live {
            a.addAction(UIAlertAction(title: "Trò chuyện trực tiếp", style: .default) { [weak self] _ in self?.openChat() })
        }
        if let cid = video.channelId, !cid.isEmpty {
            a.addAction(UIAlertAction(title: "Chặn kênh \(video.channel ?? "")", style: .destructive) { [weak self] _ in
                guard let self = self else { return }
                Library.shared.block(Channel(id: cid, name: self.video.channel ?? "Kênh", avatar: self.video.avatar))
                toast(self, "Đã chặn kênh. Video của kênh sẽ không hiện trong danh sách nữa.")
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        if let b = sender as? UIBarButtonItem {
            a.popoverPresentationController?.barButtonItem = b
        } else if let v = sender as? UIView {
            a.popoverPresentationController?.sourceView = v
            a.popoverPresentationController?.sourceRect = v.bounds
        }
        present(a, animated: true, completion: nil)
    }

    @objc private func toggleAudio() {
        audioOnly.toggle()
        let t = player.currentTime().seconds
        if t.isFinite && t > 1 { resumeAt = t }
        updateButtons()
        startPlayback()
    }

    private func seek(to t: Double, scrollTop: Bool = true) {
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600))
        if player.rate == 0 { player.playImmediately(atRate: speed) }
        _ = scrollTop // video cố định ở trên: không cần cuộn về đầu
        segBar.position = t
        playerView.update(time: t, duration: segBar.duration)
        if isMinimized { updateMiniBar() }
        updateNowPlaying()
    }

    // MARK: Trình phát riêng

    private func togglePlay() {
        if player.rate > 0 {
            player.pause()
            playerView.showControls(autoHide: false)
        } else if player.currentItem != nil {
            player.playImmediately(atRate: speed)
            playerView.showControls()
        } else {
            startPlayback()
        }
        playerView.update(time: player.currentTime().seconds, duration: segBar.duration)
    }

    private func playNext() {
        if queueIndex + 1 < queue.count {
            queueIndex += 1
            switchTo(queue[queueIndex])
        } else if let r = related.first(where: { Library.shared.position(of: $0.id) == nil }) ?? related.first {
            switchTo(r)
        }
    }

    private func playPrev() {
        if queueIndex > 0 && player.currentTime().seconds < 5 {
            queueIndex -= 1
            switchTo(queue[queueIndex])
        } else {
            seek(to: 0, scrollTop: false)
        }
    }

    private func toggleFull() {
        isFull.toggle()
        playerView.isFullscreen = isFull
        playerView.hideOtherVideos()
        UIApplication.shared.isStatusBarHidden = isFull
        if !isFull { segBar.alpha = 1 }
        UIView.animate(withDuration: 0.25) {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
    }

    @objc private func minimizeTap() { RootController.shared?.minimize() }
    @objc private func expandTap() { RootController.shared?.expand() }
    @objc private func miniPlayTap() {
        togglePlay()
        if isMinimized { showMiniControls(autoHide: player.rate > 0) }
    }
    @objc private func miniNextTap() {
        playNext()
        if isMinimized { showMiniControls(autoHide: true) }
    }
    @objc private func miniCloseTap() { RootController.shared?.closeWatch() }
    @objc private func miniVideoTap() {
        if miniControlsShown {
            hideMiniControls()
        } else {
            showMiniControls(autoHide: player.rate > 0)
        }
    }

    private func showMiniControls(autoHide: Bool) {
        miniHideTimer?.invalidate()
        miniHideTimer = nil
        if !miniControlsShown {
            miniControlsShown = true
            UIView.animate(withDuration: 0.2) { self.miniControls.alpha = 1 }
        } else {
            miniControls.alpha = 1
        }
        if autoHide && player.rate > 0 {
            miniHideTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
                guard let self = self, self.isMinimized, self.player.rate > 0 else { return }
                self.hideMiniControls()
            }
        }
    }

    private func hideMiniControls() {
        miniHideTimer?.invalidate()
        miniHideTimer = nil
        guard miniControlsShown else { return }
        miniControlsShown = false
        UIView.animate(withDuration: 0.25) { self.miniControls.alpha = 0 }
    }

    private func togglePiP() {
        guard let pip = pip else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        RootController.shared?.expand(animated: true)
        completionHandler(true)
    }

    private func setHoldSpeed(_ on: Bool) {
        if on {
            guard holdSavedSpeed == nil else { return }
            holdSavedSpeed = speed
            speed = 2.0
            if player.rate > 0 { player.rate = 2.0 }
        } else if let saved = holdSavedSpeed {
            holdSavedSpeed = nil
            speed = saved
            if player.rate > 0 { player.rate = saved }
        }
    }

    private func updateMiniBar() {
        miniTitle.text = video.title.isEmpty ? "Đang tải…" : video.title
        let ch = video.channel ?? ""
        if queue.count > 1 {
            miniChannel.text = ch.isEmpty ? "Hàng chờ \(queueIndex + 1)/\(queue.count)" : "\(ch) · \(queueIndex + 1)/\(queue.count)"
        } else {
            miniChannel.text = ch
        }
        let playing = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        miniPlay.setImage(playing ? Icons.pause() : Icons.play(), for: .normal)
        miniNext.isHidden = !(queueIndex + 1 < queue.count || !related.isEmpty)
        miniTime.text = video.live
            ? "TRỰC TIẾP"
            : (segBar.duration > 0 ? "\(Fmt.duration(segBar.position)) / \(Fmt.duration(segBar.duration))" : Fmt.duration(segBar.position))
        let frac = segBar.duration > 0 ? CGFloat(max(0, min(1, segBar.position / segBar.duration))) : 0
        let w = miniVideoCover.bounds.width
        miniProgress.frame = CGRect(x: 0, y: max(0, miniVideoCover.bounds.height - 2.5), width: w * frac, height: 2.5)
    }

    private func setupNowPlaying() {
        let np = NowPlaying.shared
        np.onPlay = { [weak self] in
            guard let self = self else { return }
            if self.player.currentItem != nil { self.player.playImmediately(atRate: self.speed) }
        }
        np.onPause = { [weak self] in self?.player.pause() }
        np.onToggle = { [weak self] in self?.togglePlay() }
        np.onNext = { [weak self] in self?.playNext() }
        np.onPrev = { [weak self] in self?.playPrev() }
        np.onSeek = { [weak self] t in self?.seek(to: t, scrollTop: false) }
        np.onSkip = { [weak self] dt in
            guard let self = self else { return }
            let cur = self.player.currentTime().seconds
            let base = cur.isFinite ? cur : 0
            let dur = self.segBar.duration
            var target = max(0, base + dt)
            if dur > 0 { target = min(target, dur - 0.5) }
            self.seek(to: target, scrollTop: false)
        }
    }

    private func updateNowPlaying(force: Bool = false) {
        let t = player.currentTime().seconds
        let elapsed = t.isFinite ? t : lastPos
        let hasNext = queueIndex + 1 < queue.count || !related.isEmpty
        let hasPrev = queueIndex > 0
        NowPlaying.shared.update(video: video, elapsed: elapsed, duration: segBar.duration,
                                 rate: Double(player.rate), hasNext: hasNext, hasPrev: hasPrev, force: force)
    }

    @objc private func keyboardChanged(_ n: Notification) {
        guard let endFrame = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let local = view.convert(endFrame, from: nil)
        let overlap = n.name == UIResponder.keyboardWillHideNotification ? 0 : max(0, view.bounds.maxY - local.minY)
        keyboardHeight = overlap
        let dur = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        UIView.animate(withDuration: dur) {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
    }

    private func postComment(text: String, done: @escaping (String?) -> Void) {
        guard Account.shared.signedIn else {
            toast(self, "Đăng nhập để bình luận")
            done(nil)
            return
        }
        let id = video.id
        Core.shared.call("comment_post", ["id": id, "text": text]) { [weak self] r in
            guard let self = self, self.video.id == id else { done(nil); return }
            switch r {
            case .success(let val):
                let cid = (val as? [String: Any])?["id"] as? String ?? ""
                toast(self, "Đã gửi bình luận")
                done(cid)
            case .failure(let e):
                toast(self, "Không gửi được: \(e.message)")
                done(nil)
            }
        }
    }

    private func postReply(parentId: String, text: String, done: @escaping (Bool) -> Void) {
        guard Account.shared.signedIn else {
            toast(self, "Đăng nhập để trả lời bình luận")
            done(false)
            return
        }
        let vid = video.id
        Core.shared.call("comment_reply", ["videoId": vid, "commentId": parentId, "text": text]) { [weak self] r in
            guard let self = self, self.video.id == vid else { done(false); return }
            switch r {
            case .success:
                toast(self, "Đã gửi trả lời")
                done(true)
            case .failure(let e):
                toast(self, "Không trả lời được: \(e.message)")
                done(false)
            }
        }
    }

    private func performCommentAction(parentId: String, commentId: String, kind: String, done: @escaping (Bool) -> Void) {
        let vid = video.id
        Core.shared.call("comment_action", ["videoId": vid, "parentId": parentId, "commentId": commentId, "kind": kind]) { [weak self] r in
            guard let self = self, self.video.id == vid else { done(false); return }
            switch r {
            case .success:
                done(true)
            case .failure(let e):
                toast(self, "Không thực hiện được: \(e.message)")
                done(false)
            }
        }
    }

    private func qualityItems() -> [DarkSheetItem] {
        let list = qualities.isEmpty ? [360, 480, 720, 1080] : qualities.filter { $0 <= 1080 }
        return list.reversed().map { q in
            DarkSheetItem(title: "\(q)p" + (q == 720 ? " (Mượt nhất cho iPad Air 1)" : ""), selected: q == quality) { [weak self] in
                guard let self = self else { return }
                self.quality = q
                Library.shared.quality = q
                let t = self.player.currentTime().seconds
                if t.isFinite && t > 1 { self.resumeAt = t }
                self.updateButtons()
                self.startPlayback()
            }
        }
    }

    private func speedItems() -> [DarkSheetItem] {
        return ([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3] as [Float]).map { s in
            DarkSheetItem(title: s == 1 ? "Chuẩn (1x)" : String(format: "%gx", s), selected: abs(s - speed) < 0.01) { [weak self] in
                self?.setSpeed(s, remember: true)
            }
        }
    }

    private func playerSettings(from v: UIView) {
        let sheet = DarkSheetController(items: [])
        var items: [DarkSheetItem] = []
        if !audioOnly {
            items.append(DarkSheetItem(icon: Icons.sliders(), title: "Chất lượng", detail: "\(quality)p",
                                       hasDisclosure: true, dismissOnSelect: false) { [weak self, weak sheet] in
                guard let self = self, let sheet = sheet else { return }
                sheet.push(title: "Chất lượng", items: self.qualityItems())
            })
        }
        items.append(DarkSheetItem(icon: Icons.speed(), title: "Tốc độ phát", detail: String(format: "%gx", speed),
                                   hasDisclosure: true, dismissOnSelect: false) { [weak self, weak sheet] in
            guard let self = self, let sheet = sheet else { return }
            sheet.push(title: "Tốc độ phát", items: self.speedItems())
        })
        if playerView.hasSubtitles {
            items.append(DarkSheetItem(icon: Icons.cc(), title: "Phụ đề", detail: playerView.currentSubtitleName,
                                       hasDisclosure: true, dismissOnSelect: false) { [weak self, weak sheet] in
                guard let self = self, let sheet = sheet else { return }
                sheet.push(title: "Phụ đề", items: self.playerView.subtitleSheetItems {})
            })
        }
        if playerView.hasMultipleAudioTracks {
            items.append(DarkSheetItem(icon: Icons.audioTrack(), title: "Bản âm thanh", detail: playerView.currentAudioName,
                                       hasDisclosure: true, dismissOnSelect: false) { [weak self, weak sheet] in
                guard let self = self, let sheet = sheet else { return }
                sheet.push(title: "Bản âm thanh", items: self.playerView.audioSheetItems {})
            })
        }
        items.append(DarkSheetItem(icon: Icons.lock(), title: "Khoá màn hình") { [weak self] in
            self?.playerView.isLocked = true
        })
        items.append(DarkSheetItem(icon: Icons.headphones(), title: audioOnly ? "Xem cả hình" : "Chỉ nghe tiếng",
                                   detail: audioOnly ? "Đang bật" : nil) { [weak self] in
            self?.toggleAudio()
        })
        items.append(DarkSheetItem(icon: Icons.repeatIcon(), title: "Lặp lại video",
                                   detail: loop ? "Đang bật" : "Tắt") { [weak self] in
            self?.loop.toggle()
            self?.renderInfo()
        })
        items.append(DarkSheetItem(icon: Icons.chapters(), title: chapters.isEmpty ? "Bản chép lời" : "Trong video này",
                                   detail: chapters.isEmpty ? nil : "\(chapters.count) mục",
                                   hasDisclosure: true) { [weak self] in
            self?.openContentsPanel(preferTranscript: self?.chapters.isEmpty ?? true)
        })
        sheet.setItems(items)
        present(sheet, animated: true)
    }

    // MARK: Phát

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let cur = v, cur !== view {
            if cur is UIControl { return false }
            v = cur.superview
        }
        return true
    }

    private func setOverlay(_ text: String?, busy: Bool = true, retry: Bool = false) {
        overlay.isHidden = isMinimized || (text == nil)
        // lúc chỉ đang tải: vẫn bấm được thanh tua, nút dừng của trình phát
        overlay.isUserInteractionEnabled = retry
        overlayLabel.text = text
        if busy { overlaySpinner.startAnimating() } else { overlaySpinner.stopAnimating() }
        retryButton.isHidden = !retry
        view.setNeedsLayout()
    }

    @objc private func retry() { startPlayback() }

    private func startPlayback() {
        claimPlayback()
        // Đã tải về máy: phát bản offline (không cần mạng)
        if let e = Downloads.shared.entry(video.id),
           let item = Downloads.shared.playerItem(e, audioOnly: audioOnly || e.videoFile == nil) {
            loader.loadLocal(id: video.id, quality: quality, audio: audioOnly, item: item)
            return
        }
        loader.load(id: video.id, quality: quality, audio: audioOnly)
    }

    private func gotPlayInfo(_ d: [String: Any]) {
        qualities = (d["qualities"] as? [NSNumber] ?? []).map { $0.intValue }
        if let dur = (d["duration"] as? NSNumber)?.doubleValue, dur > 0 {
            if video.duration == nil { video.duration = dur }
            segBar.duration = dur
        }
        updateButtons()
    }

    private func ready() {
        Core.shared.log("sẵn sàng (\(loader.currentKind)), tua tới \(Int(resumeAt))s")
        if resumeAt > 3 {
            player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
            resumeAt = 0
        }
        player.playImmediately(atRate: speed)
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { segBar.duration = d }
        updateButtons()
        playerView.hasPrev = queueIndex > 0
        playerView.hasNext = queueIndex + 1 < queue.count || !related.isEmpty
        playerView.showControls()
        updateMiniBar()
        updateNowPlaying(force: true)
        if Account.shared.signedIn, !Library.shared.pauseHistory, reportedId != video.id {
            reportedId = video.id
            let t = player.currentTime().seconds
            Core.shared.call("watch_start", ["id": video.id, "pos": t.isFinite ? t : 0, "len": segBar.duration]) { r in
                if case .failure(let e) = r { Core.shared.log("[lịch sử] không báo được: \(e.message)") }
            }
        }
    }

    /// Báo tiến độ xem cho YouTube (lõi tự giãn nhịp: 10, 20, 30 giây rồi 40 giây một lần).
    private func reportProgress(stop: Bool) {
        guard let id = reportedId else { return }
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        Core.shared.call("watch_progress", ["id": id, "pos": t, "playing": player.rate > 0, "stop": stop]) { _ in }
        if stop { reportedId = nil }
    }

    /// Chạy mỗi 0,4 giây: SponsorBlock và thanh vị trí.
    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        if abs(t - lastTick) > 3 { Core.shared.log("vị trí nhảy \(Int(lastTick))s → \(Int(t))s (\(player.timeControlStatus.rawValue))") }
        lastTick = t
        // tua lại / bấm phát khi đang đếm ngược: thôi chuyển video
        if playerView.upNext.isCounting, player.rate > 0 {
            playerView.upNext.stop()
            upNextVideo = nil
            playerView.endScreen.suppressed = false
        }
        if t > 1, player.currentItem?.status == .readyToPlay { lastPos = t }
        segBar.position = t
        playerView.update(time: t, duration: segBar.duration)
        if isMinimized { updateMiniBar() }
        updateNowPlaying()
        if let r = player.currentItem?.loadedTimeRanges.last?.timeRangeValue {
            segBar.buffered = (r.start + r.duration).seconds
        }
        if !chapterLine.isHidden, let title = segBar.chapterTitle(at: t) {
            let text = "•  \(title)  ›"
            if chapterLine.title(for: .normal) != text { chapterLine.setTitle(text, for: .normal) }
        }
        if !contentsPanel.isHidden { contentsPanel.updateTime(t) }
        var mute = false
        var ask: [String: Any]?
        for s in segments {
            guard let a = (s["start"] as? NSNumber)?.doubleValue, let b = (s["end"] as? NSNumber)?.doubleValue,
                  let cat = s["category"] as? String else { continue }
            let action = s["action"] as? String ?? "skip"
            let mode = Library.shared.sbMode(cat)
            let uuid = s["uuid"] as? String ?? "\(cat)\(a)"
            if action == "poi" {
                // Nút "Tới đoạn nổi bật" hiện trong 15 giây đầu
                if mode != "off" && mode != "mark" && t < min(15, a) { ask = s }
                continue
            }
            guard t >= a && t < b - 0.3 else { continue }
            if action == "mute" {
                if mode != "off" && mode != "mark" { mute = true }
                continue
            }
            if action != "skip" { continue }
            if mode == "skip" && !handledSegments.contains(uuid) {
                handledSegments.insert(uuid)
                player.seek(to: CMTime(seconds: b, preferredTimescale: 600))
                toast(self, "Đã bỏ qua: \(s["name"] as? String ?? "")")
                Core.shared.call("sponsor_viewed", ["uuid": uuid]) { _ in }
                return
            } else if mode == "ask" {
                ask = s
            }
        }
        if player.isMuted != mute { player.isMuted = mute }
        if let s = ask {
            let poi = (s["action"] as? String) == "poi"
            let title = poi ? "Tới đoạn nổi bật ›" : "Bỏ qua: \(s["name"] as? String ?? "") ›"
            if askSegment?["uuid"] as? String != s["uuid"] as? String || skipButton.isHidden {
                askSegment = s
                skipButton.setTitle(title, for: .normal)
                skipButton.isHidden = false
                view.setNeedsLayout()
            }
        } else if !skipButton.isHidden {
            skipButton.isHidden = true
            askSegment = nil
        }
        if !video.live && player.rate > 0 && segBar.duration > 30 {
            let rem = segBar.duration - t
            if rem > 8 && rem < 25 {
                let nextV: Video? = (queueIndex + 1 < queue.count)
                    ? queue[queueIndex + 1]
                    : (Library.shared.autoplay ? (related.first(where: { Library.shared.position(of: $0.id) == nil }) ?? related.first) : nil)
                if let nv = nextV, nv.isVideo, prefetchedNextId != nv.id, Downloads.shared.entry(nv.id) == nil {
                    prefetchedNextId = nv.id
                    Core.shared.call("play", ["id": nv.id, "q": quality, "mode": Library.shared.mode, "audio": audioOnly, "incognito": Account.shared.incognito]) { _ in }
                }
            }
        }
    }

    @objc private func skipTapped() {
        guard let s = askSegment else { return }
        let poi = (s["action"] as? String) == "poi"
        let target = poi ? (s["start"] as? NSNumber)?.doubleValue : (s["end"] as? NSNumber)?.doubleValue
        if let t = target { player.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
        if let u = s["uuid"] as? String {
            handledSegments.insert(u)
            if !poi { Core.shared.call("sponsor_viewed", ["uuid": u]) { _ in } }
        }
        skipButton.isHidden = true
        askSegment = nil
    }

    @objc private func failedMidway(_ n: Notification) {
        guard let item = n.object as? AVPlayerItem, item === player.currentItem else { return }
        Core.shared.log("lỗi giữa chừng tại \(Int(player.currentTime().seconds))s: \((n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error).map { "\($0)" } ?? "")")
        // Trình nạp tự xử lý khi mục phát chuyển sang "failed"; ở đây chỉ lo trường hợp còn lại.
        if item.status != .failed { recoverHere("Đang nối lại…") }
    }

    /// Vị trí để phát tiếp sau khi nạp lại: chỗ đang xem gần nhất (kể cả chỗ vừa tua tới).
    private func rememberPosition() {
        let t = player.currentTime().seconds
        let pos = lastPos > 1 ? lastPos : (t.isFinite ? t : 0)
        if pos > 1 { resumeAt = pos }
    }

    private func recoverHere(_ text: String, fresh: Bool = false) {
        rememberPosition()
        Core.shared.log("nạp lại: \(text) — sẽ phát tiếp tại \(Int(resumeAt))s")
        stallSeconds = 0
        setOverlay(text)
        loader.recover(fresh: fresh)
    }

    /// Cuối phần đã tải của đoạn đang phát (giây).
    private func bufferedEnd(_ item: AVPlayerItem) -> Double {
        let t = player.currentTime().seconds
        var end = 0.0
        for v in item.loadedTimeRanges {
            let r = v.timeRangeValue
            let a = r.start.seconds, b = (r.start + r.duration).seconds
            if t >= a - 1 && t <= b + 1 { end = max(end, b) }
        }
        return end
    }

    private var isAfterLongPause: Bool {
        return resumedAfterLongPause.map { Date().timeIntervalSince($0) < 90 } ?? false
    }

    /// Mỗi giây. Khi video chờ tải: nếu dữ liệu vẫn về (phần đã tải dài thêm) thì cứ đợi,
    /// kể cả lúc vừa tua tới chỗ chưa tải. Chỉ khi 30 giây không nhận thêm gì mới nạp lại,
    /// và nạp lại đúng chỗ đang xem.
    private func watchdog() {
        guard let item = player.currentItem, item.status == .readyToPlay else { stallSeconds = 0; return }
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate && !item.isPlaybackLikelyToKeepUp {
            let end = bufferedEnd(item)
            if end > lastBuffered + 0.1 {
                stallSeconds = 0 // vẫn đang nhận dữ liệu
            } else {
                stallSeconds += 1
            }
            lastBuffered = end
            stalled += 1
            if stalled == 3 { setOverlay("Đang tải…") }
            let afterLongPause = isAfterLongPause
            if stallSeconds >= (afterLongPause ? 6 : 30) {
                resumedAfterLongPause = nil
                stalled = 0
                recoverHere(afterLongPause ? "Đang nối lại sau khi dừng lâu…" : "Mạng chậm, đang nối lại…", fresh: afterLongPause)
            }
        } else {
            if stalled >= 3 && overlayLabel.text == "Đang tải…" { setOverlay(nil) }
            stalled = 0
            stallSeconds = 0
            lastBuffered = 0
        }
    }

    @objc private func didEnd(_ n: Notification) {
        guard let item = n.object as? AVPlayerItem, item === player.currentItem else { return }
        let d = item.duration.seconds
        if d.isFinite { Library.shared.record(video, position: d, duration: d) }
        if loop {
            player.seek(to: .zero)
            player.playImmediately(atRate: speed)
            return
        }
        var next: Video?
        if queueIndex + 1 < queue.count {
            next = queue[queueIndex + 1]
        } else if Library.shared.autoplay, let r = related.first(where: { Library.shared.position(of: $0.id) == nil }) ?? related.first {
            next = r
        }
        guard let v = next, viewIfLoaded?.window != nil || UIApplication.shared.applicationState == .background else { return }
        // chạy nền hoặc đang thu nhỏ mini-player: phát luôn; đang mở: đếm ngược như YouTube để còn kịp huỷ
        if isMinimized || UIApplication.shared.applicationState == .background {
            upNextVideo = v
            playUpNext()
            return
        }
        upNextVideo = v
        playerView.endScreen.suppressed = true
        playerView.upNext.start(v)
    }

    private func saveProgress(force: Bool) {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let t = player.currentTime().seconds
        guard t.isFinite, t > 1 else { return }
        let now = Date().timeIntervalSince1970
        if !force && now - lastSave < 15 { return }
        lastSave = now
        var d = item.duration.seconds
        if !d.isFinite { d = video.duration ?? 0 }
        Library.shared.record(video, position: t, duration: d)
        if force { Library.shared.flush() }
    }

    @objc private func goBackground() {
        saveProgress(force: true)
        // Tách trình phát khỏi màn hình để iOS cho phát tiếp phần tiếng khi khoá máy (trừ khi đang PiP).
        if Library.shared.backgroundAudio && player.rate > 0 && pip?.isPictureInPictureActive != true {
            playerView.attached = false
        }
    }

    @objc private func goForeground() {
        if !playerView.attached { playerView.attached = true }
    }

    @objc private func chooseQuality() {
        present(DarkSheetController(title: "Chất lượng", items: qualityItems()), animated: true)
    }

    private func setSpeed(_ s: Float, remember: Bool) {
        speed = s
        if player.rate > 0 { player.rate = s }
        if remember { Library.shared.setSpeed(s, forChannel: video.channelId) }
        updateButtons()
    }

    @objc private func chooseSpeed() {
        present(DarkSheetController(title: "Tốc độ phát", items: speedItems()), animated: true)
    }

    private func present(sheet a: UIAlertController, from v: UIView) {
        let src = sheetAnchor ?? v
        sheetAnchor = nil
        a.popoverPresentationController?.sourceView = src
        a.popoverPresentationController?.sourceRect = src.bounds
        present(a, animated: true, completion: nil)
    }
}

/// Một dòng video: ảnh nhỏ + tiêu đề + kênh.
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

    func loadThumbIfNeeded() {
        if thumb.image != nil || thumb.isLoadingRemote { return }
        if let t = video.dearrowTime {
            thumb.setRemote(Core.shared.local("/dthumb/\(video.id)?t=\(t)"), fallback: Core.shared.thumbURL(video.id), maxPixel: 640)
        } else {
            thumb.setRemote(Core.shared.thumbURL(video.id), maxPixel: 640)
        }
    }

    func cancelThumb() {
        thumb.cancelRemote()
    }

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
