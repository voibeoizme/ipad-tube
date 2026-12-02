import UIKit

/// Bình luận: Hàng đầu / Mới nhất, bấm để xem trả lời, bấm mốc thời gian để tua.
final class CommentsController: UITableViewController, UITextViewDelegate {
    private let pagers: [Int?]
    private var pager: Int?
    private var comments: [[String: Any]] = []
    private var loading = false
    private let seg = UISegmentedControl(items: ["Hàng đầu", "Mới nhất"])
    private let isReplies: Bool
    var onSeek: ((Double) -> Void)?

    init(top: Int, latest: Int?) {
        pagers = [top, latest]
        isReplies = false
        super.init(style: .plain)
        title = "Bình luận"
    }

    init(replies: Int, parent: [String: Any]) {
        pagers = [replies]
        isReplies = true
        super.init(style: .plain)
        comments = [parent]
        title = "Trả lời"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = Theme.bg
        tableView.separatorColor = Theme.line
        tableView.estimatedRowHeight = 90
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(CommentCell.self, forCellReuseIdentifier: "c")
        tableView.tableFooterView = UIView()
        if !isReplies && pagers.count > 1 && pagers[1] != nil {
            seg.selectedSegmentIndex = 0
            seg.addTarget(self, action: #selector(switched), for: .valueChanged)
            navigationItem.titleView = seg
        }
        pager = pagers[0]
        loadMore()
    }

    @objc private func switched() {
        comments = []
        tableView.reloadData()
        pager = pagers[seg.selectedSegmentIndex]
        loadMore()
    }

    private func loadMore() {
        guard let p = pager, !loading else { return }
        loading = true
        let which = seg.selectedSegmentIndex
        Core.shared.call("more", ["pager": p]) { [weak self] r in
            guard let self = self else { return }
            self.loading = false
            guard self.isReplies || which == self.seg.selectedSegmentIndex || self.pagers.count == 1 else { return }
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                self.pager = d["pager"] as? Int
                let blocked = Library.shared
                let list = (d["items"] as? [[String: Any]] ?? []).filter { !blocked.isBlocked(channelId: $0["authorId"] as? String) }
                self.comments += list
                self.tableView.reloadData()
                if self.comments.isEmpty {
                    self.tableView.backgroundView = self.label(self.pager == nil ? "Chưa có bình luận." : "")
                    if self.pager != nil { self.loadMore() }
                } else {
                    self.tableView.backgroundView = nil
                }
            case .failure(let e):
                if self.comments.isEmpty { self.tableView.backgroundView = self.label(e.message) } else { toast(self, e.message) }
            }
        }
    }

    private func label(_ t: String) -> UILabel {
        let l = UILabel()
        l.text = t
        l.numberOfLines = 0
        l.textAlignment = .center
        l.textColor = Theme.sub
        return l
    }

    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return comments.count }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = tv.dequeueReusableCell(withIdentifier: "c", for: ip) as! CommentCell
        c.configure(comments[ip.row], indent: isReplies && ip.row > 0)
        c.body.delegate = self
        return c
    }

    override func tableView(_ tv: UITableView, willDisplay cell: UITableViewCell, forRowAt ip: IndexPath) {
        if ip.row >= comments.count - 5 { loadMore() }
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let c = comments[ip.row]
        guard !(isReplies && ip.row == 0), let r = c["replies"] as? Int else { return }
        let vc = CommentsController(replies: r, parent: c)
        vc.onSeek = onSeek
        navigationController?.pushViewController(vc, animated: true)
    }

    func textView(_ textView: UITextView, shouldInteractWith url: URL, in range: NSRange, interaction: UITextItemInteraction) -> Bool {
        if url.scheme == "tube-seek", let t = Double(url.host ?? "") {
            onSeek?(t)
            if let w = navigationController?.viewControllers.last(where: { $0 is WatchController }) {
                navigationController?.popToViewController(w, animated: true)
            }
            return false
        }
        return true
    }
}

final class CommentCell: UITableViewCell {
    let avatar = UIImageView()
    let head = UILabel()
    let body = UITextView()
    let foot = UILabel()
    private var leftC: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.bg
        let sel = UIView()
        sel.backgroundColor = Theme.card
        selectedBackgroundView = sel
        avatar.layer.cornerRadius = 18
        avatar.clipsToBounds = true
        avatar.backgroundColor = Theme.card
        head.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        head.textColor = Theme.sub
        body.isEditable = false
        body.isScrollEnabled = false
        body.backgroundColor = .clear
        body.textContainerInset = .zero
        body.textContainer.lineFragmentPadding = 0
        foot.font = UIFont.systemFont(ofSize: 13)
        foot.textColor = Theme.sub
        for v in [avatar, head, body, foot] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        leftC = avatar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        NSLayoutConstraint.activate([
            leftC,
            avatar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            avatar.widthAnchor.constraint(equalToConstant: 36),
            avatar.heightAnchor.constraint(equalToConstant: 36),
            head.topAnchor.constraint(equalTo: avatar.topAnchor),
            head.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            head.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            foot.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 6),
            foot.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: head.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ c: [String: Any], indent: Bool) {
        leftC.constant = indent ? 52 : 16
        avatar.setRemote(Core.shared.imageURL(c["avatar"] as? String))
        var h = c["author"] as? String ?? ""
        if c["byOwner"] as? Bool == true { h += " ✓" }
        if let d = c["date"] as? String, !d.isEmpty { h += " · \(d)" }
        if c["pinned"] as? Bool == true { h = "📌 " + h }
        head.text = h
        body.linkTextAttributes = [.foregroundColor: Theme.accent]
        body.attributedText = linkify(c["text"] as? String ?? "", font: UIFont.systemFont(ofSize: 15), color: Theme.text, link: Theme.accent)
        var f: [String] = []
        if let l = (c["likes"] as? NSNumber)?.doubleValue, l > 0 { f.append("👍 \(Fmt.count(l))") }
        if c["hearted"] as? Bool == true { f.append("❤︎") }
        if let r = (c["replyCount"] as? NSNumber)?.intValue, r > 0, !indent { f.append("💬 \(r) trả lời ›") }
        foot.text = f.joined(separator: "   ")
        foot.isHidden = f.isEmpty
    }
}
