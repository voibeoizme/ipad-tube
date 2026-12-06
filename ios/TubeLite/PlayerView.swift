import UIKit
import AVFoundation
import AVKit

/// Trình phát riêng kiểu YouTube (thay cho bộ điều khiển mặc định của iOS):
/// chạm để hiện/ẩn nút, chạm hai lần bên trái/phải để tua 10 giây (chạm tiếp để cộng dồn),
/// nhấn giữ để tua nhanh 2x, vuốt lên/xuống để phóng to/thu nhỏ, PiP, AirPlay, phụ đề, cài đặt.
final class PlayerView: UIView, UIGestureRecognizerDelegate {
    let player: AVPlayer
    private let video = VideoLayerView()
    var playerLayer: AVPlayerLayer { return video.playerLayer }
    let poster = UIImageView()
    private let dim = UIView()
    let controls = UIView()
    let endScreen = EndScreenView()
    let upNext = UpNextView()
    private let otherTray = OtherVideosTray()
    private let playButton = UIButton(type: .custom)
    private let prevButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let fullButton = UIButton(type: .custom)
    private let pipButton = UIButton(type: .custom)
    private let airplay = AVRoutePickerView()
    private let ccButton = UIButton(type: .custom)
    private let gearButton = UIButton(type: .custom)
    private let timeLabel = PaddedLabel()
    private let chapterButton = UIButton(type: .custom)
    private let titleLabel = UILabel()
    // toàn màn hình (như YouTube): nút thu nhỏ ở góc trái, tên kênh, công tắc tự phát,
    // hàng nút thích / không thích / bình luận / lưu / chia sẻ / thêm, "Video khác"
    private let downButton = UIButton(type: .custom)
    private let channelLabel = UILabel()
    private let autoSwitch = UISwitch()
    private let actionRow = UIView()
    private let likeB = UIButton(type: .custom)
    private let dislikeB = UIButton(type: .custom)
    private let commentB = UIButton(type: .custom)
    private let saveB = UIButton(type: .custom)
    private let shareB = UIButton(type: .custom)
    private let moreB = UIButton(type: .custom)
    private let nextLabel = UILabel()
    private let nextThumb = UIImageView()
    private let nextB = UIButton(type: .custom)
    static let actionRowHeight: CGFloat = 56
    var onLike: (() -> Void)?
    var onDislike: (() -> Void)?
    var onComments: (() -> Void)?
    var onSave: (() -> Void)?
    var onShare: ((UIView) -> Void)?
    var onMore: ((UIView) -> Void)?
    var onOtherVideos: (() -> Void)?
    var channel: String? { didSet { channelLabel.text = channel.map { "@" + $0.replacingOccurrences(of: " ", with: "") } } }
    /// Trạng thái hàng nút: đã thích (1), không thích (-1), đã lưu.
    func setActions(liked: Int, saved: Bool, nextThumbURL: URL?) {
        likeB.setImage(liked == 1 ? Icons.thumbUp(filled: true) : Icons.thumbUp(filled: false), for: .normal)
        dislikeB.setImage(liked == -1 ? Icons.thumbDown(filled: true) : Icons.thumbDown(filled: false), for: .normal)
        saveB.setImage(Icons.bookmark(filled: saved), for: .normal)
        nextThumb.isHidden = nextThumbURL == nil
        nextLabel.isHidden = nextThumbURL == nil
        nextB.isHidden = nextThumbURL == nil
        if let u = nextThumbURL { nextThumb.setRemote(u) }
    }
    private let rippleLeft = PaddedLabel()
    private let rippleRight = PaddedLabel()
    private let zoomLabel = PaddedLabel()
    private let lockOverlay = UIView()
    private let unlockBtn = UIButton(type: .custom)
    private var lockHideTimer: Timer?
    private var hideTimer: Timer?
    private(set) var controlsShown = true
    var isLocked = false {
        didSet {
            lockHideTimer?.invalidate()
            controls.isHidden = isLocked
            lockOverlay.isHidden = !isLocked
            if isLocked {
                hideControls()
                showUnlockPrompt()
            } else {
                unlockBtn.alpha = 0
                showControls()
            }
        }
    }

    var onSeek: ((Double) -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?
    var onMinimize: (() -> Void)?
    var onFullscreen: (() -> Void)?
    var onChapters: (() -> Void)?
    var onPiP: (() -> Void)?
    var onHoldSpeed: ((Bool) -> Void)?
    var onSwipeUp: (() -> Void)?
    var onSwipeDown: (() -> Void)?
    var onSettings: ((UIView) -> Void)?
    var onControlsChanged: ((Bool) -> Void)?
    var hasNext = false { didSet { nextButton.isHidden = !hasNext } }
    var hasPrev = false { didSet { prevButton.isHidden = !hasPrev } }
    var isFullscreen = false {
        didSet {
            fullButton.setImage(isFullscreen ? Icons.exitFullscreen() : Icons.fullscreen(), for: .normal)
            titleLabel.isHidden = !isFullscreen
            for v in [channelLabel, actionRow] as [UIView] { v.isHidden = !isFullscreen }
            autoSwitch.isOn = Library.shared.autoplay
            setNeedsLayout()
        }
    }
    var title: String? { didSet { titleLabel.text = title } }
    var chapterTitle: String? {
        didSet {
            let s = chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            chapterButton.isHidden = s.isEmpty
            chapterButton.setTitle(s.isEmpty ? nil : "\(s)  ›", for: .normal)
            setNeedsLayout()
        }
    }
    /// Vùng dưới cùng dành cho thanh tua (toàn màn hình).
    var bottomInset: CGFloat = 0 { didSet { setNeedsLayout() } }

    private var current: Double = 0
    private var duration: Double = 0
    private var seekSide = 0
    private var seekAccum = 0
    private var seekUntil = Date.distantPast

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        video.playerLayer.player = player
        video.playerLayer.videoGravity = .resizeAspect
        addSubview(video)
        poster.contentMode = .scaleAspectFit
        poster.isHidden = true
        addSubview(poster)

        dim.backgroundColor = UIColor(white: 0, alpha: 0.45)
        dim.isUserInteractionEnabled = false
        controls.addSubview(dim)
        for (b, img) in [(playButton, Icons.pause()), (prevButton, Icons.prev()), (nextButton, Icons.next()),
                         (fullButton, Icons.fullscreen()), (pipButton, Icons.pip()), (ccButton, Icons.cc()), (gearButton, Icons.gear())] {
            b.setImage(img, for: .normal)
            b.tintColor = .white
            controls.addSubview(b)
        }
        pipButton.isHidden = !AVPictureInPictureController.isPictureInPictureSupported()
        pipButton.addTarget(self, action: #selector(pipTap), for: .touchUpInside)
        airplay.tintColor = .white
        airplay.activeTintColor = Theme.accent
        controls.addSubview(airplay)
        playButton.backgroundColor = UIColor(white: 0, alpha: 0.35)
        playButton.layer.cornerRadius = 32
        prevButton.isHidden = true
        nextButton.isHidden = true
        playButton.addTarget(self, action: #selector(playTap), for: .touchUpInside)
        prevButton.addTarget(self, action: #selector(prevTap), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(nextTap), for: .touchUpInside)
        fullButton.addTarget(self, action: #selector(fullTap), for: .touchUpInside)
        ccButton.addTarget(self, action: #selector(ccTap), for: .touchUpInside)
        gearButton.addTarget(self, action: #selector(gearTap), for: .touchUpInside)
        timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.backgroundColor = UIColor(white: 0, alpha: 0.45)
        timeLabel.layer.cornerRadius = 13
        timeLabel.clipsToBounds = true
        timeLabel.inset = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        controls.addSubview(timeLabel)

        chapterButton.titleLabel?.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
        chapterButton.setTitleColor(.white, for: .normal)
        chapterButton.titleLabel?.lineBreakMode = .byTruncatingTail
        chapterButton.backgroundColor = UIColor(white: 0, alpha: 0.45)
        chapterButton.layer.cornerRadius = 13
        chapterButton.clipsToBounds = true
        chapterButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        chapterButton.isHidden = true
        chapterButton.addTarget(self, action: #selector(chapterTap), for: .touchUpInside)
        controls.addSubview(chapterButton)

        titleLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.isHidden = true
        controls.addSubview(titleLabel)
        downButton.setImage(Icons.chevronDown(), for: .normal)
        downButton.tintColor = .white
        downButton.addTarget(self, action: #selector(downTap), for: .touchUpInside)
        controls.addSubview(downButton)
        channelLabel.font = UIFont.systemFont(ofSize: 14)
        channelLabel.textColor = UIColor(white: 1, alpha: 0.75)
        controls.addSubview(channelLabel)
        autoSwitch.onTintColor = UIColor(white: 0.55, alpha: 1)
        autoSwitch.isOn = Library.shared.autoplay
        autoSwitch.thumbTintColor = .white
        autoSwitch.accessibilityLabel = "Tự phát"
        autoSwitch.addTarget(self, action: #selector(autoChanged), for: .valueChanged)
        controls.addSubview(autoSwitch)
        for (b, sel) in [(likeB, #selector(likeTap)), (dislikeB, #selector(dislikeTap)), (commentB, #selector(commentTap)),
                         (saveB, #selector(saveTap)), (shareB, #selector(shareTap)), (moreB, #selector(moreTap))] as [(UIButton, Selector)] {
            b.tintColor = .white
            b.addTarget(self, action: sel, for: .touchUpInside)
            actionRow.addSubview(b)
        }
        commentB.setImage(Icons.comment(), for: .normal)
        shareB.setImage(Icons.share(), for: .normal)
        moreB.setImage(Icons.moreH(), for: .normal)
        nextLabel.text = "Video khác"
        nextLabel.font = UIFont.systemFont(ofSize: 16, weight: .medium)
        nextLabel.textColor = .white
        nextThumb.contentMode = .scaleAspectFill
        nextThumb.clipsToBounds = true
        nextThumb.layer.cornerRadius = 8
        nextThumb.layer.borderColor = UIColor.white.cgColor
        nextThumb.layer.borderWidth = 2
        nextB.addTarget(self, action: #selector(otherTap), for: .touchUpInside)
        [nextLabel, nextThumb, nextB].forEach { actionRow.addSubview($0) }
        actionRow.isHidden = true
        controls.addSubview(actionRow)
        setActions(liked: 0, saved: false, nextThumbURL: nil)
        addSubview(endScreen)
        addSubview(controls)
        addSubview(otherTray)
        addSubview(upNext)

        lockOverlay.isHidden = true
        lockOverlay.backgroundColor = .clear
        lockOverlay.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lockOverlayTap)))
        unlockBtn.setImage(Icons.lock(), for: .normal)
        unlockBtn.setTitle("  Mở khoá màn hình", for: .normal)
        unlockBtn.tintColor = .white
        unlockBtn.setTitleColor(.white, for: .normal)
        unlockBtn.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        unlockBtn.backgroundColor = UIColor(white: 0.1, alpha: 0.85)
        unlockBtn.layer.cornerRadius = 20
        unlockBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 18, bottom: 10, right: 18)
        unlockBtn.alpha = 0
        unlockBtn.addTarget(self, action: #selector(unlockTap), for: .touchUpInside)
        lockOverlay.addSubview(unlockBtn)
        addSubview(lockOverlay)

        for l in [rippleLeft, rippleRight, zoomLabel] {
            l.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
            l.textColor = .white
            l.textAlignment = .center
            l.backgroundColor = UIColor(white: 0, alpha: 0.5)
            l.clipsToBounds = true
            l.alpha = 0
            l.inset = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
            addSubview(l)
        }

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = self
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        single.require(toFail: double)
        single.delegate = self
        addGestureRecognizer(single)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdSpeed(_:)))
        hold.minimumPressDuration = 0.35
        hold.delegate = self
        addGestureRecognizer(hold)
        let up = UISwipeGestureRecognizer(target: self, action: #selector(swipedUp))
        up.direction = .up
        up.delegate = self
        addGestureRecognizer(up)
        let down = UISwipeGestureRecognizer(target: self, action: #selector(swipedDown))
        down.direction = .down
        down.delegate = self
        addGestureRecognizer(down)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        updateCC()
    }

    func showOtherVideos(_ list: [Video], onPick: @escaping (Video) -> Void) {
        hideControls()
        otherTray.show(list) { [weak self] v in
            self?.otherTray.hide()
            onPick(v)
        }
    }

    func hideOtherVideos() {
        otherTray.hide()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isLocked { return false }
        var v = touch.view
        while let cur = v, cur !== self {
            if cur is UIControl || cur === airplay || cur === otherTray || cur === upNext { return false }
            if cur.superview === endScreen { return false }
            v = cur.superview
        }
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Bỏ khung hình khỏi trình phát (nghe nền khi khoá máy) hoặc gắn lại.
    var attached: Bool {
        get { return video.playerLayer.player != nil }
        set { video.playerLayer.player = newValue ? player : nil }
    }

    // MARK: Trạng thái

    func update(time t: Double, duration d: Double) {
        current = t
        if d.isFinite && d > 0 { duration = d }
        endScreen.update(time: t)
        playButton.setImage(player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? Icons.pause() : Icons.play(), for: .normal)
        let curStr = t < 1 ? "0:00" : Fmt.duration(t)
        let text = duration > 0 ? "\(curStr) / \(Fmt.duration(duration))" : curStr
        if timeLabel.text != text {
            timeLabel.text = text
            setNeedsLayout()
        }
        updateCC()
    }

    func showControls(autoHide: Bool = true) {
        hideTimer?.invalidate()
        if !controlsShown {
            controlsShown = true
            UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
            onControlsChanged?(true)
        }
        if autoHide {
            hideTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                guard let self = self, self.player.rate > 0 else { return }
                self.hideControls()
            }
        }
    }

    func hideControls() {
        hideTimer?.invalidate()
        guard controlsShown else { return }
        controlsShown = false
        UIView.animate(withDuration: 0.25) { self.controls.alpha = 0 }
        onControlsChanged?(false)
    }

    // MARK: Cử chỉ

    @objc private func singleTap(_ g: UITapGestureRecognizer) {
        let x = g.location(in: self).x
        let side = x < bounds.width / 3 ? -1 : (x > bounds.width * 2 / 3 ? 1 : 0)
        // vừa tua bằng chạm hai lần: chạm tiếp cùng bên thì cộng thêm 10 giây
        if side != 0, side == seekSide, Date() < seekUntil {
            seekBy(side)
            return
        }
        if controlsShown { hideControls() } else { showControls() }
    }

    @objc private func doubleTap(_ g: UITapGestureRecognizer) {
        let x = g.location(in: self).x
        if x < bounds.width / 3 {
            seekBy(-1)
        } else if x > bounds.width * 2 / 3 {
            seekBy(1)
        } else {
            onPlayPause?()
            showControls()
        }
    }

    private func seekBy(_ side: Int) {
        if side != seekSide || Date() >= seekUntil { seekAccum = 0 }
        seekSide = side
        seekAccum += 10
        seekUntil = Date().addingTimeInterval(0.8)
        var t = current + Double(side * 10)
        if duration > 0 { t = min(t, duration - 1) }
        t = max(0, t)
        current = t
        onSeek?(t)
        let l = side < 0 ? rippleLeft : rippleRight
        l.text = side < 0 ? "« \(seekAccum) giây" : "\(seekAccum) giây »"
        setNeedsLayout()
        layoutIfNeeded()
        l.layer.removeAllAnimations()
        l.alpha = 1
        UIView.animate(withDuration: 0.3, delay: 0.6, options: [.beginFromCurrentState], animations: { l.alpha = 0 }, completion: nil)
    }

    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        guard g.state == .ended else { return }
        let fill = g.scale > 1
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        guard video.playerLayer.videoGravity != gravity else { return }
        video.playerLayer.videoGravity = gravity
        poster.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        zoomLabel.text = fill ? "Phóng to vừa màn hình" : "Kích thước gốc"
        setNeedsLayout()
        layoutIfNeeded()
        zoomLabel.layer.removeAllAnimations()
        zoomLabel.alpha = 1
        UIView.animate(withDuration: 0.3, delay: 1, options: [.beginFromCurrentState], animations: { self.zoomLabel.alpha = 0 }, completion: nil)
    }

    @objc private func playTap() {
        onPlayPause?()
        showControls()
    }

    @objc private func prevTap() { onPrev?() }
    @objc private func likeTap() { onLike?(); showControls() }
    @objc private func dislikeTap() { onDislike?(); showControls() }
    @objc private func commentTap() { onComments?() }
    @objc private func saveTap() { onSave?(); showControls() }
    @objc private func shareTap() { onShare?(shareB); showControls(autoHide: false) }
    @objc private func moreTap() { onMore?(moreB); showControls(autoHide: false) }
    @objc private func otherTap() { onOtherVideos?() }
    @objc private func autoChanged() {
        Library.shared.autoplay = autoSwitch.isOn
        zoomLabel.text = autoSwitch.isOn ? "Tự phát đang bật" : "Tự phát đang tắt"
        setNeedsLayout()
        layoutIfNeeded()
        zoomLabel.layer.removeAllAnimations()
        zoomLabel.alpha = 1
        UIView.animate(withDuration: 0.3, delay: 1.2, options: [.beginFromCurrentState], animations: { self.zoomLabel.alpha = 0 }, completion: nil)
        showControls()
    }
    @objc private func nextTap() { onNext?() }
    @objc private func downTap() { if isFullscreen { onFullscreen?() } else { onMinimize?() }; showControls() }
    @objc private func fullTap() { onFullscreen?(); showControls() }
    @objc private func chapterTap() { onChapters?(); showControls() }
    @objc private func pipTap() { onPiP?() }
    @objc private func gearTap() { onSettings?(gearButton); showControls(autoHide: false) }
    @objc private func swipedUp() { onSwipeUp?() }
    @objc private func swipedDown() { onSwipeDown?() }
    @objc private func holdSpeed(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            onHoldSpeed?(true)
            zoomLabel.text = "2x »"
            setNeedsLayout()
            layoutIfNeeded()
            zoomLabel.layer.removeAllAnimations()
            zoomLabel.alpha = 1
        case .ended, .cancelled, .failed:
            onHoldSpeed?(false)
            UIView.animate(withDuration: 0.25) { self.zoomLabel.alpha = 0 }
        default:
            break
        }
    }

    // MARK: Phụ đề & Bản âm thanh (từ danh sách phát HLS)

    private var legible: AVMediaSelectionGroup? {
        return player.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
    }

    private var audible: AVMediaSelectionGroup? {
        return player.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .audible)
    }

    var hasSubtitles: Bool {
        return !(legible?.options.isEmpty ?? true)
    }

    var currentSubtitleName: String {
        guard let item = player.currentItem, let g = legible,
              let cur = item.currentMediaSelection.selectedMediaOption(in: g) else { return "Tắt" }
        return cur.displayName
    }

    var hasMultipleAudioTracks: Bool {
        return (audible?.options.count ?? 0) > 1
    }

    var currentAudioName: String? {
        guard let item = player.currentItem, let g = audible else { return nil }
        return item.currentMediaSelection.selectedMediaOption(in: g)?.displayName ?? g.options.first?.displayName
    }

    func subtitleSheetItems(afterPick: @escaping () -> Void) -> [DarkSheetItem] {
        guard let item = player.currentItem, let g = legible else { return [] }
        let cur = item.currentMediaSelection.selectedMediaOption(in: g)
        var list = [DarkSheetItem(title: "Tắt", selected: cur == nil) { [weak self] in
            item.select(nil, in: g)
            self?.updateCC()
            afterPick()
        }]
        for o in g.options {
            list.append(DarkSheetItem(title: o.displayName, selected: o == cur) { [weak self] in
                item.select(o, in: g)
                self?.updateCC()
                afterPick()
            })
        }
        return list
    }

    func audioSheetItems(afterPick: @escaping () -> Void) -> [DarkSheetItem] {
        guard let item = player.currentItem, let g = audible else { return [] }
        let cur = item.currentMediaSelection.selectedMediaOption(in: g)
        return g.options.map { o in
            DarkSheetItem(title: o.displayName, selected: o == cur) {
                item.select(o, in: g)
                afterPick()
            }
        }
    }

    private func updateCC() {
        guard let item = player.currentItem, let g = legible, !g.options.isEmpty else {
            ccButton.isHidden = true
            return
        }
        ccButton.isHidden = false
        let on = item.currentMediaSelection.selectedMediaOption(in: g) != nil
        ccButton.alpha = on ? 1 : 0.5
    }

    @objc private func lockOverlayTap() {
        showUnlockPrompt()
    }

    @objc private func unlockTap() {
        isLocked = false
    }

    private func showUnlockPrompt() {
        lockHideTimer?.invalidate()
        UIView.animate(withDuration: 0.2) { self.unlockBtn.alpha = 1 }
        lockHideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            guard let self = self, self.isLocked else { return }
            UIView.animate(withDuration: 0.25) { self.unlockBtn.alpha = 0 }
        }
    }

    @objc private func ccTap() {
        let items = subtitleSheetItems {}
        guard !items.isEmpty else { return }
        showControls(autoHide: false)
        parentViewController?.present(DarkSheetController(title: "Phụ đề", items: items), animated: true)
    }

    private var parentViewController: UIViewController? {
        var r: UIResponder? = self
        while let n = r?.next {
            if let vc = n as? UIViewController { return vc }
            r = n
        }
        return nil
    }

    // MARK: Bố cục

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        video.frame = b
        poster.frame = b
        controls.frame = b
        dim.frame = b
        otherTray.frame = b
        upNext.frame = b
        lockOverlay.frame = b
        unlockBtn.sizeToFit()
        unlockBtn.center = CGPoint(x: b.midX, y: b.midY)
        // thẻ cuối video bám theo khung hình thật (không gồm viền đen)
        let vr = video.playerLayer.videoRect
        endScreen.frame = vr.width > 10 ? vr : b
        let big: CGFloat = 64
        playButton.frame = CGRect(x: b.midX - big / 2, y: b.midY - big / 2, width: big, height: big)
        let gap: CGFloat = min(140, b.width / 5)
        prevButton.frame = CGRect(x: b.midX - gap - 24, y: b.midY - 24, width: 48, height: 48)
        nextButton.frame = CGRect(x: b.midX + gap - 24, y: b.midY - 24, width: 48, height: 48)
        let pad: CGFloat = isFullscreen ? 20 : 8
        let bottom = b.height - bottomInset
        fullButton.frame = CGRect(x: b.width - 44 - pad, y: bottom - 44, width: 44, height: 44)
        timeLabel.sizeToFit()
        let pillH: CGFloat = 26
        let pillY = bottom - 22 - pillH / 2
        timeLabel.frame = CGRect(x: pad + 8, y: pillY, width: timeLabel.bounds.width, height: pillH)
        if !chapterButton.isHidden {
            let cx = timeLabel.frame.maxX + 8
            let maxCW = max(0, fullButton.frame.minX - cx - 8)
            let cs = chapterButton.sizeThatFits(CGSize(width: maxCW, height: pillH))
            chapterButton.frame = CGRect(x: cx, y: pillY, width: min(cs.width, maxCW), height: pillH)
        }
        let topY: CGFloat = isFullscreen ? max(safeAreaInsets.top, 16) : 4
        let step: CGFloat = isFullscreen ? 48 : 40
        downButton.frame = CGRect(x: pad, y: topY, width: 44, height: 44)
        gearButton.frame = CGRect(x: b.width - 44 - pad, y: topY, width: 44, height: 44)
        ccButton.frame = CGRect(x: gearButton.frame.minX - step, y: topY, width: 44, height: 44)
        var leftEdge = ccButton.isHidden ? gearButton.frame.minX : ccButton.frame.minX
        airplay.frame = CGRect(x: leftEdge - step, y: topY, width: 44, height: 44)
        leftEdge = airplay.frame.minX
        if !pipButton.isHidden {
            pipButton.frame = CGRect(x: leftEdge - step, y: topY, width: 44, height: 44)
            leftEdge = pipButton.frame.minX
        }
        // công tắc Tự phát (tự chuyển sang video tiếp theo) luôn ở cạnh nhóm nút phải
        let sw = autoSwitch.bounds.size
        autoSwitch.frame.origin = CGPoint(x: leftEdge - (isFullscreen ? 14 : 8) - sw.width, y: topY + (44 - sw.height) / 2)
        if isFullscreen {
            let tx = downButton.frame.maxX + 12
            let tw = max(0, autoSwitch.frame.minX - tx - 16)
            titleLabel.frame = CGRect(x: tx, y: topY, width: tw, height: 26)
            channelLabel.frame = CGRect(x: tx, y: titleLabel.frame.maxY, width: tw, height: 20)
            let rh = PlayerView.actionRowHeight
            actionRow.frame = CGRect(x: 0, y: b.height - max(safeAreaInsets.bottom, 12) - rh, width: b.width, height: rh)
            var x = pad + 8
            for btn in [likeB, dislikeB, commentB, saveB, shareB, moreB] {
                btn.frame = CGRect(x: x, y: 4, width: 48, height: 48)
                x += 56
            }
            let th: CGFloat = 44, tw2: CGFloat = 78
            nextThumb.frame = CGRect(x: b.width - pad - 8 - tw2, y: (rh - th) / 2, width: tw2, height: th)
            nextLabel.sizeToFit()
            nextLabel.frame.origin = CGPoint(x: nextThumb.frame.minX - 12 - nextLabel.bounds.width, y: (rh - nextLabel.bounds.height) / 2)
            nextB.frame = CGRect(x: nextLabel.frame.minX, y: 0, width: nextThumb.frame.maxX - nextLabel.frame.minX, height: rh)
        } else {
            titleLabel.frame = CGRect(x: pad + 8, y: topY, width: max(0, autoSwitch.frame.minX - pad - 16), height: 44)
        }
        for (l, cx) in [(rippleLeft, b.width / 6), (rippleRight, b.width * 5 / 6), (zoomLabel, b.midX)] {
            let s = l.sizeThatFits(CGSize(width: 300, height: 60))
            l.frame = CGRect(x: cx - s.width / 2, y: l === zoomLabel ? 24 : b.midY - s.height / 2, width: s.width, height: s.height)
            l.layer.cornerRadius = s.height / 2
        }
    }
}

private final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { return AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { return layer as! AVPlayerLayer }
}

/// Dải "Video khác" dạng thẻ ngang có ảnh bìa trong chế độ toàn màn hình.
private final class OtherVideosTray: UIView, UIGestureRecognizerDelegate {
    private let sheet = UIView()
    private let titleL = UILabel()
    private let closeB = UIButton(type: .custom)
    private let scroll = UIScrollView()
    private var cards: [UIControl] = []
    private var videos: [Video] = []
    private var onPick: ((Video) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = UIColor(white: 0, alpha: 0.45)
        let bgTap = UITapGestureRecognizer(target: self, action: #selector(hide))
        bgTap.delegate = self
        addGestureRecognizer(bgTap)

        sheet.backgroundColor = UIColor(white: 0.08, alpha: 0.96)
        sheet.layer.cornerRadius = 16
        sheet.clipsToBounds = true
        titleL.text = "Video khác"
        titleL.font = UIFont.systemFont(ofSize: 17, weight: .bold)
        titleL.textColor = .white
        closeB.setImage(Icons.close(), for: .normal)
        closeB.tintColor = .white
        closeB.addTarget(self, action: #selector(hide), for: .touchUpInside)
        scroll.showsHorizontalScrollIndicator = false
        [titleL, closeB, scroll].forEach { sheet.addSubview($0) }
        addSubview(sheet)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ list: [Video], onPick: @escaping (Video) -> Void) {
        self.onPick = onPick
        self.videos = Array(list.prefix(20))
        cards.forEach { $0.removeFromSuperview() }
        cards = videos.enumerated().map { i, v in
            let card = UIControl()
            card.tag = i
            card.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            let img = UIImageView(frame: CGRect(x: 0, y: 0, width: 204, height: 115))
            img.contentMode = .scaleAspectFill
            img.clipsToBounds = true
            img.layer.cornerRadius = 10
            img.backgroundColor = UIColor(white: 0.18, alpha: 1)
            img.isUserInteractionEnabled = false
            img.setRemote(Core.shared.thumbURL(v.id))
            let dur = PaddedLabel()
            dur.text = v.live ? "TRỰC TIẾP" : Fmt.duration(v.duration)
            dur.isHidden = dur.text?.isEmpty ?? true
            dur.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            dur.textColor = .white
            dur.backgroundColor = UIColor(white: 0, alpha: 0.8)
            dur.layer.cornerRadius = 4
            dur.clipsToBounds = true
            dur.sizeToFit()
            dur.frame.origin = CGPoint(x: 204 - dur.bounds.width - 6, y: 115 - dur.bounds.height - 6)
            img.addSubview(dur)
            let tl = UILabel(frame: CGRect(x: 0, y: 121, width: 204, height: 36))
            tl.text = v.title
            tl.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            tl.textColor = .white
            tl.numberOfLines = 2
            tl.isUserInteractionEnabled = false
            let ch = UILabel(frame: CGRect(x: 0, y: 158, width: 204, height: 16))
            ch.text = v.channel
            ch.font = UIFont.systemFont(ofSize: 12)
            ch.textColor = UIColor(white: 0.72, alpha: 1)
            ch.isUserInteractionEnabled = false
            [img, tl, ch].forEach { card.addSubview($0) }
            scroll.addSubview(card)
            return card
        }
        isHidden = false
        setNeedsLayout()
    }

    @objc func hide() {
        isHidden = true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !sheet.frame.contains(touch.location(in: self))
    }

    @objc private func tapped(_ c: UIControl) {
        guard c.tag < videos.count else { return }
        onPick?(videos[c.tag])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h: CGFloat = 242 + safeAreaInsets.bottom
        sheet.frame = CGRect(x: 12, y: bounds.height - h - 10, width: bounds.width - 24, height: h)
        let sw = sheet.bounds.width
        titleL.frame = CGRect(x: 16, y: 12, width: sw - 64, height: 28)
        closeB.frame = CGRect(x: sw - 48, y: 6, width: 40, height: 40)
        scroll.frame = CGRect(x: 0, y: 46, width: sw, height: 184)
        var x: CGFloat = 16
        for c in cards {
            c.frame = CGRect(x: x, y: 0, width: 204, height: 178)
            x += 216
        }
        scroll.contentSize = CGSize(width: x + 4, height: 184)
    }
}
