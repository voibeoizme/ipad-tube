import UIKit

/// Tải ảnh (qua proxy nội bộ) và giữ trong bộ nhớ.
final class ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private let session: URLSession

    init() {
        cache.countLimit = 400
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 120 << 20, diskPath: "thumbs")
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: cfg)
    }

    func load(_ url: URL?, done: @escaping (UIImage?) -> Void) {
        guard let url = url else { done(nil); return }
        if let img = cache.object(forKey: url as NSURL) { done(img); return }
        session.dataTask(with: url) { [weak self] data, _, _ in
            var img: UIImage?
            if let data = data { img = UIImage(data: data) }
            if let img = img { self?.cache.setObject(img, forKey: url as NSURL) }
            DispatchQueue.main.async { done(img) }
        }.resume()
    }
}

extension UIImageView {
    private static var key = 0
    private var wanted: URL? {
        get { return objc_getAssociatedObject(self, &UIImageView.key) as? URL }
        set { objc_setAssociatedObject(self, &UIImageView.key, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Tải ảnh; nếu lỗi thì thử `fallback`.
    func setRemote(_ url: URL?, fallback: URL? = nil) {
        wanted = url
        image = nil
        ImageLoader.shared.load(url) { [weak self] img in
            guard let self = self, self.wanted == url else { return }
            if img == nil, let f = fallback {
                self.setRemote(f)
                return
            }
            self.image = img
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

    static func shorts() -> UIImage {
        return draw { _ in
            let p = UIBezierPath(roundedRect: CGRect(x: 7, y: 2.5, width: 12, height: 21), cornerRadius: 3)
            p.lineWidth = 2; p.stroke()
            let t = UIBezierPath()
            t.move(to: CGPoint(x: 11, y: 9)); t.addLine(to: CGPoint(x: 16, y: 13)); t.addLine(to: CGPoint(x: 11, y: 17)); t.close()
            t.fill()
        }
    }

    static func library() -> UIImage {
        return draw { _ in
            let p = UIBezierPath(ovalIn: CGRect(x: 3.5, y: 3.5, width: 19, height: 19))
            p.move(to: CGPoint(x: 13, y: 8)); p.addLine(to: CGPoint(x: 13, y: 13)); p.addLine(to: CGPoint(x: 17, y: 15))
            p.lineWidth = 2; p.lineCapStyle = .round; p.stroke()
        }
    }
}
