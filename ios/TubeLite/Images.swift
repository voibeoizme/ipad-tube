import UIKit
import ImageIO

/// Tải ảnh (qua proxy nội bộ) và giữ trong bộ nhớ.
/// - Ảnh kênh (/cavatar) đi đường riêng: lần đầu phải hỏi YouTube nên chậm,
///   không được chiếm chỗ của ảnh thu nhỏ.
/// - Khóa cache dùng thẳng URL để lưới video, Video liên quan, Phân cảnh và Toàn màn hình
///   dùng chung một bản ảnh trong RAM (tránh tải trùng).
/// - Dùng thế hệ (`gen`) cho mỗi yêu cầu đang chờ để không bao giờ để lại mục treo khi huỷ/thử lại.
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let avatarSession: URLSession

    private struct Pending {
        let gen: UInt64
        var task: URLSessionDataTask?
        var callbacks: [(id: UUID, priority: Float, cb: (UIImage?) -> Void)]
    }

    private var pending: [String: Pending] = [:]
    private var tokens: [UUID: String] = [:]
    private var nextGen: UInt64 = 0
    private let lock = NSLock()
    private let decodeQueue = DispatchQueue(label: "tube.decode", qos: .userInitiated, attributes: .concurrent)
    private let decodeGate = DispatchSemaphore(value: 2)

    init() {
        cache.countLimit = 220
        cache.totalCostLimit = 24 << 20
        let urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 150 << 20, diskPath: "thumbs")
        func make(_ conns: Int, reqTimeout: TimeInterval, resTimeout: TimeInterval) -> URLSession {
            let cfg = URLSessionConfiguration.default
            cfg.urlCache = urlCache
            cfg.requestCachePolicy = .useProtocolCachePolicy
            cfg.httpMaximumConnectionsPerHost = conns
            cfg.timeoutIntervalForRequest = reqTimeout
            cfg.timeoutIntervalForResource = resTimeout
            return URLSession(configuration: cfg)
        }
        session = make(6, reqTimeout: 20, resTimeout: 45)
        avatarSession = make(3, reqTimeout: 25, resTimeout: 50)
        NotificationCenter.default.addObserver(self, selector: #selector(clearMemory),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @discardableResult
    func load(_ url: URL?, maxPixel: Int = 640, priority: Float = URLSessionTask.highPriority, done: @escaping (UIImage?) -> Void) -> UUID? {
        guard let url = url else { done(nil); return nil }
        let key = url.absoluteString
        if let img = cache.object(forKey: key as NSString) { done(img); return nil }
        let tok = UUID()
        lock.lock()
        tokens[tok] = key
        if var p = pending[key] {
            p.callbacks.append((tok, priority, done))
            if let task = p.task, priority > task.priority {
                task.priority = priority
            }
            pending[key] = p
            lock.unlock()
            return tok
        }
        nextGen &+= 1
        let gen = nextGen
        pending[key] = Pending(gen: gen, task: nil, callbacks: [(tok, priority, done)])
        lock.unlock()
        fetch(url, key: key, maxPixel: maxPixel, priority: priority, gen: gen, attempt: 0)
        return tok
    }

    func cancel(_ token: UUID?) {
        guard let token = token else { return }
        lock.lock()
        guard let key = tokens.removeValue(forKey: token), var p = pending[key] else {
            lock.unlock()
            return
        }
        p.callbacks.removeAll { $0.id == token }
        if p.callbacks.isEmpty {
            let t = p.task
            pending.removeValue(forKey: key)
            lock.unlock()
            t?.cancel()
        } else {
            p.task?.priority = p.callbacks.map { $0.priority }.max() ?? URLSessionTask.defaultPriority
            pending[key] = p
            lock.unlock()
        }
    }

    private func fetch(_ url: URL, key: String, maxPixel: Int, priority: Float, gen: UInt64, attempt: Int) {
        lock.lock()
        let active = pending[key]?.gen == gen
        let curPriority = pending[key]?.callbacks.map { $0.priority }.max() ?? priority
        lock.unlock()
        guard active else { return }

        let s = url.path.hasPrefix("/cavatar") ? avatarSession : session
        let task = s.dataTask(with: url) { [weak self] data, resp, err in
            guard let self = self else { return }
            let delays: [Double] = [0.8, 2.0, 5.0]
            if (err as NSError?)?.code == NSURLErrorCancelled {
                self.lock.lock()
                let stillActive = self.pending[key]?.gen == gen
                self.lock.unlock()
                if stillActive {
                    if attempt < delays.count {
                        DispatchQueue.global().asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
                            self?.fetch(url, key: key, maxPixel: maxPixel, priority: curPriority, gen: gen, attempt: attempt + 1)
                        }
                    } else {
                        self.finish(key, gen: gen, nil)
                    }
                }
                return
            }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data, status == 200 || (status == 0 && !data.isEmpty) else {
                // 404 là thật sự không có ảnh; lỗi khác thì thử lại nếu vẫn còn người đợi
                if attempt < delays.count && status != 404 {
                    self.lock.lock()
                    let stillActive = self.pending[key]?.gen == gen
                    self.lock.unlock()
                    if stillActive {
                        DispatchQueue.global().asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
                            self?.fetch(url, key: key, maxPixel: maxPixel, priority: curPriority, gen: gen, attempt: attempt + 1)
                        }
                    }
                } else {
                    self.finish(key, gen: gen, nil)
                }
                return
            }
            self.decodeQueue.async {
                self.lock.lock()
                let stillActive = self.pending[key]?.gen == gen
                self.lock.unlock()
                guard stillActive else { return }

                self.decodeGate.wait()
                let img = ImageLoader.decode(data, maxPixel: maxPixel)
                self.decodeGate.signal()
                if let img = img {
                    let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? Int(img.size.width * img.size.height * 4)
                    self.cache.setObject(img, forKey: key as NSString, cost: cost)
                }
                self.finish(key, gen: gen, img)
            }
        }
        task.priority = curPriority

        lock.lock()
        if var p = pending[key], p.gen == gen {
            p.task = task
            pending[key] = p
            lock.unlock()
            task.resume()
        } else {
            lock.unlock()
            task.cancel()
        }
    }

    @objc private func clearMemory() {
        cache.removeAllObjects()
    }

    private func finish(_ key: String, gen: UInt64, _ img: UIImage?) {
        lock.lock()
        guard let cur = pending[key], cur.gen == gen else {
            lock.unlock()
            return
        }
        let p = pending.removeValue(forKey: key)
        if let list = p?.callbacks {
            for item in list { tokens.removeValue(forKey: item.id) }
        }
        lock.unlock()
        guard let list = p?.callbacks, !list.isEmpty else { return }
        DispatchQueue.main.async { list.forEach { $0.cb(img) } }
    }

    /// Giải mã và hạ cỡ trực tiếp bằng ImageIO (không giữ ảnh gốc lớn trong RAM).
    private static func decode(_ data: Data, maxPixel: Int) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else {
            return UIImage(data: data)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return UIImage(cgImage: cg)
        }
        return UIImage(data: data)
    }
}

extension UIImageView {
    private static var key = 0
    private static var tokenKey = 0
    private var wanted: URL? {
        get { return objc_getAssociatedObject(self, &UIImageView.key) as? URL }
        set { objc_setAssociatedObject(self, &UIImageView.key, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
    private var loadToken: UUID? {
        get { return objc_getAssociatedObject(self, &UIImageView.tokenKey) as? UUID }
        set { objc_setAssociatedObject(self, &UIImageView.tokenKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    var isLoadingRemote: Bool { return loadToken != nil }

    func cancelRemote() {
        ImageLoader.shared.cancel(loadToken)
        loadToken = nil
        wanted = nil
    }

    /// Tải ảnh; nếu lỗi thì thử `fallback`.
    func setRemote(_ url: URL?, fallback: URL? = nil, maxPixel: Int = 640, done: ((Bool) -> Void)? = nil) {
        if let url = url, wanted == url {
            if image != nil {
                done?(true)
                return
            }
            if loadToken != nil {
                if done == nil { return }
                let oldTok = loadToken
                loadToken = ImageLoader.shared.load(url, maxPixel: maxPixel, priority: URLSessionTask.highPriority) { [weak self] img in
                    guard let self = self, self.wanted == url else { return }
                    self.loadToken = nil
                    if img == nil, let f = fallback {
                        self.setRemote(f, maxPixel: maxPixel, done: done)
                        return
                    }
                    self.image = img
                    done?(img != nil)
                }
                ImageLoader.shared.cancel(oldTok)
                return
            }
        }
        ImageLoader.shared.cancel(loadToken)
        loadToken = nil
        wanted = url
        image = nil
        loadToken = ImageLoader.shared.load(url, maxPixel: maxPixel, priority: URLSessionTask.highPriority) { [weak self] img in
            guard let self = self, self.wanted == url else { return }
            self.loadToken = nil
            if img == nil, let f = fallback {
                self.setRemote(f, maxPixel: maxPixel, done: done)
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

    static func history() -> UIImage {
        return draw(22) { _ in
            let c = CGPoint(x: 11.5, y: 11)
            let arc = UIBezierPath(arcCenter: c, radius: 7.5, startAngle: -.pi * 0.8, endAngle: .pi * 1.0, clockwise: true)
            arc.lineWidth = 1.8; arc.lineCapStyle = .round; arc.stroke()
            let arr = UIBezierPath()
            arr.move(to: CGPoint(x: 3.5, y: 5.5)); arr.addLine(to: CGPoint(x: 4.2, y: 9.2)); arr.addLine(to: CGPoint(x: 7.8, y: 8.6))
            arr.lineWidth = 1.8; arr.lineCapStyle = .round; arr.lineJoinStyle = .round; arr.stroke()
            let hand = UIBezierPath()
            hand.move(to: CGPoint(x: 11.5, y: 7)); hand.addLine(to: CGPoint(x: 11.5, y: 11.3)); hand.addLine(to: CGPoint(x: 14.5, y: 13))
            hand.lineWidth = 1.8; hand.lineCapStyle = .round; hand.lineJoinStyle = .round; hand.stroke()
        }
    }

    static func arrowUpLeft() -> UIImage {
        return draw(20) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 15, y: 15)); p.addLine(to: CGPoint(x: 5, y: 5))
            p.move(to: CGPoint(x: 12, y: 5)); p.addLine(to: CGPoint(x: 5, y: 5)); p.addLine(to: CGPoint(x: 5, y: 12))
            p.lineWidth = 1.8; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func sliders() -> UIImage {
        return draw(22) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 3, y: 7)); p.addLine(to: CGPoint(x: 11, y: 7))
            p.move(to: CGPoint(x: 15, y: 7)); p.addLine(to: CGPoint(x: 19, y: 7))
            p.move(to: CGPoint(x: 3, y: 15)); p.addLine(to: CGPoint(x: 7, y: 15))
            p.move(to: CGPoint(x: 11, y: 15)); p.addLine(to: CGPoint(x: 19, y: 15))
            p.lineWidth = 1.8; p.lineCapStyle = .round; p.stroke()
            let c1 = UIBezierPath(ovalIn: CGRect(x: 11, y: 5, width: 4, height: 4))
            let c2 = UIBezierPath(ovalIn: CGRect(x: 7, y: 13, width: 4, height: 4))
            c1.lineWidth = 1.8; c1.stroke()
            c2.lineWidth = 1.8; c2.stroke()
        }
    }

    static func speed() -> UIImage {
        return draw(22) { _ in
            let c = CGPoint(x: 11, y: 11)
            let right = UIBezierPath(arcCenter: c, radius: 8, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
            right.lineWidth = 1.8; right.lineCapStyle = .round; right.stroke()
            for a in [-0.75 * Double.pi, -0.5 * Double.pi, -0.25 * Double.pi] {
                let sa = CGFloat(.pi + a - 0.14), ea = CGFloat(.pi + a + 0.14)
                let seg = UIBezierPath(arcCenter: c, radius: 8, startAngle: sa, endAngle: ea, clockwise: true)
                seg.lineWidth = 1.8; seg.lineCapStyle = .round; seg.stroke()
            }
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: 9, y: 7.5)); tri.addLine(to: CGPoint(x: 15, y: 11)); tri.addLine(to: CGPoint(x: 9, y: 14.5)); tri.close()
            tri.fill()
        }
    }

    static func audioTrack() -> UIImage {
        return draw(22) { _ in
            let head = UIBezierPath(ovalIn: CGRect(x: 4.5, y: 4.5, width: 5.5, height: 5.5))
            head.lineWidth = 1.8; head.stroke()
            let sh = UIBezierPath()
            sh.move(to: CGPoint(x: 3, y: 18)); sh.addQuadCurve(to: CGPoint(x: 11.5, y: 18), controlPoint: CGPoint(x: 7.25, y: 11.5))
            sh.lineWidth = 1.8; sh.lineCapStyle = .round; sh.stroke()
            for r: CGFloat in [4.5, 8.0] {
                let w = UIBezierPath(arcCenter: CGPoint(x: 11.5, y: 10), radius: r, startAngle: -.pi / 4, endAngle: .pi / 4, clockwise: true)
                w.lineWidth = 1.8; w.lineCapStyle = .round; w.stroke()
            }
        }
    }

    static func lock() -> UIImage {
        return draw(22) { _ in
            let box = UIBezierPath(roundedRect: CGRect(x: 4.5, y: 9.5, width: 13, height: 9.5), cornerRadius: 2.2)
            box.lineWidth = 1.8; box.stroke()
            let shackle = UIBezierPath(arcCenter: CGPoint(x: 11, y: 8.5), radius: 3.5, startAngle: .pi, endAngle: 0, clockwise: true)
            shackle.lineWidth = 1.8; shackle.stroke()
            UIBezierPath(ovalIn: CGRect(x: 10, y: 13, width: 2, height: 2.6)).fill()
        }
    }

    static func headphones() -> UIImage {
        return draw(22) { _ in
            let arc = UIBezierPath(arcCenter: CGPoint(x: 11, y: 11.5), radius: 7, startAngle: .pi, endAngle: 0, clockwise: true)
            arc.lineWidth = 1.8; arc.stroke()
            let l = UIBezierPath(roundedRect: CGRect(x: 3.5, y: 11.5, width: 3.5, height: 6.5), cornerRadius: 1.5)
            let r = UIBezierPath(roundedRect: CGRect(x: 15, y: 11.5, width: 3.5, height: 6.5), cornerRadius: 1.5)
            l.lineWidth = 1.8; l.stroke()
            r.lineWidth = 1.8; r.stroke()
        }
    }

    static func repeatIcon() -> UIImage {
        return draw(22) { _ in
            let top = UIBezierPath()
            top.move(to: CGPoint(x: 4, y: 10)); top.addLine(to: CGPoint(x: 4, y: 7)); top.addLine(to: CGPoint(x: 17.5, y: 7))
            top.move(to: CGPoint(x: 15, y: 4.5)); top.addLine(to: CGPoint(x: 18, y: 7)); top.addLine(to: CGPoint(x: 15, y: 9.5))
            top.lineWidth = 1.8; top.lineCapStyle = .round; top.lineJoinStyle = .round; top.stroke()
            let bot = UIBezierPath()
            bot.move(to: CGPoint(x: 18, y: 12)); bot.addLine(to: CGPoint(x: 18, y: 15)); bot.addLine(to: CGPoint(x: 4.5, y: 15))
            bot.move(to: CGPoint(x: 7, y: 12.5)); bot.addLine(to: CGPoint(x: 4, y: 15)); bot.addLine(to: CGPoint(x: 7, y: 17.5))
            bot.lineWidth = 1.8; bot.lineCapStyle = .round; bot.lineJoinStyle = .round; bot.stroke()
        }
    }

    static func chapters() -> UIImage {
        return draw(22) { c in
            for y in [6.5, 11.0, 15.5] as [CGFloat] {
                c.fillEllipse(in: CGRect(x: 3.5, y: y - 1.3, width: 2.6, height: 2.6))
                let l = UIBezierPath()
                l.move(to: CGPoint(x: 8.5, y: y)); l.addLine(to: CGPoint(x: 18.5, y: y))
                l.lineWidth = 1.8; l.lineCapStyle = .round; l.stroke()
            }
        }
    }

    static func download() -> UIImage {
        return draw(20) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 10, y: 3.5)); p.addLine(to: CGPoint(x: 10, y: 13.5))
            p.move(to: CGPoint(x: 6, y: 9.8)); p.addLine(to: CGPoint(x: 10, y: 13.8)); p.addLine(to: CGPoint(x: 14, y: 9.8))
            p.move(to: CGPoint(x: 4, y: 16.5)); p.addLine(to: CGPoint(x: 16, y: 16.5))
            p.lineWidth = 1.8; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func liveChat() -> UIImage {
        return draw(20) { c in
            let p = UIBezierPath(roundedRect: CGRect(x: 2.5, y: 3.5, width: 15, height: 11), cornerRadius: 2.5)
            p.lineWidth = 1.6; p.stroke()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 6.5, y: 14.5)); t.addLine(to: CGPoint(x: 6.5, y: 17.5)); t.addLine(to: CGPoint(x: 10, y: 14.5))
            t.lineWidth = 1.6; t.lineJoinStyle = .round; t.stroke()
            for x in [6.5, 10.0, 13.5] as [CGFloat] {
                c.fillEllipse(in: CGRect(x: x - 1, y: 8, width: 2, height: 2))
            }
        }
    }

    static func heart(filled: Bool) -> UIImage {
        return draw(16) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 8, y: 13.5))
            p.addCurve(to: CGPoint(x: 2, y: 6), controlPoint1: CGPoint(x: 4, y: 10.8), controlPoint2: CGPoint(x: 2, y: 8.5))
            p.addArc(withCenter: CGPoint(x: 5, y: 5.5), radius: 3, startAngle: .pi, endAngle: 0, clockwise: true)
            p.addArc(withCenter: CGPoint(x: 11, y: 5.5), radius: 3, startAngle: .pi, endAngle: 0, clockwise: true)
            p.addCurve(to: CGPoint(x: 8, y: 13.5), controlPoint1: CGPoint(x: 14, y: 8.5), controlPoint2: CGPoint(x: 12, y: 10.8))
            p.close()
            if filled { p.fill() } else { p.lineWidth = 1.5; p.stroke() }
        }
    }

    static func pin() -> UIImage {
        return draw(14) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 4.5, y: 2.5)); p.addLine(to: CGPoint(x: 9.5, y: 2.5))
            p.addLine(to: CGPoint(x: 8.5, y: 7)); p.addLine(to: CGPoint(x: 10.5, y: 8.8))
            p.addLine(to: CGPoint(x: 3.5, y: 8.8)); p.addLine(to: CGPoint(x: 5.5, y: 7)); p.close()
            p.move(to: CGPoint(x: 7, y: 8.8)); p.addLine(to: CGPoint(x: 7, y: 12.5))
            p.lineWidth = 1.4; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func check() -> UIImage {
        return draw(20) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 4, y: 10.5)); p.addLine(to: CGPoint(x: 8.5, y: 15)); p.addLine(to: CGPoint(x: 16.5, y: 6))
            p.lineWidth = 2.0; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }

    static func chevronRight() -> UIImage {
        return draw(18) { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 6.5, y: 4)); p.addLine(to: CGPoint(x: 12, y: 9)); p.addLine(to: CGPoint(x: 6.5, y: 14))
            p.lineWidth = 1.8; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
        }
    }
}
