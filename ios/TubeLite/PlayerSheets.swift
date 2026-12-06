import UIKit

/// Một dòng trong bảng chọn tối kiểu YouTube.
struct DarkSheetItem {
    let icon: UIImage?
    let title: String
    let detail: String?
    let selected: Bool
    let hasDisclosure: Bool
    let dismissOnSelect: Bool
    let action: () -> Void

    init(icon: UIImage? = nil, title: String, detail: String? = nil, selected: Bool = false,
         hasDisclosure: Bool = false, dismissOnSelect: Bool = true, action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.selected = selected
        self.hasDisclosure = hasDisclosure
        self.dismissOnSelect = dismissOnSelect
        self.action = action
    }
}

/// Bảng cài đặt tối bo góc kiểu YouTube (hỗ trợ đi sâu sang trang con ngay trong cùng thẻ).
final class DarkSheetController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private let card = UIView()
    private let grabber = UIView()
    private let header = UIView()
    private let backBtn = UIButton(type: .custom)
    private let titleLabel = UILabel()
    private let headerLine = UIView()
    private let table = UITableView(frame: .zero, style: .plain)

    private var pages: [(title: String?, items: [DarkSheetItem])]
    private var curItems: [DarkSheetItem] { return pages.last?.items ?? [] }

    init(title: String? = nil, items: [DarkSheetItem]) {
        self.pages = [(title, items)]
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ items: [DarkSheetItem]) {
        pages = [(pages.first?.title, items)]
        if isViewLoaded { reloadCard(animated: false) }
    }

    func push(title: String, items: [DarkSheetItem]) {
        pages.append((title, items))
        reloadCard(animated: true)
    }

    func pop() {
        guard pages.count > 1 else { dismiss(animated: true); return }
        pages.removeLast()
        reloadCard(animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0, alpha: 0.55)
        let bgTap = UITapGestureRecognizer(target: self, action: #selector(closeTap))
        bgTap.delegate = self
        view.addGestureRecognizer(bgTap)

        card.backgroundColor = Theme.dark ? UIColor(hex: 0x212121) : Theme.card
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(closeTap))
        swipe.direction = .down
        card.addGestureRecognizer(swipe)
        view.addSubview(card)

        grabber.backgroundColor = UIColor(white: Theme.dark ? 1 : 0, alpha: 0.28)
        grabber.layer.cornerRadius = 2
        card.addSubview(grabber)

        let leftArrow = UIBezierPath()
        leftArrow.move(to: CGPoint(x: 11.5, y: 4)); leftArrow.addLine(to: CGPoint(x: 6, y: 9)); leftArrow.addLine(to: CGPoint(x: 11.5, y: 14))
        let backImg = UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { _ in
            UIColor.black.setStroke()
            leftArrow.lineWidth = 2; leftArrow.lineCapStyle = .round; leftArrow.lineJoinStyle = .round; leftArrow.stroke()
        }.withRenderingMode(.alwaysTemplate)
        backBtn.setImage(backImg, for: .normal)
        backBtn.tintColor = Theme.text
        backBtn.addTarget(self, action: #selector(backTap), for: .touchUpInside)
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .bold)
        titleLabel.textColor = Theme.text
        headerLine.backgroundColor = Theme.line
        [backBtn, titleLabel, headerLine].forEach { header.addSubview($0) }
        card.addSubview(header)

        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = 50
        table.dataSource = self
        table.delegate = self
        table.showsVerticalScrollIndicator = true
        table.indicatorStyle = Theme.dark ? .white : .black
        table.register(DarkSheetCell.self, forCellReuseIdentifier: "s")
        card.addSubview(table)

        reloadCard(animated: false)
    }

    private func reloadCard(animated: Bool) {
        let top = pages.last
        let hasBack = pages.count > 1
        let hasTitle = (top?.title?.isEmpty == false) || hasBack
        header.isHidden = !hasTitle
        backBtn.isHidden = !hasBack
        titleLabel.text = top?.title
        table.reloadData()
        if curItems.count > 0 {
            table.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
        }
        view.setNeedsLayout()
        if animated {
            UIView.animate(withDuration: 0.18) { self.view.layoutIfNeeded() }
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let b = view.bounds
        let safeBottom = view.safeAreaInsets.bottom
        let safeTop = view.safeAreaInsets.top
        let w = min(430, b.width - 28)
        let topPad: CGFloat = 14
        let hasHeader = !header.isHidden
        let headH: CGFloat = hasHeader ? 42 : 0
        let maxH = b.height - safeTop - safeBottom - 28
        let rowsH = CGFloat(curItems.count) * 50 + 8
        let totalH = min(maxH, topPad + headH + rowsH)
        let y = b.height - max(safeBottom, 16) - totalH
        card.frame = CGRect(x: (b.width - w) / 2, y: max(safeTop + 14, y), width: w, height: totalH)
        grabber.frame = CGRect(x: (w - 38) / 2, y: 7, width: 38, height: 4)
        if hasHeader {
            header.frame = CGRect(x: 0, y: topPad, width: w, height: headH)
            let left: CGFloat = backBtn.isHidden ? 16 : 44
            backBtn.frame = CGRect(x: 6, y: 2, width: 38, height: 38)
            titleLabel.frame = CGRect(x: left, y: 0, width: w - left - 16, height: headH - 1)
            headerLine.frame = CGRect(x: 0, y: headH - 1 / UIScreen.main.scale, width: w, height: 1 / UIScreen.main.scale)
        }
        let tableY = topPad + headH
        table.frame = CGRect(x: 0, y: tableY, width: w, height: max(0, totalH - tableY))
        table.isScrollEnabled = rowsH > (totalH - tableY)
    }

    @objc private func closeTap() { dismiss(animated: true) }
    @objc private func backTap() { pop() }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !card.frame.contains(touch.location(in: view))
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int { return curItems.count }

    func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = tv.dequeueReusableCell(withIdentifier: "s", for: ip) as! DarkSheetCell
        c.configure(curItems[ip.row])
        return c
    }

    func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let it = curItems[ip.row]
        if it.dismissOnSelect {
            dismiss(animated: true) { it.action() }
        } else {
            it.action()
        }
    }
}

private final class DarkSheetCell: UITableViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let chevronView = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        let sel = UIView()
        sel.backgroundColor = UIColor(white: Theme.dark ? 1 : 0, alpha: 0.08)
        selectedBackgroundView = sel

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Theme.text
        titleLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .medium)
        titleLabel.textColor = Theme.text
        detailLabel.font = UIFont.systemFont(ofSize: 14)
        detailLabel.textColor = Theme.sub
        detailLabel.textAlignment = .right
        chevronView.image = Icons.chevronRight()
        chevronView.tintColor = Theme.sub
        chevronView.contentMode = .scaleAspectFit
        [iconView, titleLabel, detailLabel, chevronView].forEach { contentView.addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: DarkSheetItem) {
        if let ic = item.icon {
            iconView.image = ic
            iconView.isHidden = false
        } else if item.selected {
            iconView.image = Icons.check()
            iconView.isHidden = false
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
        iconView.tintColor = item.selected ? UIColor(hex: 0x3ea6ff) : Theme.text
        titleLabel.text = item.title
        titleLabel.textColor = item.selected ? UIColor(hex: 0x3ea6ff) : Theme.text
        detailLabel.text = item.detail
        detailLabel.isHidden = item.detail?.isEmpty ?? true
        chevronView.isHidden = !item.hasDisclosure
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        let left: CGFloat = 16
        let hasIcon = !iconView.isHidden || titleLabel.textColor == UIColor(hex: 0x3ea6ff)
        iconView.frame = CGRect(x: left, y: (h - 22) / 2, width: 22, height: 22)
        var rightEdge = w - 16
        if !chevronView.isHidden {
            chevronView.frame = CGRect(x: rightEdge - 16, y: (h - 18) / 2, width: 16, height: 18)
            rightEdge = chevronView.frame.minX - 6
        }
        var detailW: CGFloat = 0
        if !detailLabel.isHidden {
            let ds = detailLabel.sizeThatFits(CGSize(width: w * 0.45, height: 24))
            detailW = min(ds.width, w * 0.45)
            detailLabel.frame = CGRect(x: rightEdge - detailW, y: (h - 22) / 2, width: detailW, height: 22)
            rightEdge = detailLabel.frame.minX - 10
        }
        let tx = iconView.image != nil || hasIcon ? (left + 36) : left
        titleLabel.frame = CGRect(x: tx, y: 0, width: max(0, rightEdge - tx), height: h)
    }
}

/// Bảng "Trong video này" (Phân cảnh & Bản chép lời) giống YouTube khi bấm chương / timestamp.
final class VideoContentsPanel: UIView, UITableViewDataSource, UITableViewDelegate {
    struct ChapterItem {
        let title: String
        let t: Double
    }

    struct CueItem {
        let t: Double
        let label: String
        let text: String
    }

    private let header = UIView()
    private let titleLabel = UILabel()
    private let closeBtn = UIButton(type: .custom)
    private let tabRow = UIView()
    private let chaptersTab = UIButton(type: .custom)
    private let transcriptTab = UIButton(type: .custom)
    private let sep = UIView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .white)

    private var videoId = ""
    private var chapters: [ChapterItem] = []
    private var cues: [CueItem] = []
    private var loadedTranscriptId: String?
    private var loadingTranscript = false
    private var transcriptError: String?
    private var selectedTab = 0 // 0 = Phân cảnh, 1 = Bản chép lời
    private var activeChapter = -1
    private var activeCue = -1

    var onSeek: ((Double) -> Void)?
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.bg
        layer.cornerRadius = 12
        layer.borderWidth = 1 / UIScreen.main.scale
        layer.borderColor = Theme.line.cgColor
        clipsToBounds = true

        titleLabel.text = "Trong video này"
        titleLabel.font = UIFont.systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = Theme.text
        closeBtn.setImage(Icons.close(), for: .normal)
        closeBtn.tintColor = Theme.text
        closeBtn.addTarget(self, action: #selector(closeTap), for: .touchUpInside)
        [titleLabel, closeBtn].forEach { header.addSubview($0) }
        addSubview(header)

        for (i, b) in [(0, chaptersTab), (1, transcriptTab)] {
            b.tag = i
            b.setTitle(i == 0 ? "Phân cảnh" : "Bản chép lời", for: .normal)
            b.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
            b.layer.cornerRadius = 15
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
            b.addTarget(self, action: #selector(tabTap(_:)), for: .touchUpInside)
            tabRow.addSubview(b)
        }
        addSubview(tabRow)

        sep.backgroundColor = Theme.line
        addSubview(sep)

        table.backgroundColor = Theme.bg
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.estimatedRowHeight = 70
        table.rowHeight = UITableView.automaticDimension
        table.indicatorStyle = Theme.dark ? .white : .black
        table.register(ChapterRowCell.self, forCellReuseIdentifier: "ch")
        table.register(TranscriptRowCell.self, forCellReuseIdentifier: "tr")
        addSubview(table)

        emptyLabel.font = UIFont.systemFont(ofSize: 14)
        emptyLabel.textColor = Theme.sub
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        spinner.hidesWhenStopped = true
        spinner.color = Theme.sub
        addSubview(spinner)
        updateTabStyles()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(videoId: String, chapters raw: [(title: String, t: Double)], currentTime: Double, preferTranscript: Bool = false) {
        if self.videoId != videoId {
            self.videoId = videoId
            self.cues = []
            self.loadedTranscriptId = nil
            self.loadingTranscript = false
            self.transcriptError = nil
        }
        self.chapters = raw.map { ChapterItem(title: $0.title, t: $0.t) }
        selectedTab = (preferTranscript || chapters.isEmpty) ? 1 : 0
        updateTabStyles()
        updateTime(currentTime)
        refreshContent()
    }

    func updateTime(_ t: Double) {
        let chIdx = chapters.lastIndex(where: { $0.t <= t + 0.5 }) ?? -1
        let cueIdx = cues.lastIndex(where: { $0.t <= t + 0.3 }) ?? -1
        let changed = (selectedTab == 0 && chIdx != activeChapter) || (selectedTab == 1 && cueIdx != activeCue)
        activeChapter = chIdx
        activeCue = cueIdx
        guard changed, !isHidden else { return }
        for cell in table.visibleCells {
            guard let ip = table.indexPath(for: cell) else { continue }
            if selectedTab == 0, let c = cell as? ChapterRowCell {
                c.setActive(ip.row == activeChapter)
            } else if selectedTab == 1, let c = cell as? TranscriptRowCell {
                c.setActive(ip.row == activeCue)
            }
        }
    }

    @objc private func closeTap() { onClose?() }

    @objc private func tabTap(_ b: UIButton) {
        guard selectedTab != b.tag else { return }
        selectedTab = b.tag
        updateTabStyles()
        refreshContent()
    }

    private func updateTabStyles() {
        for (i, b) in [(0, chaptersTab), (1, transcriptTab)] {
            let on = selectedTab == i
            b.backgroundColor = on ? Theme.text : Theme.card
            b.setTitleColor(on ? Theme.bg : Theme.text, for: .normal)
        }
        setNeedsLayout()
    }

    private func refreshContent() {
        if selectedTab == 0 {
            spinner.stopAnimating()
            emptyLabel.text = "Video này không có phân cảnh."
            emptyLabel.isHidden = !chapters.isEmpty
            table.reloadData()
            return
        }
        if loadedTranscriptId == videoId {
            spinner.stopAnimating()
            emptyLabel.text = transcriptError ?? "Video này không có bản chép lời."
            emptyLabel.isHidden = !cues.isEmpty
            table.reloadData()
            return
        }
        table.reloadData()
        loadTranscript()
    }

    private func loadTranscript() {
        guard !loadingTranscript, !videoId.isEmpty else { return }
        loadingTranscript = true
        let id = videoId
        emptyLabel.isHidden = true
        spinner.startAnimating()
        Core.shared.call("transcript", ["id": id, "format": "txt"]) { [weak self] r in
            guard let self = self, self.videoId == id else { return }
            self.loadingTranscript = false
            self.spinner.stopAnimating()
            self.loadedTranscriptId = id
            switch r {
            case .success(let v):
                let d = v as? [String: Any] ?? [:]
                let rawCues = d["cues"] as? [[String: Any]] ?? []
                self.cues = rawCues.compactMap { c in
                    guard let text = c["text"] as? String, !text.isEmpty else { return nil }
                    let t = (c["t"] as? NSNumber)?.doubleValue ?? 0
                    let label = c["label"] as? String ?? Fmt.duration(t)
                    return CueItem(t: t, label: label, text: text)
                }
                self.transcriptError = nil
            case .failure(let e):
                self.cues = []
                self.transcriptError = e.message
            }
            if self.selectedTab == 1 {
                self.emptyLabel.text = self.transcriptError ?? "Video này không có bản chép lời."
                self.emptyLabel.isHidden = !self.cues.isEmpty
                self.table.reloadData()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        header.frame = CGRect(x: 0, y: 0, width: w, height: 46)
        closeBtn.frame = CGRect(x: w - 44, y: 3, width: 40, height: 40)
        titleLabel.frame = CGRect(x: 14, y: 0, width: max(0, closeBtn.frame.minX - 18), height: 46)

        tabRow.frame = CGRect(x: 0, y: 46, width: w, height: 38)
        chaptersTab.sizeToFit()
        transcriptTab.sizeToFit()
        chaptersTab.frame = CGRect(x: 14, y: 3, width: chaptersTab.bounds.width, height: 30)
        transcriptTab.frame = CGRect(x: chaptersTab.frame.maxX + 8, y: 3, width: transcriptTab.bounds.width, height: 30)

        let top = tabRow.frame.maxY + 4
        sep.frame = CGRect(x: 0, y: top, width: w, height: 1 / UIScreen.main.scale)
        table.frame = CGRect(x: 0, y: sep.frame.maxY, width: w, height: max(0, h - sep.frame.maxY))
        spinner.center = CGPoint(x: table.frame.midX, y: table.frame.midY)
        let lw = max(0, w - 32)
        let ls = emptyLabel.sizeThatFits(CGSize(width: lw, height: 200))
        emptyLabel.frame = CGRect(x: 16, y: table.frame.midY - ls.height / 2, width: lw, height: ls.height)
    }

    func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        return selectedTab == 0 ? chapters.count : cues.count
    }

    func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        if selectedTab == 0 {
            let c = tv.dequeueReusableCell(withIdentifier: "ch", for: ip) as! ChapterRowCell
            let ch = chapters[ip.row]
            c.configure(videoId: videoId, title: ch.title, time: ch.t < 1 ? "0:00" : Fmt.duration(ch.t), active: ip.row == activeChapter)
            return c
        }
        let c = tv.dequeueReusableCell(withIdentifier: "tr", for: ip) as! TranscriptRowCell
        let cue = cues[ip.row]
        c.configure(label: cue.label, text: cue.text, active: ip.row == activeCue)
        return c
    }

    func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let t = selectedTab == 0 ? chapters[ip.row].t : cues[ip.row].t
        onSeek?(t)
    }
}

private final class ChapterRowCell: UITableViewCell {
    private let thumb = UIImageView()
    private let titleLabel = UILabel()
    private let timePill = PaddedLabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let sel = UIView()
        sel.backgroundColor = Theme.card
        selectedBackgroundView = sel

        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.layer.cornerRadius = 6
        thumb.backgroundColor = Theme.card
        titleLabel.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = Theme.text
        titleLabel.numberOfLines = 2
        timePill.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        timePill.textColor = UIColor(hex: 0x3ea6ff)
        timePill.backgroundColor = Theme.dark ? UIColor(hex: 0x263850) : UIColor(hex: 0xdff0ff)
        timePill.layer.cornerRadius = 4
        timePill.clipsToBounds = true
        timePill.inset = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)

        for v in [thumb, titleLabel, timePill] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            thumb.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            thumb.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            thumb.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8),
            thumb.widthAnchor.constraint(equalToConstant: 96),
            thumb.heightAnchor.constraint(equalToConstant: 54),
            titleLabel.topAnchor.constraint(equalTo: thumb.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            timePill.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            timePill.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            timePill.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(videoId: String, title: String, time: String, active: Bool) {
        thumb.setRemote(Core.shared.thumbURL(videoId), maxPixel: 240)
        titleLabel.text = title
        timePill.text = time
        setActive(active)
    }

    func setActive(_ active: Bool) {
        backgroundColor = active ? Theme.card : Theme.bg
    }
}

private final class TranscriptRowCell: UITableViewCell {
    private let timePill = PaddedLabel()
    private let lineLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let sel = UIView()
        sel.backgroundColor = Theme.card
        selectedBackgroundView = sel

        timePill.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        timePill.textColor = UIColor(hex: 0x3ea6ff)
        timePill.backgroundColor = Theme.dark ? UIColor(hex: 0x263850) : UIColor(hex: 0xdff0ff)
        timePill.layer.cornerRadius = 4
        timePill.clipsToBounds = true
        timePill.inset = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        timePill.setContentHuggingPriority(.required, for: .horizontal)
        timePill.setContentCompressionResistancePriority(.required, for: .horizontal)

        lineLabel.font = UIFont.systemFont(ofSize: 14)
        lineLabel.textColor = Theme.text
        lineLabel.numberOfLines = 0

        for v in [timePill, lineLabel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(v)
        }
        NSLayoutConstraint.activate([
            timePill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            timePill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            lineLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),
            lineLabel.leadingAnchor.constraint(equalTo: timePill.trailingAnchor, constant: 10),
            lineLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            lineLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(label: String, text: String, active: Bool) {
        timePill.text = label
        lineLabel.text = text
        setActive(active)
    }

    func setActive(_ active: Bool) {
        backgroundColor = active ? Theme.card : Theme.bg
    }
}
