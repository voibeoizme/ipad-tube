import UIKit

/// Bình luận hiện sẵn ngay trong trang xem (như YouTube): tiêu đề "N bình luận",
/// chọn Hàng đầu / Mới nhất, cuộn tới cuối trang thì tự tải thêm.
final class InlineComments: UIStackView, UITextViewDelegate {
    private let header = UIStackView()
    private let countLabel = UILabel()
    private let seg = UISegmentedControl(items: ["Hàng đầu", "Mới nhất"])
    private let composeBtn = UIButton(type: .system)
    private let list = UIStackView()
    private let status = UILabel()
    private var videoId = ""
    private var pagers: [Int?] = [nil, nil]
    private var pager: Int?
    private var loading = false
    private var token = 0
    var onSeek: ((Double) -> Void)?
    var onCompose: (() -> Void)?
    var onReply: ((String, String, CommentView) -> Void)?
    var onReplies: ((Int, [String: Any]) -> Void)?
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 6
        header.axis = .horizontal
        header.spacing = 16
        header.alignment = .center
        countLabel.font = UIFont.systemFont(ofSize: 18, weight: .bold)
        countLabel.textColor = Theme.text
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        seg.selectedSegmentIndex = 0
        seg.addTarget(self, action: #selector(switched), for: .valueChanged)
        header.addArrangedSubview(countLabel)
        header.addArrangedSubview(seg)
        header.addArrangedSubview(UIView())
        addArrangedSubview(header)
        composeBtn.setTitle("  Viết bình luận…", for: .normal)
        composeBtn.contentHorizontalAlignment = .left
        composeBtn.titleLabel?.font = UIFont.systemFont(ofSize: 14)
        composeBtn.setTitleColor(Theme.sub, for: .normal)
        composeBtn.backgroundColor = Theme.card
        composeBtn.layer.cornerRadius = 10
        composeBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
        composeBtn.addTarget(self, action: #selector(composeTap), for: .touchUpInside)
        addArrangedSubview(composeBtn)
        list.axis = .vertical
        list.spacing = 0
        addArrangedSubview(list)
        status.font = UIFont.systemFont(ofSize: 14)
        status.textColor = Theme.sub
        status.textAlignment = .center
        status.numberOfLines = 0
        status.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        addArrangedSubview(status)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func composeTap() { onCompose?() }

    /// Mở bình luận của video mới (`top`/`latest`: mã trang của lõi).
    func reset(videoId: String, count: Double?, top: Int?, latest: Int?) {
        self.videoId = videoId
        token += 1
        loading = false
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pagers = [top, latest]
        seg.selectedSegmentIndex = 0
        seg.isHidden = latest == nil
        composeBtn.isHidden = !Account.shared.signedIn || top == nil
        countLabel.text = count.map { "\(Fmt.full($0)) bình luận" } ?? "Bình luận"
        pager = top
        isHidden = false
        status.text = top == nil ? "Bình luận đã bị tắt." : "Đang tải bình luận…"
        loadMore()
    }

    func prependLocalComment(text: String) {
        let c: [String: Any] = [
            "id": "",
            "author": Account.shared.name ?? "Bạn",
            "avatar": Account.shared.avatar ?? "",
            "date": "vừa xong",
            "text": text,
            "replyCount": 0,
        ]
        let row = CommentView(c)
        row.body.delegate = self
        row.linkDelegate = self
        row.onLayout = { [weak self] in self?.onLayout?() }
        list.insertArrangedSubview(row, at: 0)
        status.isHidden = true
        onLayout?()
    }

    func clear() {
        token += 1
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pager = nil
        status.text = "Đang tải bình luận…"
        countLabel.text = "Bình luận"
    }

    @objc private func switched() {
        token += 1
        loading = false
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pager = pagers[seg.selectedSegmentIndex]
        status.text = "Đang tải bình luận…"
        onLayout?()
        loadMore()
    }

    /// Gọi khi cuộn gần cuối trang.
    func loadMore() {
        guard let p = pager, !loading else { return }
        loading = true
        let t = token
        Core.shared.call("more", ["pager": p]) { [weak self] r in
            guard let self = self, t == self.token else { return }
            self.loading = false
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.pager = d["pager"] as? Int
                let lib = Library.shared
                let items = (d["items"] as? [[String: Any]] ?? []).filter { !lib.isBlocked(channelId: $0["authorId"] as? String) }
                for c in items {
                    let row = CommentView(c)
                    row.body.delegate = self
                    row.linkDelegate = self
                    row.onLayout = { [weak self] in self?.onLayout?() }
                    row.onReply = { [weak self] cid, author in
                        guard let self = self else { return }
                        self.onReply?(cid, author, row)
                    }
                    self.list.addArrangedSubview(row)
                }
                if self.list.arrangedSubviews.isEmpty {
                    self.status.text = self.pager == nil ? "Chưa có bình luận." : "Đang tải bình luận…"
                    if self.pager != nil { self.loadMore() }
                } else {
                    self.status.text = self.pager == nil ? "" : "Đang tải thêm…"
                }
                self.status.isHidden = self.status.text?.isEmpty ?? true
                self.onLayout?()
            case .failure(let e):
                self.status.text = e.message
                self.onLayout?()
            }
        }
    }

    func textView(_ textView: UITextView, shouldInteractWith url: URL, in range: NSRange, interaction: UITextItemInteraction) -> Bool {
        if url.scheme == "tube-seek", let t = Double(url.host ?? "") {
            onSeek?(t)
            return false
        }
        return true
    }
}

/// Một bình luận: ảnh tròn, tên · thời gian, nội dung, lượt thích, số trả lời.
final class CommentView: UIView {
    let avatar = UIImageView()
    let head = UILabel()
    let body = UITextView()
    let foot = UIButton(type: .custom)
    private let replyBtn = UIButton(type: .system)
    var onReplies: (() -> Void)?
    var onReply: ((String, String) -> Void)?
    var onLayout: (() -> Void)?
    weak var linkDelegate: UITextViewDelegate?
    private let commentId: String
    private let authorName: String
    /// Phản hồi mở ngay bên dưới bình luận (như YouTube), không mở trang mới.
    private let replies = UIStackView()
    private let moreReplies = UIButton(type: .custom)
    private var replyPager: Int?
    private var replyCount = 0
    private var expanded = false
    private var loadingReplies = false
    private let indent: Bool
    /// Đáy của ô: dưới phần phản hồi (mở) hoặc dưới dòng lượt thích (thu gọn).
    /// Chỉ ẩn phần phản hồi thì nó vẫn giữ chỗ, để lại khoảng trống.
    private var bottomOpen: NSLayoutConstraint!
    private var bottomClosed: NSLayoutConstraint!

    init(_ c: [String: Any], indent: Bool = false) {
        self.indent = indent
        self.commentId = c["id"] as? String ?? ""
        self.authorName = c["author"] as? String ?? ""
        super.init(frame: .zero)
        replyPager = c["replies"] as? Int
        avatar.layer.cornerRadius = 18
        avatar.clipsToBounds = true
        avatar.contentMode = .scaleAspectFill
        avatar.backgroundColor = VideoCell.color(for: c["authorId"] as? String ?? "")
        avatar.setRemote(Core.shared.imageURL(c["avatar"] as? String))
        head.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        head.textColor = Theme.sub
        head.numberOfLines = 1
        var h = c["author"] as? String ?? ""
        if c["byOwner"] as? Bool == true { h += " ✓" }
        if let d = c["date"] as? String, !d.isEmpty { h += " · \(d)" }
        if c["pinned"] as? Bool == true { h = "📌 " + h }
        head.text = h
        body.isEditable = false
        body.isScrollEnabled = false
        body.backgroundColor = .clear
        body.textContainerInset = .zero
        body.textContainer.lineFragmentPadding = 0
        body.linkTextAttributes = [.foregroundColor: Theme.accent]
        body.attributedText = linkify(c["text"] as? String ?? "", font: UIFont.systemFont(ofSize: 15), color: Theme.text, link: Theme.accent)
        var f: [String] = []
        if let l = (c["likes"] as? NSNumber)?.doubleValue, l > 0 { f.append("👍 \(Fmt.count(l))") }
        if c["hearted"] as? Bool == true { f.append("❤︎") }
        let replies = indent ? 0 : (c["replyCount"] as? NSNumber)?.intValue ?? 0
        replyCount = replies
        foot.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        foot.setTitleColor(Theme.sub, for: .normal)
        foot.contentHorizontalAlignment = .left
        var text = f.joined(separator: "   ")
        if replies > 0 {
            text += (text.isEmpty ? "" : "   ")
            let a = NSMutableAttributedString(string: text, attributes: [.foregroundColor: Theme.sub, .font: UIFont.systemFont(ofSize: 13)])
            a.append(NSAttributedString(string: "▾ \(replies) phản hồi", attributes: [.foregroundColor: UIColor(hex: 0x3ea6ff), .font: UIFont.systemFont(ofSize: 13, weight: .semibold)]))
            foot.setAttributedTitle(a, for: .normal)
            foot.addTarget(self, action: #selector(repliesTap), for: .touchUpInside)
        } else {
            foot.setTitle(text, for: .normal)
            foot.isUserInteractionEnabled = false
        }
        replyBtn.setTitle("Trả lời", for: .normal)
        replyBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        replyBtn.setTitleColor(Theme.sub, for: .normal)
        replyBtn.isHidden = indent || !Account.shared.signedIn || commentId.isEmpty
        replyBtn.addTarget(self, action: #selector(replyTap), for: .touchUpInside)
        self.replies.axis = .vertical
        self.replies.spacing = 0
        self.replies.isHidden = true
        self.replies.clipsToBounds = true
        moreReplies.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        moreReplies.setTitleColor(UIColor(hex: 0x3ea6ff), for: .normal)
        moreReplies.contentHorizontalAlignment = .left
        moreReplies.setTitle("↳ Hiện thêm phản hồi", for: .normal)
        moreReplies.addTarget(self, action: #selector(loadReplies), for: .touchUpInside)
        moreReplies.heightAnchor.constraint(equalToConstant: 32).isActive = true
        for v in [avatar, head, body, foot, replyBtn, self.replies] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let size: CGFloat = indent ? 26 : 36
        avatar.layer.cornerRadius = size / 2
        let hasFoot = !f.isEmpty || replies > 0 || !replyBtn.isHidden
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor),
            avatar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            avatar.widthAnchor.constraint(equalToConstant: size),
            avatar.heightAnchor.constraint(equalToConstant: size),
            head.topAnchor.constraint(equalTo: avatar.topAnchor),
            head.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            head.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            foot.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 2),
            foot.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            foot.trailingAnchor.constraint(lessThanOrEqualTo: replyBtn.leadingAnchor, constant: -12),
            foot.heightAnchor.constraint(equalToConstant: hasFoot ? 30 : 4),
            replyBtn.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            replyBtn.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            self.replies.topAnchor.constraint(equalTo: foot.bottomAnchor),
            self.replies.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            self.replies.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        bottomOpen = self.replies.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        bottomClosed = foot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        bottomClosed.isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setFoot(_ open: Bool) {
        guard let a = foot.attributedTitle(for: .normal)?.mutableCopy() as? NSMutableAttributedString else { return }
        let old = open ? "▾ \(replyCount) phản hồi" : "▴ \(replyCount) phản hồi"
        let new = open ? "▴ \(replyCount) phản hồi" : "▾ \(replyCount) phản hồi"
        let r = (a.string as NSString).range(of: old)
        if r.location != NSNotFound { a.replaceCharacters(in: r, with: new) }
        foot.setAttributedTitle(a, for: .normal)
    }

    @objc private func replyTap() {
        onReply?(commentId, authorName)
    }

    func appendLocalReply(text: String) {
        if !expanded {
            expanded = true
            setFoot(true)
            self.replies.isHidden = false
            bottomClosed.isActive = false
            bottomOpen.isActive = true
        }
        let c: [String: Any] = [
            "id": "",
            "author": Account.shared.name ?? "Bạn",
            "avatar": Account.shared.avatar ?? "",
            "date": "vừa xong",
            "text": text,
            "replyCount": 0,
        ]
        let row = CommentView(c, indent: true)
        row.body.delegate = linkDelegate
        self.replies.addArrangedSubview(row)
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        onLayout?()
    }

    @objc private func repliesTap() {
        expanded.toggle()
        setFoot(expanded)
        replies.isHidden = !expanded
        if expanded {
            bottomClosed.isActive = false
            bottomOpen.isActive = true
        } else {
            bottomOpen.isActive = false
            bottomClosed.isActive = true
        }
        if expanded && replies.arrangedSubviews.isEmpty { loadReplies() }
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        onLayout?()
    }

    @objc private func loadReplies() {
        guard let p = replyPager, !loadingReplies else { return }
        loadingReplies = true
        moreReplies.setTitle("Đang tải…", for: .normal)
        Core.shared.call("more", ["pager": p]) { [weak self] r in
            guard let self = self else { return }
            self.loadingReplies = false
            self.moreReplies.removeFromSuperview()
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.replyPager = d["pager"] as? Int
                for c in d["items"] as? [[String: Any]] ?? [] {
                    let row = CommentView(c, indent: true)
                    row.body.delegate = self.linkDelegate
                    self.replies.addArrangedSubview(row)
                }
                if self.replyPager != nil {
                    self.moreReplies.setTitle("↳ Hiện thêm phản hồi", for: .normal)
                    self.replies.addArrangedSubview(self.moreReplies)
                }
            case .failure(let e):
                self.moreReplies.setTitle("Lỗi: \(e.message) — thử lại", for: .normal)
                self.replies.addArrangedSubview(self.moreReplies)
            }
            self.onLayout?()
        }
    }
}
