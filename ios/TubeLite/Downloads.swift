import UIKit
import AVFoundation

extension Notification.Name {
    static let downloadsChanged = Notification.Name("tube.downloadsChanged")
}

/// Video đã tải về máy (giống mục Downloads của Stream Tube).
struct DownloadEntry: Codable {
    var video: Video
    var quality: Int
    var videoFile: String?
    var audioFile: String?
    var bytes: Double
    var added: Double
}

/// Quản lý tải xuống: lõi Rust tải từng đoạn về Documents/Downloads, app lưu danh sách.
final class Downloads {
    static let shared = Downloads()
    let dir: URL
    private let listFile: URL
    private(set) var entries: [DownloadEntry] = []
    /// Đang tải: id -> (video, đã tải, tổng)
    private(set) var active: [String: (video: Video, done: Double, total: Double)] = [:]
    private var timer: Timer?

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        listFile = docs.appendingPathComponent("downloads.json")
        if let data = try? Data(contentsOf: listFile), let list = try? JSONDecoder().decode([DownloadEntry].self, from: data) {
            entries = list.filter { e in
                [e.videoFile, e.audioFile].compactMap { $0 }.allSatisfy { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: listFile, options: .atomic) }
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
    }

    func entry(_ id: String) -> DownloadEntry? { return entries.first { $0.video.id == id } }
    func isActive(_ id: String) -> Bool { return active[id] != nil }

    func url(_ name: String?) -> URL? {
        guard let n = name else { return nil }
        return dir.appendingPathComponent(n)
    }

    /// Hỏi chất lượng rồi tải.
    func ask(_ v: Video, from vc: UIViewController, source: UIView? = nil, bar: UIBarButtonItem? = nil) {
        if entry(v.id) != nil { toast(vc, "Video này đã tải về rồi (Thư viện › Đã tải)."); return }
        if isActive(v.id) { toast(vc, "Đang tải video này…"); return }
        let a = UIAlertController(title: "Tải xuống", message: v.title, preferredStyle: .actionSheet)
        for q in [720, 480, 360] {
            a.addAction(UIAlertAction(title: "Video \(q)p", style: .default) { _ in self.start(v, quality: q, audio: false, vc: vc) })
        }
        a.addAction(UIAlertAction(title: "Chỉ tiếng (nghe nhạc, podcast)", style: .default) { _ in self.start(v, quality: 0, audio: true, vc: vc) })
        a.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        if let b = bar { a.popoverPresentationController?.barButtonItem = b }
        if let s = source {
            a.popoverPresentationController?.sourceView = s
            a.popoverPresentationController?.sourceRect = s.bounds
        }
        if a.popoverPresentationController?.sourceView == nil && bar == nil {
            a.popoverPresentationController?.sourceView = vc.view
            a.popoverPresentationController?.sourceRect = CGRect(x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 1, height: 1)
        }
        vc.present(a, animated: true)
    }

    func start(_ v: Video, quality: Int, audio: Bool, vc: UIViewController?) {
        active[v.id] = (v, 0, 0)
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
        Core.shared.call("download", ["id": v.id, "q": max(quality, 144), "audio": audio, "dir": dir.path]) { r in
            if case .failure(let e) = r {
                self.active[v.id] = nil
                NotificationCenter.default.post(name: .downloadsChanged, object: nil)
                if let vc = vc { toast(vc, "Không tải được: \(e.message)") }
                return
            }
            if let vc = vc { toast(vc, "Đang tải xuống. Xem trong Thư viện › Đã tải.") }
            self.poll()
        }
    }

    func cancel(_ id: String) {
        Core.shared.call("download_cancel", ["id": id]) { _ in }
        active[id] = nil
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
    }

    func delete(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.video.id == id }) else { return }
        let e = entries.remove(at: i)
        for f in [e.videoFile, e.audioFile].compactMap({ $0 }) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
        save()
    }

    private func poll() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        guard !active.isEmpty else { timer?.invalidate(); timer = nil; return }
        Core.shared.call("download_status") { r in
            guard case .success(let v) = r, let jobs = v as? [[String: Any]] else { return }
            var changed = false
            for j in jobs {
                guard let id = j["id"] as? String, let cur = self.active[id] else { continue }
                let state = j["state"] as? String ?? ""
                let done = (j["done"] as? NSNumber)?.doubleValue ?? 0
                let total = (j["total"] as? NSNumber)?.doubleValue ?? 0
                switch state {
                case "downloading":
                    if done != cur.done { self.active[id] = (cur.video, done, total); changed = true }
                case "done":
                    self.active[id] = nil
                    let name = { (p: Any?) -> String? in (p as? String).map { ($0 as NSString).lastPathComponent } }
                    self.entries.insert(DownloadEntry(video: cur.video, quality: (j["quality"] as? NSNumber)?.intValue ?? 0,
                                                      videoFile: name(j["video"]), audioFile: name(j["audio"]),
                                                      bytes: total, added: Date().timeIntervalSince1970), at: 0)
                    Core.shared.call("download_cancel", ["id": id]) { _ in } // xoá khỏi danh sách của lõi
                    self.save()
                    changed = true
                default:
                    self.active[id] = nil
                    changed = true
                    if let top = UIApplication.shared.keyWindow?.rootViewController {
                        toast(top, "Tải “\(cur.video.title)” lỗi: \(j["error"] as? String ?? state)")
                    }
                }
            }
            if changed { NotificationCenter.default.post(name: .downloadsChanged, object: nil) }
        }
    }

    /// Mục để phát offline: ghép tệp hình và tệp tiếng.
    func playerItem(_ e: DownloadEntry, audioOnly: Bool) -> AVPlayerItem? {
        let audio = url(e.audioFile).map { AVURLAsset(url: $0) }
        guard !audioOnly, let vurl = url(e.videoFile) else {
            return audio.map { AVPlayerItem(asset: $0) }
        }
        let vAsset = AVURLAsset(url: vurl)
        let comp = AVMutableComposition()
        guard let vt = vAsset.tracks(withMediaType: .video).first,
              let cvt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return AVPlayerItem(asset: vAsset)
        }
        let range = CMTimeRange(start: .zero, duration: vAsset.duration)
        try? cvt.insertTimeRange(range, of: vt, at: .zero)
        cvt.preferredTransform = vt.preferredTransform
        if let a = audio, let at = a.tracks(withMediaType: .audio).first,
           let cat = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? cat.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(a.duration, vAsset.duration)), of: at, at: .zero)
        }
        return AVPlayerItem(asset: comp)
    }

    var totalBytes: Double { return entries.reduce(0) { $0 + $1.bytes } }
}

/// Thư viện › Đã tải
final class DownloadsController: VideoGridController {
    override func viewDidLoad() {
        allowsRefresh = false
        applyFilters = false
        super.viewDidLoad()
        title = "Đã tải"
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .downloadsChanged, object: nil)
        reload()
    }

    @objc private func changed() { reload() }

    override func reload() {
        let d = Downloads.shared
        var list: [Video] = d.active.values.map { a in
            var v = a.video
            v.views = nil
            v.viewsText = nil
            v.date = nil
            v.dateText = a.total > 0 ? "Đang tải \(Int(a.done / a.total * 100))%" : "Đang chuẩn bị tải…"
            return v
        }
        list += d.entries.map { e in
            var v = e.video
            v.views = nil
            v.viewsText = nil
            v.date = nil
            v.dateText = (e.videoFile == nil ? "Chỉ tiếng" : "\(e.quality)p") + " · " + ByteCountFormatter.string(fromByteCount: Int64(e.bytes), countStyle: .file)
            return v
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(d.totalBytes), countStyle: .file)
        navigationItem.prompt = d.entries.isEmpty ? nil : "\(d.entries.count) video · \(size)"
        show(list, pager: nil, empty: "Chưa tải video nào.\nGiữ lâu một video hoặc bấm “Tải xuống” ở trang xem.")
    }

    override func queue(startingAt index: Int) -> [Video] {
        return Array(items[index...]).filter { Downloads.shared.entry($0.id) != nil }
    }

    override func open(_ v: Video, index: Int) {
        if Downloads.shared.isActive(v.id) {
            toast(self, "Video đang tải, đợi xong nhé.")
            return
        }
        super.open(v, index: index)
    }

    override func extraActions(for v: Video) -> [UIAlertAction] {
        if Downloads.shared.isActive(v.id) {
            return [UIAlertAction(title: "Huỷ tải", style: .destructive) { _ in Downloads.shared.cancel(v.id) }]
        }
        return [UIAlertAction(title: "Xoá bản đã tải", style: .destructive) { _ in Downloads.shared.delete(v.id) }]
    }
}

// MARK: - Bản chép lời (transcript) .txt / .srt

final class TranscriptController: UIViewController {
    private let videoId: String
    private let videoTitle: String
    private let textView = UITextView()
    private let spinner = UIActivityIndicatorView(style: .whiteLarge)
    private var format = "txt"
    private var text = ""

    init(id: String, title: String) {
        videoId = id
        videoTitle = title
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Bản chép lời"
        view.backgroundColor = Theme.bg
        textView.backgroundColor = Theme.bg
        textView.textColor = Theme.text
        textView.font = UIFont.systemFont(ofSize: 16)
        textView.isEditable = false
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 30, right: 14)
        textView.frame = view.bounds
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(textView)
        spinner.color = Theme.sub
        spinner.center = view.center
        spinner.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
        view.addSubview(spinner)
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share(_:))),
            UIBarButtonItem(title: "SRT", style: .plain, target: self, action: #selector(toggleFormat(_:))),
        ]
        load()
    }

    private func load() {
        spinner.startAnimating()
        Core.shared.call("transcript", ["id": videoId, "format": format]) { [weak self] r in
            guard let self = self else { return }
            self.spinner.stopAnimating()
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.text = d["text"] as? String ?? ""
                self.textView.text = self.text
                if let l = d["lang"] as? String { self.title = "Bản chép lời · \(l)" }
            case .failure(let e):
                self.textView.text = "Không lấy được bản chép lời: \(e.message)"
            }
        }
    }

    @objc private func toggleFormat(_ b: UIBarButtonItem) {
        format = format == "txt" ? "srt" : "txt"
        b.title = format == "txt" ? "SRT" : "TXT"
        load()
    }

    @objc private func share(_ b: UIBarButtonItem) {
        guard !text.isEmpty else { return }
        let safe = videoTitle.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined().prefix(60)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).\(format)")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        let s = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        s.popoverPresentationController?.barButtonItem = b
        present(s, animated: true)
    }
}

// MARK: - Trò chuyện trực tiếp (đọc và gửi tin nhắn)

final class LiveChatController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private let videoId: String
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let inputBar = UIView()
    private let inputLine = UIView()
    private let field = UITextField()
    private let sendButton = UIButton(type: .system)
    private var messages: [[String: Any]] = []
    private var cont = ""
    private var sendParams: String?
    private var timer: Timer?
    private var stopped = false
    private var sending = false
    private var keyboardHeight: CGFloat = 0

    init(id: String) {
        videoId = id
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopped = true
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Trò chuyện trực tiếp"
        view.backgroundColor = Theme.bg
        tableView.backgroundColor = Theme.bg
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 44
        tableView.rowHeight = UITableView.automaticDimension
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .interactive
        view.addSubview(tableView)

        inputBar.backgroundColor = Theme.bar
        inputLine.backgroundColor = Theme.line
        inputBar.addSubview(inputLine)
        field.backgroundColor = Theme.card
        field.textColor = Theme.text
        field.font = UIFont.systemFont(ofSize: 15)
        field.layer.cornerRadius = 18
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.rightViewMode = .always
        field.returnKeyType = .send
        field.delegate = self
        sendButton.setImage(Icons.send(), for: .normal)
        sendButton.tintColor = Theme.accent
        sendButton.addTarget(self, action: #selector(sendTap), for: .touchUpInside)
        inputBar.addSubview(field)
        inputBar.addSubview(sendButton)
        view.addSubview(inputBar)
        updateInputState()

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Đóng", style: .done, target: self, action: #selector(close))
        fetch()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let bottom = max(view.safeAreaInsets.bottom, keyboardHeight)
        let barH: CGFloat = 54
        let barY = b.height - bottom - barH
        tableView.frame = CGRect(x: 0, y: 0, width: b.width, height: max(0, barY))
        inputBar.frame = CGRect(x: 0, y: barY, width: b.width, height: barH + bottom)
        inputLine.frame = CGRect(x: 0, y: 0, width: b.width, height: 1 / UIScreen.main.scale)
        sendButton.frame = CGRect(x: b.width - 52, y: 7, width: 40, height: 40)
        field.frame = CGRect(x: 12, y: 9, width: max(0, sendButton.frame.minX - 20), height: 36)
    }

    @objc private func keyboardChanged(_ n: Notification) {
        guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let local = view.convert(end, from: nil)
        keyboardHeight = max(0, view.bounds.height - local.minY)
        UIView.animate(withDuration: 0.25) {
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
    }

    private func updateInputState() {
        let signed = Account.shared.signedIn
        let canSend = signed && !(sendParams ?? "").isEmpty && !sending
        field.isEnabled = canSend
        sendButton.isEnabled = canSend
        sendButton.alpha = canSend ? 1 : 0.4
        let placeholder = !signed ? "Đăng nhập để gửi tin nhắn" : (sendParams == nil ? "Đang kết nối khung chat…" : "Nhắn tin…")
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: Theme.sub])
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendTap()
        return true
    }

    @objc private func sendTap() {
        guard let params = sendParams, !params.isEmpty, Account.shared.signedIn, !sending else { return }
        let text = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true
        updateInputState()
        Core.shared.call("live_chat_send", ["params": params, "text": text]) { [weak self] r in
            guard let self = self else { return }
            self.sending = false
            self.updateInputState()
            switch r {
            case .success:
                self.field.text = ""
                self.messages.append(["author": Account.shared.name ?? "Bạn", "role": "viewer", "text": text])
                self.tableView.reloadData()
                self.tableView.scrollToRow(at: IndexPath(row: self.messages.count - 1, section: 0), at: .bottom, animated: true)
            case .failure(let e):
                toast(self, "Không gửi được: \(e.message)")
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            stopped = true
            timer?.invalidate()
        }
    }

    @objc private func close() {
        stopped = true
        timer?.invalidate()
        dismiss(animated: true)
    }

    private func fetch() {
        guard !stopped else { return }
        Core.shared.call("live_chat", ["id": videoId, "cont": cont, "incognito": Account.shared.incognito]) { [weak self] r in
            guard let self = self, !self.stopped else { return }
            var wait = 5.0
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                let new = d["messages"] as? [[String: Any]] ?? []
                wait = ((d["wait"] as? NSNumber)?.doubleValue ?? 5000) / 1000
                if let sp = d["sendParams"] as? String, !sp.isEmpty {
                    self.sendParams = sp
                    self.updateInputState()
                }
                if let n = d["next"] as? String { self.cont = n } else { self.stopped = true }
                if !new.isEmpty {
                    let atBottom = self.tableView.contentOffset.y + self.tableView.bounds.height >= self.tableView.contentSize.height - 80
                    self.messages += new
                    if self.messages.count > 300 { self.messages.removeFirst(self.messages.count - 300) }
                    self.tableView.reloadData()
                    if atBottom || self.messages.count == new.count {
                        self.tableView.scrollToRow(at: IndexPath(row: self.messages.count - 1, section: 0), at: .bottom, animated: false)
                    }
                }
            case .failure(let e):
                if self.messages.isEmpty {
                    self.messages = [["author": "", "text": e.message]]
                    self.tableView.reloadData()
                    self.stopped = true
                }
                wait = 8
            }
            self.timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.fetch() }
        }
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return messages.count }

    func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = tv.dequeueReusableCell(withIdentifier: "m") ?? UITableViewCell(style: .default, reuseIdentifier: "m")
        let m = messages[ip.row]
        c.backgroundColor = Theme.bg
        c.selectionStyle = .none
        c.textLabel?.numberOfLines = 0
        let author = m["author"] as? String ?? ""
        let role = m["role"] as? String ?? "viewer"
        let color: UIColor = role == "owner" ? UIColor(hex: 0xFFD600) : role == "moderator" ? UIColor(hex: 0x5E84F1) : role == "member" ? UIColor(hex: 0x2BA640) : Theme.sub
        let s = NSMutableAttributedString()
        if let paid = m["paid"] as? String, !paid.isEmpty {
            s.append(NSAttributedString(string: "💰 \(paid)  ", attributes: [.foregroundColor: UIColor(hex: 0xFF8F00), .font: UIFont.boldSystemFont(ofSize: 15)]))
        }
        if !author.isEmpty {
            s.append(NSAttributedString(string: author + "  ", attributes: [.foregroundColor: color, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)]))
        }
        s.append(NSAttributedString(string: m["text"] as? String ?? "", attributes: [.foregroundColor: Theme.text, .font: UIFont.systemFont(ofSize: 15)]))
        c.textLabel?.attributedText = s
        return c
    }
}
