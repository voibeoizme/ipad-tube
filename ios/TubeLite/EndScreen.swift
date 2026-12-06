import UIKit

/// Thẻ cuối video như trên YouTube (Stream Tube 1.0.5: endscreen). Vị trí, kích thước
/// tính theo tỉ lệ khung hình video; mỗi thẻ chỉ hiện trong khoảng thời gian của nó.
final class EndScreenView: UIView {
    struct Card {
        let kind: String      // "video" | "channel" | "playlist"
        let target: String
        let title: String
        let image: String?
        let style: String
        let left, top, width, aspect: CGFloat
        let start, end: Double
    }

    var onOpen: ((Card) -> Void)?
    /// Ẩn hẳn (ví dụ khi đang hiện bảng Video tiếp theo).
    var suppressed = false { didSet { refresh() } }
    private var cards: [Card] = []
    private var views: [UIButton] = []
    private var time: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Chạm vào chỗ trống thì để lớp điều khiển phía dưới nhận.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let v = super.hitTest(point, with: event)
        return v === self ? nil : v
    }

    func set(_ list: [[String: Any]]) {
        views.forEach { $0.removeFromSuperview() }
        views = []
        cards = list.compactMap { d in
            func f(_ k: String) -> CGFloat { return CGFloat((d[k] as? NSNumber)?.doubleValue ?? 0) }
            guard let kind = d["kind"] as? String, let target = d["target"] as? String else { return nil }
            return Card(kind: kind, target: target, title: d["title"] as? String ?? "", image: d["image"] as? String,
                        style: d["style"] as? String ?? "", left: f("left"), top: f("top"), width: f("width"),
                        aspect: max(0.25, f("aspect")), start: (d["start"] as? NSNumber)?.doubleValue ?? 0,
                        end: (d["end"] as? NSNumber)?.doubleValue ?? 0)
        }
        for (i, c) in cards.enumerated() {
            let b = UIButton(type: .custom)
            b.tag = i
            b.clipsToBounds = true
            b.backgroundColor = UIColor(white: 0.1, alpha: 0.9)
            b.layer.borderColor = UIColor(white: 1, alpha: 0.85).cgColor
            b.layer.borderWidth = 1
            let img = UIImageView()
            img.contentMode = .scaleAspectFill
            img.clipsToBounds = true
            img.isUserInteractionEnabled = false
            img.setRemote(Core.shared.imageURL(c.image))
            img.tag = 100
            b.addSubview(img)
            if c.kind != "channel" {
                let l = PaddedLabel()
                l.inset = UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
                l.text = c.title
                l.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
                l.textColor = .white
                l.numberOfLines = 2
                l.backgroundColor = UIColor(white: 0, alpha: 0.6)
                l.tag = 101
                b.addSubview(l)
            }
            b.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            b.isHidden = true
            addSubview(b)
            views.append(b)
        }
        setNeedsLayout()
        refresh()
    }

    func update(time t: Double) {
        time = t
        refresh()
    }

    private func refresh() {
        for (i, c) in cards.enumerated() where i < views.count {
            let show = !suppressed && time >= c.start && time < c.end
            if views[i].isHidden == show { views[i].isHidden = !show }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        for (i, c) in cards.enumerated() where i < views.count {
            let bw = c.width * w
            let bh = bw / c.aspect
            let b = views[i]
            b.frame = CGRect(x: c.left * w, y: c.top * h, width: bw, height: bh)
            b.layer.cornerRadius = c.kind == "channel" ? bw / 2 : 4
            b.viewWithTag(100)?.frame = b.bounds
            if let l = b.viewWithTag(101) as? PaddedLabel {
                let lh = min(bh, l.sizeThatFits(CGSize(width: max(0, bw - 12), height: bh)).height)
                l.frame = CGRect(x: 0, y: 0, width: bw, height: lh)
            }
        }
    }

    @objc private func tapped(_ b: UIButton) {
        guard b.tag < cards.count else { return }
        onOpen?(cards[b.tag])
    }
}

/// "Video tiếp theo" khi hết video: đếm ngược rồi tự phát, có nút Huỷ và Phát ngay
/// (Stream Tube Android 1.2.0: Up next countdown).
final class UpNextView: UIView {
    var onPlay: (() -> Void)?
    var onCancel: (() -> Void)?
    private let box = UIView()
    private let caption = UILabel()
    private let thumb = UIImageView()
    private let titleL = UILabel()
    private let channelL = UILabel()
    private let ring = CAShapeLayer()
    private let playB = UIButton(type: .custom)
    private let cancelB = UIButton(type: .system)
    private var timer: Timer?
    private var left = 0
    private var total = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0, alpha: 0.75)
        isHidden = true
        caption.font = UIFont.systemFont(ofSize: 14)
        caption.textColor = UIColor(white: 1, alpha: 0.8)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = 8
        thumb.backgroundColor = UIColor(white: 0.2, alpha: 1)
        titleL.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        titleL.textColor = .white
        titleL.numberOfLines = 2
        channelL.font = UIFont.systemFont(ofSize: 14)
        channelL.textColor = UIColor(white: 1, alpha: 0.7)
        playB.setImage(Icons.play(), for: .normal)
        playB.tintColor = .white
        playB.backgroundColor = UIColor(white: 0, alpha: 0.4)
        playB.layer.cornerRadius = 28
        playB.addTarget(self, action: #selector(playNow), for: .touchUpInside)
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 3
        ring.lineCap = .round
        playB.layer.addSublayer(ring)
        cancelB.setTitle("Huỷ", for: .normal)
        cancelB.setTitleColor(.white, for: .normal)
        cancelB.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        cancelB.backgroundColor = UIColor(white: 1, alpha: 0.15)
        cancelB.layer.cornerRadius = 18
        cancelB.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        [caption, thumb, titleL, channelL, playB, cancelB].forEach { box.addSubview($0) }
        addSubview(box)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    var isCounting: Bool { return timer != nil }

    func start(_ v: Video, seconds: Int = 8) {
        thumb.setRemote(Core.shared.thumbURL(v.id))
        titleL.text = v.title
        channelL.text = v.channel
        total = seconds
        left = seconds
        caption.text = "Video tiếp theo sau \(left)"
        isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        animateRing()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.left -= 1
            if self.left <= 0 { self.playNow() } else { self.caption.text = "Video tiếp theo sau \(self.left)" }
        }
    }

    /// Dừng đếm và ẩn (không gọi onCancel).
    func stop() {
        timer?.invalidate()
        timer = nil
        ring.removeAllAnimations()
        isHidden = true
    }

    private func animateRing() {
        ring.removeAllAnimations()
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = 0
        a.toValue = 1
        a.duration = Double(total)
        ring.strokeEnd = 1
        ring.add(a, forKey: "count")
    }

    @objc private func playNow() {
        stop()
        onPlay?()
    }

    @objc private func cancel() {
        stop()
        onCancel?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = min(bounds.width - 40, 520)
        let tw = min(220, w * 0.45), th = tw * 9 / 16
        box.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - th - 70) / 2, width: w, height: th + 70)
        caption.frame = CGRect(x: 0, y: 0, width: w, height: 20)
        thumb.frame = CGRect(x: 0, y: 28, width: tw, height: th)
        let x = tw + 14
        let ts = titleL.sizeThatFits(CGSize(width: w - x, height: 48))
        titleL.frame = CGRect(x: x, y: 28, width: w - x, height: min(48, ts.height))
        channelL.frame = CGRect(x: x, y: titleL.frame.maxY + 4, width: w - x, height: 18)
        playB.frame = CGRect(x: thumb.frame.midX - 28, y: thumb.frame.midY - 28, width: 56, height: 56)
        ring.frame = playB.bounds
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 28, y: 28), radius: 26.5, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        cancelB.frame = CGRect(x: x, y: thumb.frame.maxY - 36, width: 90, height: 36)
    }
}
