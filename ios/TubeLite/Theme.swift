import UIKit

/// Màu giao diện. Sáng/tối và màu nhấn đổi trong Cài đặt.
enum Theme {
    static let accents: [(name: String, hex: UInt32)] = [
        ("Đỏ cam", 0xff5c4a), ("Đỏ", 0xff0033), ("Xanh dương", 0x3ea6ff), ("Xanh lá", 0x2ba640),
        ("Xanh ngọc", 0x00bfa5), ("Vàng cam", 0xffa000), ("Tím", 0xab47bc), ("Hồng", 0xf0307e),
    ]

    static var dark: Bool { return Library.shared.theme != "light" }
    // giống YouTube: nền và thanh cùng màu (#0f0f0f / trắng), chip #272727 / #f2f2f2
    static var bg: UIColor { return dark ? UIColor(white: 0.06, alpha: 1) : UIColor(white: 1, alpha: 1) }
    static var bar: UIColor { return bg }
    static var card: UIColor { return dark ? UIColor(white: 0.153, alpha: 1) : UIColor(white: 0.949, alpha: 1) }
    static var line: UIColor { return dark ? UIColor(white: 0.2, alpha: 1) : UIColor(white: 0.84, alpha: 1) }
    static var text: UIColor { return dark ? UIColor(white: 0.95, alpha: 1) : UIColor(white: 0.07, alpha: 1) }
    static var sub: UIColor { return dark ? UIColor(white: 0.62, alpha: 1) : UIColor(white: 0.4, alpha: 1) }
    static var accent: UIColor {
        let i = max(0, min(accents.count - 1, Library.shared.accent))
        return UIColor(hex: accents[i].hex)
    }

    static func applyAppearance() {
        let nb = UINavigationBar.appearance()
        nb.barStyle = dark ? .black : .default
        nb.isTranslucent = false
        nb.barTintColor = bar
        nb.tintColor = accent
        nb.titleTextAttributes = [.foregroundColor: text, .font: UIFont.systemFont(ofSize: 18, weight: .bold)]
        // bỏ đường kẻ dưới thanh như YouTube
        nb.setBackgroundImage(solid(bar), for: .default)
        nb.shadowImage = UIImage()
        nb.largeTitleTextAttributes = [.foregroundColor: text]
        let tb = UITabBar.appearance()
        tb.barStyle = dark ? .black : .default
        tb.barTintColor = bar
        tb.tintColor = text
        tb.unselectedItemTintColor = sub
        tb.isTranslucent = false
        UITableView.appearance().backgroundColor = bg
        UITableViewCell.appearance().backgroundColor = card
        UISearchBar.appearance().barStyle = dark ? .black : .default
        UISegmentedControl.appearance().tintColor = accent
        UISwitch.appearance().onTintColor = accent
        UIApplication.shared.statusBarStyle = dark ? .lightContent : .default
    }

    static func solid(_ c: UIColor) -> UIImage {
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { ctx in
            c.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    convenience init?(css: String?) {
        guard let s = css, s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// Thanh chọn dạng "chip" cuộn ngang.
final class ChipBar: UIScrollView {
    private var buttons: [UIButton] = []
    var onChange: ((Int) -> Void)?
    private(set) var selected = 0

    init(titles: [String], selected: Int = 0) {
        super.init(frame: .zero)
        self.selected = selected
        showsHorizontalScrollIndicator = false
        backgroundColor = Theme.bg
        for (i, t) in titles.enumerated() {
            let b = UIButton(type: .custom)
            b.setTitle(t, for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
            b.layer.cornerRadius = 8
            b.tag = i
            b.addTarget(self, action: #selector(tap(_:)), for: .touchUpInside)
            addSubview(b)
            buttons.append(b)
        }
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ i: Int) {
        selected = i
        restyle()
    }

    private func restyle() {
        for b in buttons {
            let on = b.tag == selected
            b.backgroundColor = on ? Theme.text : Theme.card
            b.setTitleColor(on ? Theme.bg : Theme.text, for: .normal)
        }
    }

    @objc private func tap(_ b: UIButton) {
        guard b.tag != selected else { return }
        select(b.tag)
        onChange?(b.tag)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 20
        for b in buttons {
            b.sizeToFit()
            b.frame = CGRect(x: x, y: (bounds.height - 32) / 2, width: b.bounds.width, height: 32)
            x += b.bounds.width + 10
        }
        contentSize = CGSize(width: x + 8, height: bounds.height)
    }
}
