import UIKit

/// Ô nhập bình luận / phản hồi trực tiếp ngay tại chỗ (giống YouTube, không bật popup).
final class InlineReplyBox: UIView, UITextFieldDelegate {
    private let avatarView = UIImageView()
    private let initialLabel = UILabel()
    private let field = UITextField()
    private let line = UIView()
    private let cancelBtn = UIButton(type: .system)
    private let submitBtn = UIButton(type: .custom)
    private var busy = false

    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onFocus: ((UIView) -> Void)?

    init(placeholder: String, submitTitle: String) {
        super.init(frame: .zero)
        isHidden = true

        avatarView.layer.cornerRadius = 14
        avatarView.clipsToBounds = true
        avatarView.contentMode = .scaleAspectFill
        let name = Account.shared.name ?? "Bạn"
        avatarView.backgroundColor = VideoCell.color(for: name)
        initialLabel.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        initialLabel.textColor = .white
        initialLabel.textAlignment = .center
        initialLabel.text = name.first.map { String($0).uppercased() }
        avatarView.addSubview(initialLabel)
        initialLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            initialLabel.leadingAnchor.constraint(equalTo: avatarView.leadingAnchor),
            initialLabel.trailingAnchor.constraint(equalTo: avatarView.trailingAnchor),
            initialLabel.topAnchor.constraint(equalTo: avatarView.topAnchor),
            initialLabel.bottomAnchor.constraint(equalTo: avatarView.bottomAnchor),
        ])
        if let av = Account.shared.avatar, !av.isEmpty {
            avatarView.setRemote(Core.shared.imageURL(av), maxPixel: 96) { [weak self] ok in
                if ok {
                    self?.initialLabel.isHidden = true
                    self?.avatarView.backgroundColor = .clear
                }
            }
        }

        field.placeholder = placeholder
        field.font = UIFont.systemFont(ofSize: 14.5)
        field.textColor = Theme.text
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: Theme.sub])
        field.keyboardAppearance = Theme.dark ? .dark : .light
        field.returnKeyType = .send
        field.autocapitalizationType = .sentences
        field.delegate = self
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)

        line.backgroundColor = Theme.line

        cancelBtn.setTitle("Huỷ", for: .normal)
        cancelBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        cancelBtn.setTitleColor(Theme.sub, for: .normal)
        cancelBtn.addTarget(self, action: #selector(cancelTap), for: .touchUpInside)

        submitBtn.setTitle(submitTitle, for: .normal)
        submitBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        submitBtn.layer.cornerRadius = 15
        submitBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        submitBtn.addTarget(self, action: #selector(submitTap), for: .touchUpInside)

        for v in [avatarView, field, line, cancelBtn, submitBtn] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let bottomC = submitBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        bottomC.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: leadingAnchor),
            avatarView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            avatarView.widthAnchor.constraint(equalToConstant: 28),
            avatarView.heightAnchor.constraint(equalToConstant: 28),

            field.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),

            line.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 4),
            line.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),

            submitBtn.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 8),
            submitBtn.trailingAnchor.constraint(equalTo: trailingAnchor),
            submitBtn.heightAnchor.constraint(equalToConstant: 30),

            cancelBtn.centerYAnchor.constraint(equalTo: submitBtn.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: submitBtn.leadingAnchor, constant: -14),

            bottomC,
        ])
        refreshButton()
    }

    required init?(coder: NSCoder) { fatalError() }

    func open(prefill: String = "") {
        isHidden = false
        busy = false
        field.isEnabled = true
        field.text = prefill
        refreshButton()
        DispatchQueue.main.async {
            self.field.becomeFirstResponder()
            self.onFocus?(self)
        }
    }

    func close() {
        field.resignFirstResponder()
        field.text = ""
        busy = false
        field.isEnabled = true
        isHidden = true
        line.backgroundColor = Theme.line
    }

    func setBusy(_ on: Bool) {
        busy = on
        field.isEnabled = !on
        refreshButton()
    }

    private func refreshButton() {
        let txt = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = !busy && !txt.isEmpty
        submitBtn.isEnabled = ok
        submitBtn.backgroundColor = ok ? UIColor(hex: 0x3ea6ff) : Theme.card
        submitBtn.setTitleColor(ok ? .white : Theme.sub, for: .normal)
    }

    @objc private func textChanged() { refreshButton() }
    @objc private func cancelTap() {
        close()
        onCancel?()
    }
    @objc private func submitTap() {
        let txt = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !txt.isEmpty else { return }
        onSubmit?(txt)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        line.backgroundColor = Theme.text
        onFocus?(self)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        line.backgroundColor = Theme.line
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitTap()
        return false
    }
}

/// Bình luận hiện sẵn ngay trong trang xem (như YouTube): tiêu đề "N bình luận",
/// chọn Hàng đầu / Mới nhất, ô nhập & trả lời ngay tại chỗ, cuộn tới cuối trang thì tự tải thêm.
final class InlineComments: UIStackView, UITextViewDelegate {
    private let header = UIStackView()
    private let countLabel = UILabel()
    private let seg = UISegmentedControl(items: ["Hàng đầu", "Mới nhất"])
    private let composeBtn = UIButton(type: .system)
    private lazy var composeBox = InlineReplyBox(placeholder: "Viết bình luận…", submitTitle: "Bình luận")
    private let list = UIStackView()
    private let status = UILabel()
    private var videoId = ""
    private var pagers: [Int?] = [nil, nil]
    private var pager: Int?
    private var loading = false
    private var token = 0

    var onSeek: ((Double) -> Void)?
    var onPostComment: ((String, @escaping (String?) -> Void) -> Void)?
    var onPostReply: ((String, String, @escaping (Bool) -> Void) -> Void)?
    var onCommentAction: ((String, String, String, @escaping (Bool) -> Void) -> Void)?
    var onReplies: ((Int, [String: Any]) -> Void)?
    var onFocusInput: ((UIView) -> Void)?
    var onToast: ((String) -> Void)?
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

        composeBox.onCancel = { [weak self] in
            self?.composeBtn.isHidden = !Account.shared.signedIn || self?.pagers[0] == nil
            self?.onLayout?()
        }
        composeBox.onFocus = { [weak self] v in self?.onFocusInput?(v) }
        composeBox.onSubmit = { [weak self] text in
            guard let self = self else { return }
            self.composeBox.setBusy(true)
            self.onPostComment?(text) { [weak self] newId in
                guard let self = self else { return }
                self.composeBox.setBusy(false)
                if let newId = newId {
                    self.composeBox.close()
                    self.composeBtn.isHidden = !Account.shared.signedIn || self.pagers[0] == nil
                    self.prependLocalComment(text: text, id: newId)
                }
            }
        }
        addArrangedSubview(composeBox)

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

    @objc private func composeTap() {
        composeBtn.isHidden = true
        composeBox.open()
        onLayout?()
    }

    /// Mở bình luận của video mới (`top`/`latest`: mã trang của lõi).
    func reset(videoId: String, count: Double?, top: Int?, latest: Int?) {
        self.videoId = videoId
        token += 1
        loading = false
        composeBox.close()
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

    private func wire(_ row: CommentView) {
        row.body.delegate = self
        row.linkDelegate = self
        row.onLayout = { [weak self] in self?.onLayout?() }
        row.onPostReply = { [weak self] pid, text, done in
            self?.onPostReply?(pid, text, done)
        }
        row.onCommentAction = { [weak self] pid, cid, kind, done in
            self?.onCommentAction?(pid, cid, kind, done)
        }
        row.onFocusInput = { [weak self] v in self?.onFocusInput?(v) }
        row.onToast = { [weak self] msg in self?.onToast?(msg) }
    }

    func prependLocalComment(text: String, id: String = "") {
        let c: [String: Any] = [
            "id": id,
            "author": Account.shared.name ?? "Bạn",
            "avatar": Account.shared.avatar ?? "",
            "date": "vừa xong",
            "text": text,
            "replyCount": 0,
        ]
        let row = CommentView(c)
        wire(row)
        list.insertArrangedSubview(row, at: 0)
        status.isHidden = true
        onLayout?()
    }

    func clear() {
        token += 1
        composeBox.close()
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pager = nil
        status.text = "Đang tải bình luận…"
        countLabel.text = "Bình luận"
    }

    @objc private func switched() {
        token += 1
        loading = false
        composeBox.close()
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
                    self.wire(row)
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

/// Một bình luận: ảnh tròn, tên · thời gian, nội dung, nút Thích / Không thích / Phản hồi inline, phản hồi con.
final class CommentView: UIView {
    let avatar = UIImageView()
    private let headRow = UIStackView()
    private let pinIcon = UIImageView()
    let head = UILabel()
    let body = UITextView()

    private let actionRow = UIStackView()
    private let likeBtn = UIButton(type: .custom)
    private let likeLabel = UILabel()
    private let dislikeBtn = UIButton(type: .custom)
    private let heartView = UIImageView()
    private let replyBtn = UIButton(type: .system)

    private let bottomStack = UIStackView()
    private lazy var replyBox = InlineReplyBox(placeholder: "Viết phản hồi…", submitTitle: "Phản hồi")
    private let repliesToggleBtn = UIButton(type: .custom)
    private let replies = UIStackView()
    private let moreReplies = UIButton(type: .custom)

    var onPostReply: ((String, String, @escaping (Bool) -> Void) -> Void)?
    var onCommentAction: ((String, String, String, @escaping (Bool) -> Void) -> Void)?
    var onFocusInput: ((UIView) -> Void)?
    var onToast: ((String) -> Void)?
    var onLayout: (() -> Void)?
    weak var linkDelegate: UITextViewDelegate?
    weak var parentThread: CommentView?

    private let commentId: String
    private let parentId: String
    private let authorName: String
    private var likeCount: Int
    private var liked = false
    private var disliked = false
    private var busyAction = false

    private var replyPager: Int?
    private var replyCount = 0
    private var expanded = false
    private var loadingReplies = false
    private let indent: Bool

    init(_ c: [String: Any], indent: Bool = false, parentId: String? = nil) {
        self.indent = indent
        let cid = c["id"] as? String ?? ""
        self.commentId = cid
        self.parentId = (parentId?.isEmpty == false ? parentId! : cid)
        self.authorName = c["author"] as? String ?? ""
        self.likeCount = (c["likes"] as? NSNumber)?.intValue ?? 0
        super.init(frame: .zero)
        replyPager = c["replies"] as? Int

        avatar.clipsToBounds = true
        avatar.contentMode = .scaleAspectFill
        avatar.backgroundColor = VideoCell.color(for: c["authorId"] as? String ?? authorName)
        avatar.setRemote(Core.shared.imageURL(c["avatar"] as? String), maxPixel: 96)

        headRow.axis = .horizontal
        headRow.spacing = 4
        headRow.alignment = .center
        pinIcon.image = Icons.pin()
        pinIcon.tintColor = Theme.sub
        pinIcon.contentMode = .scaleAspectFit
        pinIcon.isHidden = c["pinned"] as? Bool != true
        pinIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        pinIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        head.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        head.textColor = Theme.sub
        head.numberOfLines = 1
        var h = authorName
        if c["byOwner"] as? Bool == true { h += " ✓" }
        if let d = c["date"] as? String, !d.isEmpty { h += " · \(d)" }
        head.text = h
        headRow.addArrangedSubview(pinIcon)
        headRow.addArrangedSubview(head)

        body.isEditable = false
        body.isScrollEnabled = false
        body.backgroundColor = .clear
        body.textContainerInset = .zero
        body.textContainer.lineFragmentPadding = 0
        body.linkTextAttributes = [.foregroundColor: Theme.accent]
        body.attributedText = linkify(c["text"] as? String ?? "", font: UIFont.systemFont(ofSize: 15), color: Theme.text, link: Theme.accent)

        actionRow.axis = .horizontal
        actionRow.spacing = 6
        actionRow.alignment = .center
        likeBtn.setImage(Icons.thumbUp(filled: false), for: .normal)
        likeBtn.tintColor = Theme.sub
        likeBtn.imageView?.contentMode = .scaleAspectFit
        likeBtn.imageEdgeInsets = UIEdgeInsets(top: 5, left: 4, bottom: 5, right: 4)
        likeBtn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        likeBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        likeBtn.addTarget(self, action: #selector(likeTap), for: .touchUpInside)

        likeLabel.font = UIFont.systemFont(ofSize: 12.5)
        likeLabel.textColor = Theme.sub

        dislikeBtn.setImage(Icons.thumbDown(filled: false), for: .normal)
        dislikeBtn.tintColor = Theme.sub
        dislikeBtn.imageView?.contentMode = .scaleAspectFit
        dislikeBtn.imageEdgeInsets = UIEdgeInsets(top: 5, left: 4, bottom: 5, right: 4)
        dislikeBtn.widthAnchor.constraint(equalToConstant: 28).isActive = true
        dislikeBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        dislikeBtn.addTarget(self, action: #selector(dislikeTap), for: .touchUpInside)

        heartView.image = Icons.heart(filled: true)
        heartView.tintColor = UIColor(hex: 0xff0033)
        heartView.contentMode = .scaleAspectFit
        heartView.isHidden = c["hearted"] as? Bool != true
        heartView.widthAnchor.constraint(equalToConstant: 15).isActive = true
        heartView.heightAnchor.constraint(equalToConstant: 15).isActive = true

        replyBtn.setTitle("Phản hồi", for: .normal)
        replyBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        replyBtn.setTitleColor(Theme.sub, for: .normal)
        replyBtn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        replyBtn.isHidden = !Account.shared.signedIn || self.parentId.isEmpty
        replyBtn.addTarget(self, action: #selector(replyTap), for: .touchUpInside)

        [likeBtn, likeLabel, dislikeBtn, heartView, replyBtn, UIView()].forEach { actionRow.addArrangedSubview($0) }

        replyCount = indent ? 0 : (c["replyCount"] as? NSNumber)?.intValue ?? 0
        repliesToggleBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        repliesToggleBtn.setTitleColor(UIColor(hex: 0x3ea6ff), for: .normal)
        repliesToggleBtn.contentHorizontalAlignment = .left
        repliesToggleBtn.contentEdgeInsets = UIEdgeInsets(top: 2, left: 0, bottom: 4, right: 0)
        repliesToggleBtn.isHidden = replyCount <= 0
        if replyCount > 0 {
            repliesToggleBtn.setTitle("▾ \(replyCount) phản hồi", for: .normal)
            repliesToggleBtn.addTarget(self, action: #selector(repliesTap), for: .touchUpInside)
        }

        replies.axis = .vertical
        replies.spacing = 0
        replies.isHidden = true
        replies.clipsToBounds = true

        moreReplies.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        moreReplies.setTitleColor(UIColor(hex: 0x3ea6ff), for: .normal)
        moreReplies.contentHorizontalAlignment = .left
        moreReplies.setTitle("↳ Hiện thêm phản hồi", for: .normal)
        moreReplies.addTarget(self, action: #selector(loadReplies), for: .touchUpInside)
        moreReplies.heightAnchor.constraint(equalToConstant: 32).isActive = true

        replyBox.onCancel = { [weak self] in self?.onLayout?() }
        replyBox.onFocus = { [weak self] v in self?.onFocusInput?(v) }
        replyBox.onSubmit = { [weak self] text in
            guard let self = self else { return }
            self.replyBox.setBusy(true)
            self.onPostReply?(self.parentId, text) { [weak self] ok in
                guard let self = self else { return }
                self.replyBox.setBusy(false)
                if ok {
                    self.replyBox.close()
                    if self.indent, let parent = self.parentThread {
                        parent.appendLocalReply(text: text)
                    } else {
                        self.appendLocalReply(text: text)
                    }
                }
            }
        }

        bottomStack.axis = .vertical
        bottomStack.spacing = 2
        bottomStack.addArrangedSubview(replyBox)
        if !indent {
            bottomStack.addArrangedSubview(repliesToggleBtn)
            bottomStack.addArrangedSubview(replies)
        }

        for v in [avatar, headRow, body, actionRow, bottomStack] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let size: CGFloat = indent ? 26 : 36
        avatar.layer.cornerRadius = size / 2
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor),
            avatar.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            avatar.widthAnchor.constraint(equalToConstant: size),
            avatar.heightAnchor.constraint(equalToConstant: size),
            headRow.topAnchor.constraint(equalTo: avatar.topAnchor),
            headRow.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            headRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: headRow.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: headRow.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            actionRow.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 4),
            actionRow.leadingAnchor.constraint(equalTo: headRow.leadingAnchor, constant: -4),
            actionRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            actionRow.heightAnchor.constraint(equalToConstant: 30),
            bottomStack.topAnchor.constraint(equalTo: actionRow.bottomAnchor, constant: 2),
            bottomStack.leadingAnchor.constraint(equalTo: headRow.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        refreshVotes()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refreshVotes() {
        likeBtn.setImage(Icons.thumbUp(filled: liked), for: .normal)
        likeBtn.tintColor = liked ? UIColor(hex: 0x3ea6ff) : Theme.sub
        dislikeBtn.setImage(Icons.thumbDown(filled: disliked), for: .normal)
        dislikeBtn.tintColor = disliked ? Theme.text : Theme.sub
        likeLabel.text = likeCount > 0 ? Fmt.count(Double(likeCount)) : ""
        likeLabel.textColor = liked ? UIColor(hex: 0x3ea6ff) : Theme.sub
    }

    @objc private func likeTap() {
        guard Account.shared.signedIn, !commentId.isEmpty else {
            onToast?("Đăng nhập để đánh giá bình luận")
            return
        }
        guard !busyAction else { return }
        busyAction = true
        let wasLiked = liked, wasDisliked = disliked, prevCount = likeCount
        let kind = liked ? "unlike" : "like"
        if liked {
            liked = false
            likeCount = max(0, likeCount - 1)
        } else {
            liked = true
            disliked = false
            likeCount += 1
        }
        refreshVotes()
        onCommentAction?(parentId, commentId, kind) { [weak self] ok in
            guard let self = self else { return }
            self.busyAction = false
            if !ok {
                self.liked = wasLiked
                self.disliked = wasDisliked
                self.likeCount = prevCount
                self.refreshVotes()
            }
        }
    }

    @objc private func dislikeTap() {
        guard Account.shared.signedIn, !commentId.isEmpty else {
            onToast?("Đăng nhập để đánh giá bình luận")
            return
        }
        guard !busyAction else { return }
        busyAction = true
        let wasLiked = liked, wasDisliked = disliked, prevCount = likeCount
        let kind = disliked ? "undislike" : "dislike"
        if disliked {
            disliked = false
        } else {
            disliked = true
            if liked {
                liked = false
                likeCount = max(0, likeCount - 1)
            }
        }
        refreshVotes()
        onCommentAction?(parentId, commentId, kind) { [weak self] ok in
            guard let self = self else { return }
            self.busyAction = false
            if !ok {
                self.liked = wasLiked
                self.disliked = wasDisliked
                self.likeCount = prevCount
                self.refreshVotes()
            }
        }
    }

    @objc private func replyTap() {
        if !replyBox.isHidden {
            replyBox.close()
            onLayout?()
            return
        }
        let prefill: String
        if indent && !authorName.isEmpty {
            prefill = authorName.hasPrefix("@") ? "\(authorName) " : "@\(authorName) "
        } else {
            prefill = ""
        }
        replyBox.open(prefill: prefill)
        onLayout?()
    }

    private func wireChild(_ row: CommentView) {
        row.body.delegate = linkDelegate
        row.linkDelegate = linkDelegate
        row.parentThread = self
        row.onLayout = onLayout
        row.onPostReply = onPostReply
        row.onCommentAction = onCommentAction
        row.onFocusInput = onFocusInput
        row.onToast = onToast
    }

    func appendLocalReply(text: String) {
        if !expanded {
            expanded = true
            replies.isHidden = false
            if replyCount > 0 {
                repliesToggleBtn.setTitle("▴ \(replyCount) phản hồi", for: .normal)
            }
        }
        let c: [String: Any] = [
            "id": "",
            "author": Account.shared.name ?? "Bạn",
            "avatar": Account.shared.avatar ?? "",
            "date": "vừa xong",
            "text": text,
            "replyCount": 0,
        ]
        let row = CommentView(c, indent: true, parentId: self.commentId)
        wireChild(row)
        replies.addArrangedSubview(row)
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        onLayout?()
    }

    @objc private func repliesTap() {
        expanded.toggle()
        repliesToggleBtn.setTitle((expanded ? "▴ " : "▾ ") + "\(replyCount) phản hồi", for: .normal)
        replies.isHidden = !expanded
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
                    let row = CommentView(c, indent: true, parentId: self.commentId)
                    self.wireChild(row)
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
