import UIKit
import AVFoundation

/// Trình phát riêng kiểu YouTube (thay cho bộ điều khiển mặc định của iOS):
/// chạm để hiện/ẩn nút, chạm hai lần bên trái/phải để tua 10 giây (chạm tiếp để cộng dồn),
/// chụm hai ngón để phóng to lấp đầy màn hình, nút toàn màn hình, phụ đề, cài đặt.
final class PlayerView: UIView {
    let player: AVPlayer
    private let video = VideoLayerView()
    let poster = UIImageView()
    private let dim = UIView()
    let controls = UIView()
    let endScreen = EndScreenView()
    let upNext = UpNextView()
    private let playButton = UIButton(type: .custom)
    private let prevButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let fullButton = UIButton(type: .custom)
    private let ccButton = UIButton(type: .custom)
    private let gearButton = UIButton(type: .custom)
    private let timeLabel = UILabel()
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
    private var hideTimer: Timer?
    private(set) var controlsShown = true

    var onSeek: ((Double) -> Void)?
    var onPlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrev: (() -> Void)?
    var onFullscreen: (() -> Void)?
    var onSettings: ((UIView) -> Void)?
    var onControlsChanged: ((Bool) -> Void)?
    var hasNext = false { didSet { nextButton.isHidden = !hasNext } }
    var hasPrev = false { didSet { prevButton.isHidden = !hasPrev } }
    var isFullscreen = false {
        didSet {
            fullButton.setImage(isFullscreen ? Icons.exitFullscreen() : Icons.fullscreen(), for: .normal)
            titleLabel.isHidden = !isFullscreen
            for v in [downButton, channelLabel, actionRow] as [UIView] { v.isHidden = !isFullscreen }
            autoSwitch.isOn = Library.shared.autoplay
            setNeedsLayout()
        }
    }
    var title: String? { didSet { titleLabel.text = title } }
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
                         (fullButton, Icons.fullscreen()), (ccButton, Icons.cc()), (gearButton, Icons.gear())] {
            b.setImage(img, for: .normal)
            b.tintColor = .white
            controls.addSubview(b)
        }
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
        timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        timeLabel.textColor = .white
        controls.addSubview(timeLabel)
        titleLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.isHidden = true
        controls.addSubview(titleLabel)
        downButton.setImage(Icons.chevronDown(), for: .normal)
        downButton.tintColor = .white
        downButton.addTarget(self, action: #selector(fullTap), for: .touchUpInside)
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
        addSubview(controls)
        addSubview(endScreen)
        addSubview(upNext)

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
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        single.require(toFail: double)
        addGestureRecognizer(single)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        updateCC()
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
        let text = duration > 0 ? "\(Fmt.duration(t)) / \(Fmt.duration(duration))" : Fmt.duration(t)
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
    @objc private func fullTap() { onFullscreen?(); showControls() }
    @objc private func gearTap() { onSettings?(gearButton); showControls(autoHide: false) }

    // MARK: Phụ đề (từ danh sách phát HLS)

    private var legible: AVMediaSelectionGroup? {
        return player.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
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

    @objc private func ccTap() {
        guard let item = player.currentItem, let g = legible else { return }
        showControls(autoHide: false)
        let a = UIAlertController(title: "Phụ đề", message: nil, preferredStyle: .actionSheet)
        let cur = item.currentMediaSelection.selectedMediaOption(in: g)
        a.addAction(UIAlertAction(title: "Tắt" + (cur == nil ? " ✓" : ""), style: .default) { [weak self] _ in
            item.select(nil, in: g)
            self?.updateCC()
        })
        for o in g.options {
            let name = o.displayName
            a.addAction(UIAlertAction(title: name + (o == cur ? " ✓" : ""), style: .default) { [weak self] _ in
                item.select(o, in: g)
                self?.updateCC()
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        a.popoverPresentationController?.sourceView = ccButton
        a.popoverPresentationController?.sourceRect = ccButton.bounds
        parentViewController?.present(a, animated: true, completion: nil)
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
        upNext.frame = b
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
        timeLabel.frame = CGRect(x: pad + 8, y: bottom - 22 - timeLabel.bounds.height / 2, width: timeLabel.bounds.width, height: timeLabel.bounds.height)
        let topY: CGFloat = isFullscreen ? max(safeAreaInsets.top, 16) : 4
        gearButton.frame = CGRect(x: b.width - 44 - pad, y: topY, width: 44, height: 44)
        ccButton.frame = CGRect(x: gearButton.frame.minX - (isFullscreen ? 56 : 44), y: topY, width: 44, height: 44)
        // công tắc Tự phát (tự chuyển sang video tiếp theo) luôn ở cạnh nút phụ đề, như YouTube
        let sw = autoSwitch.bounds.size
        let ccLeft = ccButton.isHidden ? ccButton.frame.maxX : ccButton.frame.minX
        autoSwitch.frame.origin = CGPoint(x: ccLeft - (isFullscreen ? 16 : 8) - sw.width, y: topY + (44 - sw.height) / 2)
        if isFullscreen {
            downButton.frame = CGRect(x: pad, y: topY, width: 44, height: 44)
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
