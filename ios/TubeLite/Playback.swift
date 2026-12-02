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
    /// Kết quả của "play" (chất lượng, thời lượng, phụ đề…)
    var onInfo: (([String: Any]) -> Void)?

    private(set) var sources: [[String: Any]] = []
    private var index = 0
    private var refreshed = false
    private var token = 0
    private var statusObs: NSKeyValueObservation?
    private var timer: Timer?
    private var args: [String: Any] = [:]
    private(set) var currentKind = ""

    init(player: AVPlayer) {
        self.player = player
    }

    deinit { timer?.invalidate() }

    func load(id: String, quality: Int, audio: Bool) {
        refreshed = false
        args = ["id": id, "q": quality, "mode": Library.shared.mode, "audio": audio]
        request(refresh: false)
    }

    func cancel() {
        token += 1
        timer?.invalidate()
        statusObs = nil
    }

    private func request(refresh: Bool) {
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
                self.index = 0
                self.tryCurrent()
            case .failure(let e):
                self.onFail?(e.message)
            }
        }
    }

    /// Nguồn hiện tại hỏng giữa chừng: chuyển sang nguồn khác.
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
                onFail?("Không phát được video này.\nThử đổi “Cách phát” trong Thư viện › Cài đặt.")
            }
            return
        }
        let src = sources[index]
        guard let s = src["url"] as? String, let url = URL(string: s) else { next(); return }
        currentKind = src["kind"] as? String ?? ""
        NSLog("tube: thử nguồn %@ %@", currentKind, s)
        onStatus?("Đang mở video…")
        let t = token
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 20
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self = self, t == self.token, it === self.player.currentItem else { return }
                switch it.status {
                case .readyToPlay:
                    self.timer?.invalidate()
                    self.onStatus?(nil)
                    self.onReady?()
                case .failed:
                    NSLog("tube: nguồn lỗi %@", it.error?.localizedDescription ?? "")
                    self.next()
                default:
                    break
                }
            }
        }
        player.replaceCurrentItem(with: item)
        timer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            guard let self = self, t == self.token, self.player.currentItem?.status != .readyToPlay else { return }
            NSLog("tube: nguồn quá lâu, thử nguồn khác")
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
