import AVFoundation
import UIKit

/// Lấy luồng phát từ lõi rồi thử lần lượt từng nguồn cho tới khi AVPlayer phát được.
final class StreamLoader {
    let player: AVPlayer
    /// Chữ hiển thị trên trình phát (nil = ẩn)
    var onStatus: ((String?) -> Void)?
    /// Đã sẵn sàng phát
    var onReady: (() -> Void)?
    /// Mọi nguồn đều lỗi
    var onFail: ((String) -> Void)?
    /// Đang phát thì mục phát hỏng (trước khi nạp lại tại chỗ)
    var onMidwayFail: (() -> Void)?
    /// Kết quả của "play" (chất lượng, thời lượng, phụ đề…)
    var onInfo: (([String: Any]) -> Void)?
    /// Có vừa phát lại sau khi dừng lâu hay không (để lấy link mới ngay khi lỗi).
    var preferFreshRecovery: (() -> Bool)?

    private(set) var sources: [[String: Any]] = []
    private var index = 0
    private var refreshed = false
    private var token = 0
    private var statusObs: NSKeyValueObservation?
    private var errObs: [NSObjectProtocol] = []
    private var timer: Timer?
    private var args: [String: Any] = [:]
    private(set) var currentKind = ""
    /// Số lần nạp lại cùng nguồn (khi đứng hình / lỗi giữa chừng)
    private var reloads = 0
    private var lastReload = Date.distantPast

    init(player: AVPlayer) {
        self.player = player
    }

    deinit { timer?.invalidate() }

    func load(id: String, quality: Int, audio: Bool) {
        refreshed = false
        reloads = 0
        args = ["id": id, "q": quality, "mode": Library.shared.mode, "audio": audio, "incognito": Account.shared.incognito]
        request(refresh: false)
    }

    func cancel() {
        token += 1
        timer?.invalidate()
        statusObs = nil
    }

    private func request(refresh: Bool, keepIndex: Int = 0) {
        token += 1
        let t = token
        onStatus?("Đang lấy luồng video…")
        var a = args
        a["refresh"] = refresh
        Core.shared.call("play", a) { [weak self] r in
            guard let self = self, t == self.token else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.onInfo?(d)
                self.sources = d["sources"] as? [[String: Any]] ?? []
                self.index = keepIndex < self.sources.count ? keepIndex : 0
                self.tryCurrent()
            case .failure(let e):
                self.onFail?(e.message)
            }
        }
    }

    /// Đang phát thì đứng hình hoặc lỗi giữa chừng: nạp lại chính nguồn đó (vị trí xem
    /// do màn hình xem giữ). Lỗi lặp lại liên tục mới đổi sang nguồn khác.
    /// `fresh`: lấy link mới ngay (sau khi dừng lâu link thường đã hết hạn).
    func recover(fresh: Bool = false) {
        guard !sources.isEmpty else { request(refresh: true); return }
        if fresh {
            lastReload = Date()
            Core.shared.log("nạp lại nguồn \(currentKind) với link mới")
            request(refresh: true, keepIndex: index)
            return
        }
        // đã phát ổn một lúc thì đếm lại từ đầu
        if Date().timeIntervalSince(lastReload) > 120 { reloads = 0 }
        lastReload = Date()
        reloads += 1
        Core.shared.log("nạp lại nguồn \(currentKind) lần \(reloads)")
        switch reloads {
        case 1, 2:
            tryCurrent()
        case 3:
            // link có thể đã hết hạn: lấy thông tin luồng mới, giữ cách phát
            let keep = index
            request(refresh: true, keepIndex: keep)
        default:
            reloads = 0
            next()
        }
    }

    /// Nguồn hiện tại hỏng: chuyển sang nguồn khác.
    func next() {
        index += 1
        tryCurrent()
    }

    private func tryCurrent() {
        timer?.invalidate()
        guard index < sources.count else {
            if !refreshed {
                refreshed = true // link có thể hết hạn: lấy lại một lần
                request(refresh: true)
            } else {
                onFail?("Không phát được video này.\nKiểm tra mạng rồi bấm Thử lại. Nếu vẫn lỗi, thử đổi “Cách phát” trong Thư viện › Cài đặt hoặc đăng nhập tài khoản Google.")
            }
            return
        }
        let src = sources[index]
        guard let s = src["url"] as? String, let url = URL(string: s) else { next(); return }
        currentKind = src["kind"] as? String ?? ""
        Core.shared.log("thử nguồn \(currentKind) \(s.prefix(80))")
        onStatus?("Đang mở video…")
        let item = AVPlayerItem(url: url)
        // bộ đệm vừa phải: iPad Air 1 chỉ có 1 GB RAM
        item.preferredForwardBufferDuration = 20
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        // giới hạn tốc độ bit theo chất lượng đã chọn để AVPlayer không tự nhảy lên bản nặng hơn
        if let q = args["q"] as? Int, q > 0 {
            item.preferredPeakBitRate = Double(q <= 360 ? 1_200_000 : q <= 480 ? 2_500_000 : q <= 720 ? 6_500_000 : 10_000_000)
        }
        play(item)
    }

    /// Phát bản đã tải về máy. Lỗi thì quay về phát trực tuyến.
    func loadLocal(id: String, quality: Int, audio: Bool, item: AVPlayerItem) {
        refreshed = false
        reloads = 0
        args = ["id": id, "q": quality, "mode": Library.shared.mode, "audio": audio, "incognito": Account.shared.incognito]
        token += 1
        sources = []
        index = 0
        currentKind = "offline"
        onInfo?(["qualities": [Int](), "duration": item.asset.duration.seconds])
        play(item)
    }

    private func play(_ item: AVPlayerItem) {
        let t = token
        var wasReady = false
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, t == self.token, it === self.player.currentItem else { return }
                switch it.status {
                case .readyToPlay:
                    wasReady = true
                    self.timer?.invalidate()
                    self.onStatus?(nil)
                    self.onReady?()
                case .failed:
                    Core.shared.log("nguồn lỗi (đã phát: \(wasReady)) \(it.error.map { "\($0)" } ?? "")")
                    if wasReady {
                        // đã phát được rồi mới hỏng: nạp lại cùng nguồn tại chỗ đang xem
                        self.onMidwayFail?()
                        self.recover(fresh: self.preferFreshRecovery?() ?? false)
                    } else {
                        self.next()
                    }
                default:
                    break
                }
            }
        }
        errObs.forEach { NotificationCenter.default.removeObserver($0) }
        errObs = [NotificationCenter.default.addObserver(forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main) { _ in
            if let e = item.errorLog()?.events.last {
                Core.shared.log("AVPlayer lỗi \(e.errorStatusCode) \(e.errorDomain) \(e.errorComment ?? "") \(e.uri?.prefix(70) ?? "")")
            }
        }, NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
            Core.shared.log("AVPlayer đứng chờ tại \(Int(self?.player.currentTime().seconds ?? -1))s")
        }]
        player.replaceCurrentItem(with: item)
        timer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            guard let self = self, t == self.token, self.player.currentItem?.status != .readyToPlay else { return }
            Core.shared.log("nguồn quá 25s chưa sẵn sàng, thử nguồn khác")
            self.next()
        }
    }
}

/// Thanh tua kiểu YouTube dưới trình phát: phần đã xem màu đỏ, phần đã tải màu xám,
/// các chương cách nhau bằng khe nhỏ, đoạn SponsorBlock tô màu. Chạm hoặc kéo để tua;
/// khi kéo hiện bong bóng tên chương và thời gian.
final class SegmentBar: UIView {
    var duration: Double = 0 { didSet { setNeedsDisplay() } }
    var segments: [[String: Any]] = [] { didSet { setNeedsDisplay() } }
    var chapters: [Double] = [] { didSet { setNeedsDisplay() } }
    var chapterTitles: [String] = []
    var position: Double = 0 { didSet { if !dragging && abs(position - oldValue) > 0.2 { setNeedsDisplay() } } }
    var buffered: Double = 0 { didSet { if abs(buffered - oldValue) > 1 { setNeedsDisplay() } } }
    var onSeek: ((Double) -> Void)?
    /// Vùng chạm cao hơn thanh vẽ để dễ bấm trên iPad.
    static let height: CGFloat = 26

    private var dragging = false
    private var dragT: Double = 0
    private let bubble = PaddedLabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        bubble.inset = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        bubble.numberOfLines = 2
        bubble.textAlignment = .center
        bubble.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        bubble.textColor = .white
        bubble.backgroundColor = UIColor(white: 0.1, alpha: 0.9)
        bubble.layer.cornerRadius = 8
        bubble.clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func chapterTitle(at t: Double) -> String? {
        guard !chapters.isEmpty, chapters.count == chapterTitles.count else { return nil }
        var i = -1
        for (k, c) in chapters.enumerated() where c <= t + 0.01 { i = k }
        return i >= 0 ? chapterTitles[i] : nil
    }

    private var trackY: CGFloat { return 9 }

    override func draw(_ rect: CGRect) {
        guard duration > 0 else { return }
        let w = bounds.width
        let th: CGFloat = dragging ? 5 : 3
        let y = trackY - th / 2
        let pos = dragging ? dragT : position
        func x(_ t: Double) -> CGFloat { return w * CGFloat(max(0, min(1, t / duration))) }
        Theme.sub.withAlphaComponent(0.35).setFill()
        UIRectFill(CGRect(x: 0, y: y, width: w, height: th))
        Theme.sub.withAlphaComponent(0.6).setFill()
        UIRectFill(CGRect(x: 0, y: y, width: x(max(buffered, pos)), height: th))
        Theme.accent.setFill()
        UIRectFill(CGRect(x: 0, y: y, width: x(pos), height: th))
        for s in segments {
            guard let a = (s["start"] as? NSNumber)?.doubleValue, let b = (s["end"] as? NSNumber)?.doubleValue else { continue }
            (UIColor(css: s["color"] as? String) ?? .green).setFill()
            UIRectFill(CGRect(x: x(a), y: y, width: max(2, x(b) - x(a)), height: th))
        }
        // khe giữa các chương
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.setBlendMode(.clear)
        for c in chapters where c > 0 {
            ctx?.fill(CGRect(x: x(c) - 1, y: y - 1, width: 2, height: th + 2))
        }
        ctx?.setBlendMode(.normal)
        // núm tròn
        let r: CGFloat = dragging ? 8 : 6
        Theme.accent.setFill()
        UIBezierPath(ovalIn: CGRect(x: x(pos) - r, y: trackY - r, width: r * 2, height: r * 2)).fill()
    }

    private func time(at p: CGPoint) -> Double {
        guard bounds.width > 0 else { return 0 }
        return duration * Double(max(0, min(1, p.x / bounds.width)))
    }

    private func showBubble() {
        guard let sv = superview else { return }
        if bubble.superview !== sv { sv.addSubview(bubble) }
        let title = chapterTitle(at: dragT)
        bubble.text = (title.map { $0 + "\n" } ?? "") + Fmt.duration(dragT)
        let s = bubble.sizeThatFits(CGSize(width: 280, height: 60))
        let cx = frame.minX + bounds.width * CGFloat(dragT / max(duration, 1))
        let bx = max(8, min(sv.bounds.width - s.width - 8, cx - s.width / 2))
        bubble.frame = CGRect(x: bx, y: frame.minY - s.height - 6, width: min(s.width, 280), height: s.height)
        bubble.isHidden = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard duration > 0, let t = touches.first else { return }
        dragging = true
        dragT = time(at: t.location(in: self))
        showBubble()
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard dragging, let t = touches.first else { return }
        dragT = time(at: t.location(in: self))
        showBubble()
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard dragging else { return }
        dragging = false
        bubble.isHidden = true
        position = dragT
        setNeedsDisplay()
        onSeek?(dragT)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        dragging = false
        bubble.isHidden = true
        setNeedsDisplay()
    }
}
