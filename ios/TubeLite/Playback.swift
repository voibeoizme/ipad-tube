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
        args = ["id": id, "q": quality, "mode": Library.shared.mode, "audio": audio]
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
    func recover() {
        guard !sources.isEmpty else { request(refresh: true); return }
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
        item.preferredForwardBufferDuration = 30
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
        args = ["id": id, "q": quality, "mode": Library.shared.mode, "audio": audio]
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
                        self.recover()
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

/// Thanh mỏng dưới trình phát: các đoạn SponsorBlock và chương, kèm vị trí đang xem.
final class SegmentBar: UIView {
    var duration: Double = 0 { didSet { setNeedsDisplay() } }
    var segments: [[String: Any]] = [] { didSet { setNeedsDisplay() } }
    var chapters: [Double] = [] { didSet { setNeedsDisplay() } }
    var position: Double = 0 { didSet { if abs(position - oldValue) > 0.5 { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard duration > 0 else { return }
        let w = bounds.width, h = bounds.height
        Theme.card.setFill()
        UIRectFill(bounds)
        Theme.accent.withAlphaComponent(0.55).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: w * CGFloat(min(1, position / duration)), height: h))
        for s in segments {
            guard let a = (s["start"] as? NSNumber)?.doubleValue, let b = (s["end"] as? NSNumber)?.doubleValue else { continue }
            (UIColor(css: s["color"] as? String) ?? .green).setFill()
            let x = w * CGFloat(a / duration)
            let ww = max(2, w * CGFloat((b - a) / duration))
            UIRectFill(CGRect(x: x, y: 0, width: ww, height: h))
        }
        Theme.bg.setFill()
        for c in chapters where c > 0 {
            UIRectFill(CGRect(x: w * CGFloat(c / duration) - 1, y: 0, width: 2, height: h))
        }
    }
}
