import UIKit

/// Tải ảnh (qua proxy nội bộ) và giữ trong bộ nhớ.
/// - Ảnh kênh (/cavatar) đi đường riêng: lần đầu phải hỏi YouTube nên chậm,
///   không được chiếm chỗ của ảnh thu nhỏ.
/// - Cùng một ảnh đang tải thì gộp lại; lỗi thì thử lại một lần.
/// - Giải mã ảnh ở luồng nền để cuộn không bị giật trên iPad cũ.
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private let avatarSession: URLSession
    private var waiting: [URL: [(UIImage?) -> Void]] = [:]
    private let lock = NSLock()
    private let decodeQueue = DispatchQueue(label: "tube.decode", qos: .userInitiated, attributes: .concurrent)
    private let decodeGate = DispatchSemaphore(value: 2)

    init() {
        cache.countLimit = 180
        cache.totalCostLimit = 28 << 20
        let urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 150 << 20, diskPath: "thumbs")
        func make(_ conns: Int) -> URLSession {
            let cfg = URLSessionConfiguration.default
            cfg.urlCache = urlCache
            cfg.requestCachePolicy = .useProtocolCachePolicy
            cfg.httpMaximumConnectionsPerHost = conns
            cfg.timeoutIntervalForRequest = 25
            return URLSession(configuration: cfg)
        }
        session = make(8)
        avatarSession = make(4)
        NotificationCenter.default.addObserver(self, selector: #selector(clearMemory),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    func load(_ url: URL?, done: @escaping (UIImage?) -> Void) {
        guard let url = url else { done(nil); return }
        if let img = cache.object(forKey: url as NSURL) { done(img); return }
        lock.lock()
        if waiting[url] != nil {
            waiting[url]!.append(done)
            lock.unlock()
            return
        }
        waiting[url] = [done]
        lock.unlock()
        fetch(url, attempt: 0)
    }

    private func fetch(_ url: URL, attempt: Int) {
        let s = url.path.hasPrefix("/cavatar") ? avatarSession : session
        s.dataTask(with: url) { [weak self] data, resp, _ in
            guard let self = self else { return }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data, status == 200 || status == 0 && !data.isEmpty else {
                // 404 là thật sự không có ảnh; lỗi khác thì thử lại (sau 1, 3, 8 giây)
                let delays: [Double] = [1, 3, 8]
                if attempt < delays.count && status != 404 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + delays[attempt]) { self.fetch(url, attempt: attempt + 1) }
                } else {
                    self.finish(url, nil)
                }
                return
            }
            self.decodeQueue.async {
                self.decodeGate.wait()
                let img = ImageLoader.decode(data)
                self.decodeGate.signal()
                if let img = img {
                    let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                    self.cache.setObject(img, forKey: url as NSURL, cost: cost)
                }
                self.finish(url, img)
            }
        }.resume()
    }

    @objc private func clearMemory() {
        cache.removeAllObjects()
    }

    private func finish(_ url: URL, _ img: UIImage?) {
        lock.lock()
        let list = waiting.removeValue(forKey: url) ?? []
        lock.unlock()
        DispatchQueue.main.async { list.forEach { $0(img) } }
    }

    /// Giải mã sẵn (và thu nhỏ ảnh quá lớn) để lúc hiện lên không phải giải mã trên luồng chính.
    private static func decode(_ data: Data) -> UIImage? {
        guard let src = UIImage(data: data)?.cgImage else { return nil }
        let maxSide: CGFloat = 1280
        var w = CGFloat(src.width), h = CGFloat(src.height)
        if max(w, h) > maxSide {
            let k = maxSide / max(w, h)
            w = (w * k).rounded()
            h = (h * k).rounded()
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return UIImage(cgImage: src) }
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return UIImage(cgImage: src) }
        return UIImage(cgImage: out)
    }
}

extension UIImageView {
    private static var key = 0
    private var wanted: URL? {
        get { return objc_getAssociatedObject(self, &UIImageView.key) as? URL }
        set { objc_setAssociatedObject(self, &UIImageView.key, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Tải ảnh; nếu lỗi thì thử `fallback`.
    func setRemote(_ url: URL?, fallback: URL? = nil, done: ((Bool) -> Void)? = nil) {
        // đang hiện đúng ảnh này rồi (ví dụ cập nhật lại ô): không xoá rồi vẽ lại
        if url != nil, wanted == url, image != nil {
            done?(true)
            return
        }
        wanted = url
        image = nil
        ImageLoader.shared.load(url) { [weak self] img in
            guard let self = self, self.wanted == url else { return }
            if img == nil, let f = fallback {
                self.setRemote(f, done: done)
                return
            }
            self.image = img
            done?(img != nil)
        }
    }
}

/// Biểu tượng vẽ bằng code (iOS 12 chưa có SF Symbols).
enum Icons {
    private static func draw(_ size: CGFloat = 26, _ body: (CGContext) -> Void) -> UIImage {
        let r = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return r.image { ctx in
            UIColor.black.setStroke()
            UIColor.black.setFill()
            ctx.cgContext.setLineWidth(2)
            ctx.cgContext.setLineCap(.round)
            ctx.cgContext.setLineJoin(.round)
            body(ctx.cgContext)
        }.withRenderingMode(.alwaysTemplate)
    }

    static func home() -> UIImage {
        return draw { c in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 4, y: 12)); p.addLine(to: CGPoint(x: 13, y: 4)); p.addLine(to: CGPoint(x: 22, y: 12))
            p.move(to: CGPoint(x: 7, y: 10)); p.addLine(to: CGPoint(x: 7, y: 22)); p.addLine(to: CGPoint(x: 19, y: 22)); p.addLine(to: CGPoint(x: 19, y: 10))
            p.move(to: CGPoint(x: 11, y: 22)); p.addLine(to: CGPoint(x: 11, y: 16)); p.addLine(to: CGPoint(x: 15, y: 16)); p.addLine(to: CGPoint(x: 15, y: 22))
            p.lineWidth = 2; p.lineJoinStyle = .round; p.lineCapStyle = .round; p.stroke()
        }
    }

    static func search() -> UIImage {
        return draw { _ in
            let p = UIBezierPath(ovalIn: CGRect(x: 4, y: 4, width: 13, height: 13))
            p.move(to: CGPoint(x: 15.5, y: 15.5)); p.addLine(to: CGPoint(x: 22, y: 22))
            p.lineWidth = 2.2; p.lineCapStyle = .round; p.stroke()
        }
    }

    static func people() -> UIImage {
        return draw { _ in
            let p = UIBezierPath(roundedRect: CGRect(x: 3, y: 6, width: 20, height: 14), cornerRadius: 3)
            p.lineWidth = 2; p.stroke()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 11, y: 10)); t.addLine(to: CGPoint(x: 16, y: 13)); t.addLine(to: CGPoint(x: 11, y: 16)); t.close()
            t.fill()
            let l = UIBezierPath()
            l.move(to: CGPoint(x: 8, y: 23)); l.addLine(to: CGPoint(x: 18, y: 23))
            l.lineWidth = 2; l.lineCapStyle = .round; l.stroke()
        }
    }

    /// Mũ và kính (chế độ Ẩn danh).
    static func incognito() -> UIImage {
        return draw { c in
            let hat = UIBezierPath()
            hat.move(to: CGPoint(x: 3, y: 12)); hat.addLine(to: CGPoint(x: 23, y: 12))
            hat.lineWidth = 2; hat.stroke()
            let top = UIBezierPath()
            top.move(to: CGPoint(x: 7, y: 11)); top.addLine(to: CGPoint(x: 9, y: 4)); top.addLine(to: CGPoint(x: 13, y: 6))
            top.addLine(to: CGPoint(x: 17, y: 4)); top.addLine(to: CGPoint(x: 19, y: 11)); top.close()
            top.fill()
            let l = UIBezierPath(ovalIn: CGRect(x: 4.5, y: 15.5, width: 7, height: 6))
            let r = UIBezierPath(ovalIn: CGRect(x: 14.5, y: 15.5, width: 7, height: 6))
            for p in [l, r] { p.lineWidth = 2; p.stroke() }
            let b = UIBezierPath()
            b.move(to: CGPoint(x: 11.5, y: 18)); b.addLine(to: CGPoint(x: 14.5, y: 18))
            b.lineWidth = 2; b.stroke()
        }
    }

    static func library() -> UIImage {
        return draw { _ in
            let p = UIBezierPath(ovalIn: CGRect(x: 3.5, y: 3.5, width: 19, height: 19))
            p.move(to: CGPoint(x: 13, y: 8)); p.addLine(to: CGPoint(x: 13, y: 13)); p.addLine(to: CGPoint(x: 17, y: 15))
            p.lineWidth = 2; p.lineCapStyle = .round; p.stroke()
        }
    }

    static func more() -> UIImage {
        return draw(24) { c in
            for y in [6.0, 12.0, 18.0] as [CGFloat] {
                c.fillEllipse(in: CGRect(x: 10.25, y: y - 1.75, width: 3.5, height: 3.5))
            }
        }
    }

    static func person() -> UIImage {
        return draw(28) { _ in
            let o = UIBezierPath(ovalIn: CGRect(x: 2.5, y: 2.5, width: 23, height: 23))
            o.lineWidth = 1.8; o.stroke()
            let h = UIBezierPath(ovalIn: CGRect(x: 10, y: 7.5, width: 8, height: 8))
            h.lineWidth = 1.8; h.stroke()
            let b = UIBezierPath()
            b.move(to: CGPoint(x: 7, y: 22)); b.addQuadCurve(to: CGPoint(x: 21, y: 22), controlPoint: CGPoint(x: 14, y: 14))
            b.lineWidth = 1.8; b.lineCapStyle = .round; b.stroke()
        }
    }

    static func close() -> UIImage {
        return draw(24) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 6, y: 6)); p.addLine(to: CGPoint(x: 18, y: 18))
            p.move(to: CGPoint(x: 18, y: 6)); p.addLine(to: CGPoint(x: 6, y: 18))
            p.lineWidth = 2; p.lineCapStyle = .round; p.stroke()
        }
    }

    static func gear() -> UIImage {
        return draw(26) { c in
            let center = CGPoint(x: 13, y: 13)
            for k in 0..<8 {
                let a = CGFloat(k) * .pi / 4
                let p = UIBezierPath()
                p.move(to: CGPoint(x: center.x + cos(a) * 7, y: center.y + sin(a) * 7))
                p.addLine(to: CGPoint(x: center.x + cos(a) * 10.5, y: center.y + sin(a) * 10.5))
                p.lineWidth = 3; p.lineCapStyle = .round; p.stroke()
            }
            let o = UIBezierPath(ovalIn: CGRect(x: 6, y: 6, width: 14, height: 14))
            o.lineWidth = 2; o.stroke()
            let i = UIBezierPath(ovalIn: CGRect(x: 10.5, y: 10.5, width: 5, height: 5))
            i.lineWidth = 2; i.stroke()
        }
    }

    /// Dấu logo: hình chữ nhật đỏ bo góc với tam giác trắng (giữ nguyên màu).
    static func logoMark() -> UIImage {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 26, height: 18))
        return r.image { _ in
            UIColor(hex: 0xff0033).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 26, height: 18), cornerRadius: 5).fill()
            UIColor.white.setFill()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 10.5, y: 5)); t.addLine(to: CGPoint(x: 17, y: 9)); t.addLine(to: CGPoint(x: 10.5, y: 13)); t.close()
            t.fill()
        }
    }

    static func play() -> UIImage {
        return draw(36) { _ in
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 11, y: 7)); t.addLine(to: CGPoint(x: 29, y: 18)); t.addLine(to: CGPoint(x: 11, y: 29)); t.close()
            t.fill()
        }
    }

    static func pause() -> UIImage {
        return draw(36) { _ in
            UIBezierPath(roundedRect: CGRect(x: 9, y: 7, width: 6, height: 22), cornerRadius: 1.5).fill()
            UIBezierPath(roundedRect: CGRect(x: 21, y: 7, width: 6, height: 22), cornerRadius: 1.5).fill()
        }
    }

    static func next() -> UIImage {
        return draw(30) { _ in
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 6, y: 7)); t.addLine(to: CGPoint(x: 20, y: 15)); t.addLine(to: CGPoint(x: 6, y: 23)); t.close()
            t.fill()
            UIBezierPath(rect: CGRect(x: 21, y: 7, width: 3, height: 16)).fill()
        }
    }

    static func prev() -> UIImage {
        return draw(30) { _ in
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 24, y: 7)); t.addLine(to: CGPoint(x: 10, y: 15)); t.addLine(to: CGPoint(x: 24, y: 23)); t.close()
            t.fill()
            UIBezierPath(rect: CGRect(x: 6, y: 7, width: 3, height: 16)).fill()
        }
    }

    static func fullscreen() -> UIImage {
        return draw(26) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 4, y: 10)); p.addLine(to: CGPoint(x: 4, y: 4)); p.addLine(to: CGPoint(x: 10, y: 4))
            p.move(to: CGPoint(x: 16, y: 4)); p.addLine(to: CGPoint(x: 22, y: 4)); p.addLine(to: CGPoint(x: 22, y: 10))
            p.move(to: CGPoint(x: 22, y: 16)); p.addLine(to: CGPoint(x: 22, y: 22)); p.addLine(to: CGPoint(x: 16, y: 22))
            p.move(to: CGPoint(x: 10, y: 22)); p.addLine(to: CGPoint(x: 4, y: 22)); p.addLine(to: CGPoint(x: 4, y: 16))
            p.lineWidth = 2.4; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func exitFullscreen() -> UIImage {
        return draw(26) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 4, y: 10)); p.addLine(to: CGPoint(x: 10, y: 10)); p.addLine(to: CGPoint(x: 10, y: 4))
            p.move(to: CGPoint(x: 16, y: 4)); p.addLine(to: CGPoint(x: 16, y: 10)); p.addLine(to: CGPoint(x: 22, y: 10))
            p.move(to: CGPoint(x: 22, y: 16)); p.addLine(to: CGPoint(x: 16, y: 16)); p.addLine(to: CGPoint(x: 16, y: 22))
            p.move(to: CGPoint(x: 10, y: 22)); p.addLine(to: CGPoint(x: 10, y: 16)); p.addLine(to: CGPoint(x: 4, y: 16))
            p.lineWidth = 2.4; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func cc() -> UIImage {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 26, height: 26))
        return r.image { _ in
            UIColor.black.setStroke()
            let box = UIBezierPath(roundedRect: CGRect(x: 2.5, y: 5.5, width: 21, height: 15), cornerRadius: 3)
            box.lineWidth = 2; box.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 9, weight: .heavy), .foregroundColor: UIColor.black]
            let s = NSAttributedString(string: "CC", attributes: attrs)
            let sz = s.size()
            s.draw(at: CGPoint(x: 13 - sz.width / 2, y: 13 - sz.height / 2))
        }.withRenderingMode(.alwaysTemplate)
    }

    static func chevronDown() -> UIImage {
        return draw(28) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 6, y: 10)); p.addLine(to: CGPoint(x: 14, y: 18)); p.addLine(to: CGPoint(x: 22, y: 10))
            p.lineWidth = 2.6; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    private static func thumbPath(down: Bool) -> UIBezierPath {
        let p = UIBezierPath()
        // ngón cái hướng lên; lật dọc cho "không thích"
        p.move(to: CGPoint(x: 9, y: 12)); p.addLine(to: CGPoint(x: 13, y: 4))
        p.addQuadCurve(to: CGPoint(x: 16, y: 7), controlPoint: CGPoint(x: 16.5, y: 4))
        p.addLine(to: CGPoint(x: 15, y: 11)); p.addLine(to: CGPoint(x: 21, y: 11))
        p.addQuadCurve(to: CGPoint(x: 22.5, y: 13.5), controlPoint: CGPoint(x: 23, y: 11.5))
        p.addLine(to: CGPoint(x: 20.5, y: 21)); p.addQuadCurve(to: CGPoint(x: 18.5, y: 22.5), controlPoint: CGPoint(x: 20, y: 22.5))
        p.addLine(to: CGPoint(x: 9, y: 22.5)); p.close()
        p.append(UIBezierPath(rect: CGRect(x: 3.5, y: 12, width: 5.5, height: 10.5)))
        if down {
            p.apply(CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: 26)))
        }
        return p
    }

    static func thumbUp(filled: Bool) -> UIImage {
        return draw(26) { _ in
            let p = thumbPath(down: false)
            p.lineWidth = 1.8; p.lineJoinStyle = .round
            if filled { p.fill() } else { p.stroke() }
        }
    }

    static func thumbDown(filled: Bool) -> UIImage {
        return draw(26) { _ in
            let p = thumbPath(down: true)
            p.lineWidth = 1.8; p.lineJoinStyle = .round
            if filled { p.fill() } else { p.stroke() }
        }
    }

    static func comment() -> UIImage {
        return draw(26) { _ in
            let p = UIBezierPath(roundedRect: CGRect(x: 3, y: 4, width: 20, height: 14), cornerRadius: 3)
            p.lineWidth = 1.8; p.stroke()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 8, y: 18)); t.addLine(to: CGPoint(x: 8, y: 23)); t.addLine(to: CGPoint(x: 13, y: 18))
            t.lineWidth = 1.8; t.lineJoinStyle = .round; t.stroke()
            for y in [9.0, 13.0] as [CGFloat] {
                let l = UIBezierPath(); l.move(to: CGPoint(x: 8, y: y)); l.addLine(to: CGPoint(x: 18, y: y))
                l.lineWidth = 1.6; l.lineCapStyle = .round; l.stroke()
            }
        }
    }

    static func bookmark(filled: Bool) -> UIImage {
        return draw(26) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 6.5, y: 3.5)); p.addLine(to: CGPoint(x: 19.5, y: 3.5)); p.addLine(to: CGPoint(x: 19.5, y: 22.5))
            p.addLine(to: CGPoint(x: 13, y: 17.5)); p.addLine(to: CGPoint(x: 6.5, y: 22.5)); p.close()
            p.lineWidth = 1.8; p.lineJoinStyle = .round
            if filled { p.fill() } else { p.stroke() }
        }
    }

    static func share() -> UIImage {
        return draw(26) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 15, y: 4)); p.addLine(to: CGPoint(x: 23, y: 11.5)); p.addLine(to: CGPoint(x: 15, y: 19))
            p.addLine(to: CGPoint(x: 15, y: 15)); p.addQuadCurve(to: CGPoint(x: 3, y: 22), controlPoint: CGPoint(x: 6, y: 14))
            p.addQuadCurve(to: CGPoint(x: 15, y: 8), controlPoint: CGPoint(x: 5, y: 8)); p.close()
            p.lineWidth = 1.8; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func moreH() -> UIImage {
        return draw(26) { c in
            for x in [6.0, 13.0, 20.0] as [CGFloat] {
                c.fillEllipse(in: CGRect(x: x - 2, y: 11, width: 4, height: 4))
            }
        }
    }

    static func pip() -> UIImage {
        return draw(26) { _ in
            let outer = UIBezierPath(roundedRect: CGRect(x: 3, y: 5, width: 20, height: 16), cornerRadius: 2.5)
            outer.lineWidth = 1.8; outer.stroke()
            UIBezierPath(roundedRect: CGRect(x: 12, y: 12, width: 8.5, height: 6.5), cornerRadius: 1.5).fill()
        }
    }

    static func send() -> UIImage {
        return draw(24) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 3, y: 4)); p.addLine(to: CGPoint(x: 21, y: 12))
            p.addLine(to: CGPoint(x: 3, y: 20)); p.addLine(to: CGPoint(x: 7, y: 12)); p.close()
            p.fill()
        }
    }

    static func expandPlayer() -> UIImage {
        return draw(24) { _ in
            let outer = UIBezierPath(roundedRect: CGRect(x: 3, y: 4.5, width: 18, height: 15), cornerRadius: 2.5)
            outer.lineWidth = 1.8; outer.stroke()
            UIBezierPath(roundedRect: CGRect(x: 6, y: 7.5, width: 6, height: 4.5), cornerRadius: 1).fill()
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: 13.5, y: 12.5)); arrow.addLine(to: CGPoint(x: 18, y: 16.5))
            arrow.move(to: CGPoint(x: 14.5, y: 16.5)); arrow.addLine(to: CGPoint(x: 18, y: 16.5))
            arrow.addLine(to: CGPoint(x: 18, y: 13))
            arrow.lineWidth = 1.8; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round; arrow.stroke()
        }
    }
}
