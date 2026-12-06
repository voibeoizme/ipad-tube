import UIKit

/// Thanh trên kiểu YouTube trên iPad: logo bên trái; tìm kiếm và ảnh tài khoản bên phải.
/// Bấm ảnh tài khoản: chưa đăng nhập thì mở màn hình đăng nhập, rồi thì mở trang tài khoản.
enum Chrome {
    static func install(_ vc: UIViewController, logo: Bool = true, extra: [UIBarButtonItem] = []) {
        if logo {
            vc.navigationItem.leftBarButtonItem = UIBarButtonItem(customView: LogoView())
            vc.navigationItem.title = nil
        }
        let avatar = AvatarButton()
        avatar.owner = vc
        let search = ToolButton(image: Icons.search()) { [weak vc] in
            vc?.navigationController?.pushViewController(SearchController(), animated: true)
        }
        vc.navigationItem.rightBarButtonItems = [UIBarButtonItem(customView: avatar), UIBarButtonItem(customView: search)] + extra
    }
}

/// Logo: nút phát đỏ bo góc + chữ "TubeLite".
final class LogoView: UIView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 120, height: 30))
        let mark = UIImageView(image: Icons.logoMark())
        mark.frame = CGRect(x: 0, y: 6, width: 26, height: 18)
        let l = UILabel()
        l.text = "TubeLite"
        l.font = UIFont.systemFont(ofSize: 19, weight: .heavy)
        l.textColor = Theme.text
        l.sizeToFit()
        l.frame.origin = CGPoint(x: 31, y: (30 - l.bounds.height) / 2)
        addSubview(mark)
        addSubview(l)
        frame.size.width = l.frame.maxX
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: frame.width).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Nút biểu tượng tròn trên thanh trên.
final class ToolButton: UIButton {
    private let action: () -> Void

    init(image: UIImage, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        setImage(image, for: .normal)
        tintColor = Theme.text
        addTarget(self, action: #selector(tap), for: .touchUpInside)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 40).isActive = true
        heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tap() { action() }
}

/// Ảnh tài khoản tròn ở góc phải (chưa đăng nhập: biểu tượng người).
final class AvatarButton: UIButton {
    weak var owner: UIViewController?
    private let img = UIImageView()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 40).isActive = true
        heightAnchor.constraint(equalToConstant: 40).isActive = true
        img.frame = CGRect(x: 6, y: 6, width: 28, height: 28)
        img.layer.cornerRadius = 14
        img.clipsToBounds = true
        img.contentMode = .scaleAspectFill
        img.isUserInteractionEnabled = false
        addSubview(img)
        addTarget(self, action: #selector(tap), for: .touchUpInside)
        refresh()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .accountChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func refresh() {
        let acc = Account.shared
        if acc.incognito {
            img.backgroundColor = UIColor(white: 0.25, alpha: 1)
            img.image = Icons.incognito()
            img.tintColor = .white
            accessibilityLabel = "Ẩn danh"
        } else if acc.signedIn {
            img.tintColor = nil
            img.backgroundColor = VideoCell.color(for: acc.name ?? "")
            img.image = nil
            if let a = acc.avatar, !a.isEmpty { img.setRemote(Core.shared.imageURL(a)) }
            accessibilityLabel = "Tài khoản"
        } else {
            img.backgroundColor = .clear
            img.image = Icons.person()
            img.tintColor = Theme.text
            accessibilityLabel = "Đăng nhập"
        }
    }

    @objc private func tap() {
        Account.open(from: owner?.navigationController)
    }
}

