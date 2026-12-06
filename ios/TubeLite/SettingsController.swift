import UIKit
import MobileCoreServices

/// Cài đặt.
final class SettingsController: UITableViewController, UIDocumentPickerDelegate {
    private enum Row {
        case theme, accent
        case quality, mode, autoplay, audioOnly, speedPerChannel, backgroundAudio, normalize
        case sponsorBlock, dearrow, ryd
        case hideShorts, hideLive, hideWatched, hideMembers, blocked
        case importSubs, exportSubs, pauseHistory, clearHistory, clearSearches
        case about, credits, logs
    }

    private let sections: [(String, [Row], String?)] = [
        ("Giao diện", [.theme, .accent], nil),
        ("Phát video", [.quality, .mode, .autoplay, .audioOnly, .speedPerChannel, .backgroundAudio, .normalize],
         "Nếu video không phát hoặc hay dừng, hãy thử đổi “Cách phát”."),
        ("Bớt phiền", [.sponsorBlock, .dearrow, .ryd],
         "SponsorBlock bỏ qua đoạn quảng cáo trong video. DeArrow thay tiêu đề giật tít và ảnh bìa bằng bản do cộng đồng sửa."),
        ("Lọc nội dung", [.hideShorts, .hideLive, .hideWatched, .hideMembers, .blocked], nil),
        ("Dữ liệu", [.importSubs, .exportSubs, .pauseHistory, .clearHistory, .clearSearches],
         "Nhập danh sách kênh từ NewPipe, FreeTube, Google Takeout (subscriptions.csv) hoặc OPML."),
        ("Thông tin", [.about, .credits, .logs], "Khi video phát lỗi: mở “Nhật ký phát” rồi bấm nút chia sẻ để gửi cho người làm app."),
    ]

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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return sections.count }
    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? { return sections[s].0 }
    override func tableView(_ tv: UITableView, titleForFooterInSection s: Int) -> String? { return sections[s].2 }
    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return sections[s].1.count }

    private func toggle(_ c: UITableViewCell, _ on: Bool, _ action: Selector) {
        let sw = UISwitch()
        sw.isOn = on
        sw.onTintColor = Theme.accent
        sw.addTarget(self, action: action, for: .valueChanged)
        c.accessoryView = sw
        c.selectionStyle = .none
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .value1, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        c.textLabel?.numberOfLines = 0
        c.detailTextLabel?.textColor = Theme.sub
        c.tintColor = Theme.accent
        let lib = Library.shared
        switch sections[ip.section].1[ip.row] {
        case .theme:
            c.textLabel?.text = "Chủ đề"
            c.detailTextLabel?.text = lib.theme == "light" ? "Sáng" : "Tối"
            c.accessoryType = .disclosureIndicator
        case .accent:
            c.textLabel?.text = "Màu nhấn"
            c.detailTextLabel?.text = Theme.accents[max(0, min(Theme.accents.count - 1, lib.accent))].name
            c.detailTextLabel?.textColor = Theme.accent
            c.accessoryType = .disclosureIndicator
        case .quality:
            c.textLabel?.text = "Chất lượng mặc định"
            c.detailTextLabel?.text = "\(lib.quality)p"
            c.accessoryType = .disclosureIndicator
        case .mode:
            c.textLabel?.text = "Cách phát"
            c.detailTextLabel?.text = modes.first { $0.0 == lib.mode }?.1 ?? "Tự động"
            c.accessoryType = .disclosureIndicator
        case .autoplay:
            c.textLabel?.text = "Tự phát video tiếp theo"
            toggle(c, lib.autoplay, #selector(swAutoplay(_:)))
        case .audioOnly:
            c.textLabel?.text = "Mặc định chỉ nghe tiếng (tiết kiệm dữ liệu)"
            toggle(c, lib.audioOnly, #selector(swAudio(_:)))
        case .speedPerChannel:
            c.textLabel?.text = "Nhớ tốc độ phát theo từng kênh"
            toggle(c, lib.speedPerChannel, #selector(swSpeed(_:)))
        case .backgroundAudio:
            c.textLabel?.text = "Phát tiếp tiếng khi khoá màn hình"
            toggle(c, lib.backgroundAudio, #selector(swBg(_:)))
        case .normalize:
            c.textLabel?.text = "Chuẩn hoá âm lượng (như YouTube)"
            toggle(c, lib.normalizeVolume, #selector(swNormalize(_:)))
        case .sponsorBlock:
            c.textLabel?.text = "SponsorBlock"
            c.detailTextLabel?.text = lib.sbEnabled ? "Bật" : "Tắt"
            c.accessoryType = .disclosureIndicator
        case .dearrow:
            c.textLabel?.text = "DeArrow (tiêu đề và ảnh bìa)"
            toggle(c, lib.dearrow, #selector(swDearrow(_:)))
        case .ryd:
            c.textLabel?.text = "Hiện lượt không thích (Return YouTube Dislike)"
            toggle(c, lib.ryd, #selector(swRyd(_:)))
        case .hideShorts:
            c.textLabel?.text = "Ẩn Shorts khỏi danh sách"
            toggle(c, lib.hideShorts, #selector(swShorts(_:)))
        case .hideLive:
            c.textLabel?.text = "Ẩn video đang trực tiếp"
            toggle(c, lib.hideLive, #selector(swLive(_:)))
        case .hideWatched:
            c.textLabel?.text = "Ẩn video đã xem hết"
            toggle(c, lib.hideWatched, #selector(swWatched(_:)))
        case .hideMembers:
            c.textLabel?.text = "Ẩn video chỉ dành cho hội viên"
            toggle(c, lib.hideMembers, #selector(swMembers(_:)))
        case .blocked:
            c.textLabel?.text = "Kênh và từ khoá bị chặn"
            c.detailTextLabel?.text = "\(lib.blockedChannels.count + lib.blockedWords.count)"
            c.accessoryType = .disclosureIndicator
        case .importSubs:
            c.textLabel?.text = "Nhập danh sách kênh…"
            c.textLabel?.textColor = Theme.accent
        case .exportSubs:
            c.textLabel?.text = "Xuất danh sách kênh (\(lib.subs.count))…"
            c.textLabel?.textColor = Theme.accent
        case .pauseHistory:
            c.textLabel?.text = "Tạm dừng lưu lịch sử"
            toggle(c, lib.pauseHistory, #selector(swPause(_:)))
        case .clearHistory:
            c.textLabel?.text = "Xoá lịch sử xem"
            c.textLabel?.textColor = Theme.accent
        case .clearSearches:
            c.textLabel?.text = "Xoá lịch sử tìm kiếm"
            c.textLabel?.textColor = Theme.accent
        case .about:
            let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            c.textLabel?.text = "Tube \(v)"
            c.detailTextLabel?.text = "Lõi Rust · cổng \(Core.shared.port)"
            c.selectionStyle = .none
        case .credits:
            c.textLabel?.text = "Ghi công và giấy phép"
            c.accessoryType = .disclosureIndicator
        case .logs:
            c.textLabel?.text = "Nhật ký phát"
            c.accessoryType = .disclosureIndicator
        }
        return c
    }

    @objc private func swNormalize(_ s: UISwitch) {
        Library.shared.normalizeVolume = s.isOn
        NotificationCenter.default.post(name: .volumeSettingChanged, object: nil)
    }
    @objc private func swAutoplay(_ s: UISwitch) { Library.shared.autoplay = s.isOn }
    @objc private func swAudio(_ s: UISwitch) { Library.shared.audioOnly = s.isOn }
    @objc private func swSpeed(_ s: UISwitch) { Library.shared.speedPerChannel = s.isOn }
    @objc private func swBg(_ s: UISwitch) { Library.shared.backgroundAudio = s.isOn }
    @objc private func swDearrow(_ s: UISwitch) { Library.shared.dearrow = s.isOn }
    @objc private func swRyd(_ s: UISwitch) { Library.shared.ryd = s.isOn }
    @objc private func swShorts(_ s: UISwitch) { Library.shared.hideShorts = s.isOn }
    @objc private func swLive(_ s: UISwitch) { Library.shared.hideLive = s.isOn }
    @objc private func swWatched(_ s: UISwitch) { Library.shared.hideWatched = s.isOn }
    @objc private func swMembers(_ s: UISwitch) { Library.shared.hideMembers = s.isOn }
    @objc private func swPause(_ s: UISwitch) { Library.shared.pauseHistory = s.isOn }

    private func pick(_ title: String, _ options: [String], selected: Int, from ip: IndexPath, done: @escaping (Int) -> Void) {
        let a = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (i, o) in options.enumerated() {
            a.addAction(UIAlertAction(title: o + (i == selected ? " ✓" : ""), style: .default) { _ in done(i) })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        if let cell = tableView.cellForRow(at: ip) {
            a.popoverPresentationController?.sourceView = cell
            a.popoverPresentationController?.sourceRect = cell.bounds
        }
        present(a, animated: true, completion: nil)
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let lib = Library.shared
        switch sections[ip.section].1[ip.row] {
        case .theme:
            pick("Chủ đề", ["Tối", "Sáng"], selected: lib.theme == "light" ? 1 : 0, from: ip) { i in
                lib.theme = i == 1 ? "light" : "dark"
                self.rebuildUI()
            }
        case .accent:
            pick("Màu nhấn", Theme.accents.map { $0.name }, selected: lib.accent, from: ip) { i in
                lib.accent = i
                self.rebuildUI()
            }
        case .quality:
            let qs = [360, 480, 720, 1080]
            pick("Chất lượng mặc định", qs.map { "\($0)p" }, selected: qs.firstIndex(of: lib.quality) ?? 2, from: ip) { i in
                lib.quality = qs[i]
                tv.reloadData()
            }
        case .mode:
            pick("Cách phát", modes.map { "\($0.1) — \($0.2)" }, selected: modes.firstIndex { $0.0 == lib.mode } ?? 0, from: ip) { i in
                lib.mode = self.modes[i].0
                tv.reloadData()
            }
        case .sponsorBlock:
            navigationController?.pushViewController(SponsorBlockController(style: .grouped), animated: true)
        case .blocked:
            navigationController?.pushViewController(BlockedController(style: .grouped), animated: true)
        case .importSubs:
            let types = [kUTTypeJSON as String, kUTTypeXML as String, kUTTypeCommaSeparatedText as String,
                         kUTTypePlainText as String, kUTTypeData as String]
            let p = UIDocumentPickerViewController(documentTypes: types, in: .import)
            p.delegate = self
            present(p, animated: true, completion: nil)
        case .exportSubs:
            guard !lib.subs.isEmpty else { toast(self, "Chưa có kênh nào để xuất."); return }
            pick("Xuất theo định dạng", ["NewPipe / FreeTube (JSON)", "OPML", "Google Takeout (CSV)"], selected: -1, from: ip) { i in
                self.export(["newpipe", "opml", "csv"][i], from: ip)
            }
        case .clearHistory:
            confirm("Xoá toàn bộ lịch sử xem?") { lib.clearHistory() }
        case .clearSearches:
            confirm("Xoá lịch sử tìm kiếm?") { lib.clearSearches() }
        case .credits:
            navigationController?.pushViewController(CreditsController(), animated: true)
        case .logs:
            navigationController?.pushViewController(LogController(), animated: true)
        default:
            break
        }
    }

    private func confirm(_ title: String, _ action: @escaping () -> Void) {
        let a = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        a.addAction(UIAlertAction(title: "Xoá", style: .destructive) { _ in action() })
        present(a, animated: true, completion: nil)
    }

    private func rebuildUI() {
        // Dựng lại giao diện với màu mới, rồi mở lại trang Cài đặt.
        AppDelegate.shared.rebuild(selectedTab: 2)
        RootController.shared?.selectedNav?.pushViewController(SettingsController(style: .grouped), animated: false)
    }

    // MARK: Nhập / xuất

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let data = (try? Data(contentsOf: url)) ?? Data()
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        Core.shared.call("import", ["text": text]) { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let v):
                let list = (v as? [[String: Any]] ?? []).compactMap { d -> Channel? in
                    guard let id = d["id"] as? String else { return nil }
                    let n = d["name"] as? String ?? ""
                    return Channel(id: id, name: n.isEmpty ? id : n, avatar: nil)
                }
                let added = Library.shared.addSubs(list)
                let a = UIAlertController(title: "Đã nhập", message: "Đọc được \(list.count) kênh, thêm mới \(added) kênh.", preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
                self.present(a, animated: true, completion: nil)
                self.tableView.reloadData()
            case .failure(let e):
                toast(self, e.message)
            }
        }
    }

    private func export(_ format: String, from ip: IndexPath) {
        let subs = Library.shared.subs.map { ["id": $0.id, "name": $0.name] }
        Core.shared.call("export", ["subs": subs, "format": format]) { [weak self] r in
            guard let self = self, case .success(let v) = r, let d = v as? [String: Any],
                  let text = d["text"] as? String, let ext = d["ext"] as? String else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("tube-subscriptions.\(ext)")
            try? text.data(using: .utf8)?.write(to: url, options: .atomic)
            let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let cell = self.tableView.cellForRow(at: ip) {
                s.popoverPresentationController?.sourceView = cell
                s.popoverPresentationController?.sourceRect = cell.bounds
            }
            self.present(s, animated: true, completion: nil)
        }
    }
}

/// SponsorBlock: bật/tắt và chế độ cho từng loại đoạn.
final class SponsorBlockController: UITableViewController {
    private var cats: [[String: Any]] = []
    private let modes = [("skip", "Tự bỏ qua"), ("ask", "Hiện nút bỏ qua"), ("mark", "Chỉ đánh dấu"), ("off", "Tắt")]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "SponsorBlock"
        tableView.backgroundColor = Theme.bg
        Core.shared.call("sb_categories") { [weak self] r in
            if case .success(let v) = r { self?.cats = v as? [[String: Any]] ?? [] }
            self?.tableView.reloadData()
        }
    }

    override func numberOfSections(in tv: UITableView) -> Int { return 2 }
    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return s == 0 ? 1 : cats.count }
    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? { return s == 1 ? "Loại đoạn" : nil }
    override func tableView(_ tv: UITableView, titleForFooterInSection s: Int) -> String? {
        return s == 0 ? "Dữ liệu do cộng đồng SponsorBlock (sponsor.ajay.app) đánh dấu." : "Đoạn “Chỉ đánh dấu” hiện thành vạch màu dưới video."
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .value1, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        c.detailTextLabel?.textColor = Theme.sub
        if ip.section == 0 {
            c.textLabel?.text = "Bật SponsorBlock"
            let sw = UISwitch()
            sw.isOn = Library.shared.sbEnabled
            sw.onTintColor = Theme.accent
            sw.addTarget(self, action: #selector(sw(_:)), for: .valueChanged)
            c.accessoryView = sw
            c.selectionStyle = .none
        } else {
            let cat = cats[ip.row]
            let id = cat["id"] as? String ?? ""
            c.textLabel?.text = "●  " + (cat["name"] as? String ?? id)
            let a = NSMutableAttributedString(string: c.textLabel?.text ?? "", attributes: [.foregroundColor: Theme.text])
            a.addAttribute(.foregroundColor, value: UIColor(css: cat["color"] as? String) ?? Theme.text, range: NSRange(location: 0, length: 1))
            c.textLabel?.attributedText = a
            let m = Library.shared.sbMode(id)
            c.detailTextLabel?.text = modes.first { $0.0 == m }?.1
            c.accessoryType = .disclosureIndicator
        }
        return c
    }

    @objc private func sw(_ s: UISwitch) { Library.shared.sbEnabled = s.isOn }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        guard ip.section == 1 else { return }
        let id = cats[ip.row]["id"] as? String ?? ""
        let a = UIAlertController(title: cats[ip.row]["name"] as? String, message: nil, preferredStyle: .actionSheet)
        for m in modes {
            a.addAction(UIAlertAction(title: m.1 + (Library.shared.sbMode(id) == m.0 ? " ✓" : ""), style: .default) { _ in
                Library.shared.setSbMode(id, m.0)
                tv.reloadData()
            })
        }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        if let cell = tv.cellForRow(at: ip) {
            a.popoverPresentationController?.sourceView = cell
            a.popoverPresentationController?.sourceRect = cell.bounds
        }
        present(a, animated: true, completion: nil)
    }
}

/// Kênh và từ khoá bị chặn.
final class BlockedController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Đã chặn"
        tableView.backgroundColor = Theme.bg
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "+ Từ khoá", style: .plain, target: self, action: #selector(addWord))
    }

    override func numberOfSections(in tv: UITableView) -> Int { return 3 }
    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? {
        return s == 0 ? "Kênh" : s == 1 ? "Từ khoá trong tiêu đề" : "Video Không quan tâm"
    }
    override func tableView(_ tv: UITableView, titleForFooterInSection s: Int) -> String? {
        if s == 0 { return "Chặn kênh bằng cách giữ lâu một video hoặc từ menu ••• khi xem. Vuốt sang trái để bỏ chặn." }
        if s == 2 { return "Bấm vào dòng trên để hiện lại các video bạn đã đánh dấu “Không quan tâm”." }
        return nil
    }
    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        return s == 0 ? Library.shared.blockedChannels.count : s == 1 ? Library.shared.blockedWords.count : 1
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .default, reuseIdentifier: nil)
        c.backgroundColor = Theme.card
        c.textLabel?.textColor = Theme.text
        if ip.section == 0 {
            c.textLabel?.text = Library.shared.blockedChannels[ip.row].name
            c.selectionStyle = .none
        } else if ip.section == 1 {
            c.textLabel?.text = Library.shared.blockedWords[ip.row]
            c.selectionStyle = .none
        } else {
            let n = Library.shared.dismissedIds.count
            c.textLabel?.text = n > 0 ? "Đặt lại danh sách đã ẩn (\(n) video)" : "Chưa ẩn video nào"
            c.textLabel?.textColor = n > 0 ? Theme.accent : Theme.sub
            c.selectionStyle = n > 0 ? .default : .none
        }
        return c
    }

    override func tableView(_ tv: UITableView, canEditRowAt ip: IndexPath) -> Bool {
        return ip.section < 2
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        guard ip.section == 2, !Library.shared.dismissedIds.isEmpty else { return }
        let a = UIAlertController(title: "Hiện lại video đã ẩn?", message: nil, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        a.addAction(UIAlertAction(title: "Đặt lại", style: .destructive) { _ in
            Library.shared.clearDismissed()
            tv.reloadData()
        })
        present(a, animated: true)
    }

    override func tableView(_ tv: UITableView, commit style: UITableViewCell.EditingStyle, forRowAt ip: IndexPath) {
        guard ip.section < 2 else { return }
        if ip.section == 0 { Library.shared.unblock(at: ip.row) } else { Library.shared.removeBlockedWord(at: ip.row) }
        tv.reloadData()
    }

    override func tableView(_ tv: UITableView, titleForDeleteConfirmationButtonForRowAt ip: IndexPath) -> String? { return "Bỏ chặn" }

    @objc private func addWord() {
        let a = UIAlertController(title: "Chặn từ khoá", message: "Video có từ này trong tiêu đề sẽ bị ẩn.", preferredStyle: .alert)
        a.addTextField { $0.placeholder = "ví dụ: reaction" }
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel, handler: nil))
        a.addAction(UIAlertAction(title: "Chặn", style: .default) { [weak self] _ in
            Library.shared.addBlockedWord(a.textFields?.first?.text ?? "")
            self?.tableView.reloadData()
        })
        present(a, animated: true, completion: nil)
    }
}

/// Ghi công cho các dự án mã nguồn mở mà app dùng.
final class CreditsController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Ghi công"
        view.backgroundColor = Theme.bg
        let t = UITextView(frame: view.bounds)
        t.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        t.isEditable = false
        t.backgroundColor = Theme.bg
        t.textColor = Theme.text
        t.font = UIFont.systemFont(ofSize: 15)
        t.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 30, right: 16)
        t.dataDetectorTypes = .link
        t.text = """
        Tube là app cá nhân, không liên quan tới YouTube hay Google.

        Tính năng và cách gọi SponsorBlock, DeArrow, Return YouTube Dislike, nhập/xuất kênh, trang “Dành cho bạn” được làm theo Stream Tube Desktop của Avaneesh Inamdar (giấy phép MIT):
        https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop

        MIT License — Copyright (c) 2026 Avaneesh Inamdar
        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

        Lấy dữ liệu YouTube bằng rustypipe (GPL-3.0): https://codeberg.org/ThetaDev/rustypipe

        SponsorBlock và DeArrow: https://sponsor.ajay.app — dữ liệu theo CC BY-NC-SA 4.0.
        Return YouTube Dislike: https://returnyoutubedislike.com
        """
        view.addSubview(t)
    }
}


/// Nhật ký của lõi và trình phát, để gửi khi báo lỗi.
final class LogController: UIViewController {
    private let tv = UITextView()
    private var text = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Nhật ký phát"
        view.backgroundColor = Theme.bg
        tv.frame = view.bounds
        tv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tv.isEditable = false
        tv.backgroundColor = Theme.bg
        tv.textColor = Theme.text
        tv.font = UIFont(name: "Menlo", size: 11)
        view.addSubview(tv)
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share(_:)))
        Core.shared.call("logs") { [weak self] r in
            guard let self = self else { return }
            let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            self.text = "Tube \(v), iOS \(UIDevice.current.systemVersion)\n" + ((try? r.get()) as? String ?? "")
            self.tv.text = self.text
            self.tv.scrollRangeToVisible(NSRange(location: max(0, (self.text as NSString).length - 1), length: 1))
        }
    }

    @objc private func share(_ b: UIBarButtonItem) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tube-log.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        s.popoverPresentationController?.barButtonItem = b
        present(s, animated: true)
    }
}
