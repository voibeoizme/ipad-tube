import UIKit

final class SettingsController: UITableViewController {
    private let qualities = [360, 480, 720, 1080]
    private let modes: [(String, String, String)] = [
        ("auto", "Tự động", "HLS của YouTube qua app, lỗi thì tự thử cách khác"),
        ("dash", "Ghép DASH", "App tự ghép hình + tiếng, chọn đúng chất lượng"),
        ("mp4", "MP4 liền", "Ổn định nhưng thường chỉ có 360p"),
        ("direct", "HLS trực tiếp", "iPad tự tải từ YouTube, không qua app"),
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Cài đặt"
        tableView.backgroundColor = Theme.bg
        tableView.separatorColor = Theme.line
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 4 }

    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? {
        return ["Chất lượng mặc định", "Cách phát", "Khác", "Thông tin"][s]
    }

    override func tableView(_ tv: UITableView, titleForFooterInSection s: Int) -> String? {
        switch s {
        case 0: return "iPad Air 1 xem 720p mượt; 1080p có thể giật với video 60 khung hình."
        case 1: return "Nếu video không phát hoặc hay dừng, hãy thử cách khác."
        default: return nil
        }
    }

    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        return [qualities.count, modes.count, 2, 1][s]
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        c.detailTextLabel?.textColor = Theme.sub
        c.tintColor = Theme.accent
        let lib = Library.shared
        switch ip.section {
        case 0:
            let q = qualities[ip.row]
            c.textLabel?.text = "\(q)p"
            c.accessoryType = lib.quality == q ? .checkmark : .none
        case 1:
            let m = modes[ip.row]
            c.textLabel?.text = m.1
            c.detailTextLabel?.text = m.2
            c.accessoryType = lib.mode == m.0 ? .checkmark : .none
        case 2:
            if ip.row == 0 {
                c.textLabel?.text = "Phát tiếp tiếng khi khoá màn hình"
                let sw = UISwitch()
                sw.isOn = lib.backgroundAudio
                sw.onTintColor = Theme.accent
                sw.addTarget(self, action: #selector(bgChanged(_:)), for: .valueChanged)
                c.accessoryView = sw
                c.selectionStyle = .none
            } else {
                c.textLabel?.text = "Xoá lịch sử xem"
                c.textLabel?.textColor = Theme.accent
            }
        default:
            let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            c.textLabel?.text = "Tube \(v)"
            c.detailTextLabel?.text = "Lõi Rust (rustypipe) · proxy cổng \(Core.shared.port)"
            c.selectionStyle = .none
        }
        return c
    }

    @objc private func bgChanged(_ s: UISwitch) { Library.shared.backgroundAudio = s.isOn }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        switch ip.section {
        case 0: Library.shared.quality = qualities[ip.row]
        case 1: Library.shared.mode = modes[ip.row].0
        case 2 where ip.row == 1:
            let a = UIAlertController(title: "Xoá toàn bộ lịch sử xem?", message: nil, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
            a.addAction(UIAlertAction(title: "Xoá", style: .destructive) { _ in Library.shared.clearHistory() })
            present(a, animated: true, completion: nil)
        default: break
        }
        tv.reloadData()
    }
}
