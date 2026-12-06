import UIKit

/// Ô video kiểu YouTube trên iPad: ảnh bìa bo góc, bên dưới là ảnh đại diện kênh tròn,
/// tiêu đề hai dòng, "kênh · lượt xem · thời gian" và nút ⋮ ở góc phải.
final class VideoCell: UICollectionViewCell {
    static let reuse = "VideoCell"
    let thumb = UIImageView()
    let durationLabel = PaddedLabel()
    let progress = UIView()
    let avatar = UIImageView()
    let initial = UILabel()
    let titleLabel = UILabel()
    let channelLabel = UILabel()
    let metaLabel = UILabel()
    let moreButton = UIButton(type: .custom)
    var onMore: ((UIView) -> Void)?
    private var progressValue: CGFloat = 0
    private var showAvatar = true

    static let avatarSize: CGFloat = 36

    static func height(forWidth w: CGFloat) -> CGFloat {
        return round(w * 9 / 16) + 12 + 40 + 4 + 34 + 14
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.backgroundColor = Theme.card
        thumb.layer.cornerRadius = 12
        durationLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.backgroundColor = UIColor(white: 0, alpha: 0.8)
        durationLabel.layer.cornerRadius = 4
        durationLabel.clipsToBounds = true
        progress.backgroundColor = Theme.accent
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = VideoCell.avatarSize / 2
        initial.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        initial.textColor = .white
        initial.textAlignment = .center
        avatar.addSubview(initial)
        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        titleLabel.numberOfLines = 2
        channelLabel.font = UIFont.systemFont(ofSize: 13)
        metaLabel.font = UIFont.systemFont(ofSize: 13)
        metaLabel.numberOfLines = 1
        moreButton.setImage(Icons.more(), for: .normal)
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        [thumb, avatar, titleLabel, channelLabel, metaLabel, moreButton].forEach { contentView.addSubview($0) }
        thumb.addSubview(durationLabel)
        thumb.addSubview(progress)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func moreTapped() { onMore?(moreButton) }

    private var isChannel = false
    private var currentVideo: Video?

    func configure(_ v: Video) {
        currentVideo = v
        isChannel = v.isChannel
        backgroundColor = .clear
        thumb.backgroundColor = Theme.card
        titleLabel.textColor = Theme.text
        channelLabel.textColor = Theme.sub
        metaLabel.textColor = Theme.sub
        moreButton.tintColor = Theme.text
        thumb.contentMode = .scaleAspectFill
        showAvatar = !v.isChannel
        let name = v.channel ?? ""
        initial.text = name.first.map { String($0).uppercased() }
        configureImages(v)
        if avatar.image == nil {
            avatar.backgroundColor = VideoCell.color(for: v.channelId ?? name)
            initial.isHidden = false
        }
        avatar.isHidden = !showAvatar
        titleLabel.text = v.title
        titleLabel.textAlignment = v.isChannel ? .center : .natural
        channelLabel.textAlignment = titleLabel.textAlignment
        metaLabel.textAlignment = titleLabel.textAlignment
        if v.isChannel {
            channelLabel.text = v.subscribers.map { Fmt.subscribers($0) } ?? "Kênh"
            metaLabel.text = ""
        } else {
            channelLabel.text = v.channel
            metaLabel.text = v.meta
        }
        if v.isPlaylist {
            durationLabel.text = "☰ " + (v.count.map { "\(Int($0)) video" } ?? "Playlist")
            durationLabel.backgroundColor = UIColor(white: 0, alpha: 0.8)
        } else if v.short == true {
            durationLabel.text = "SHORTS"
            durationLabel.backgroundColor = Theme.accent
        } else {
            durationLabel.text = v.live ? "● TRỰC TIẾP" : Fmt.duration(v.duration)
            durationLabel.backgroundColor = v.live ? UIColor(hex: 0xcc0000) : UIColor(white: 0, alpha: 0.8)
        }
        durationLabel.isHidden = v.isChannel || (durationLabel.text?.isEmpty ?? true)
        moreButton.isHidden = v.isChannel
        progress.backgroundColor = Theme.accent
        if v.isVideo, let h = Library.shared.position(of: v.id), h.position > 10 {
            progressValue = CGFloat(h.progress)
        } else {
            progressValue = 0
        }
        setNeedsLayout()
    }

    private func configureImages(_ v: Video) {
        if v.isChannel {
            thumb.setRemote(Core.shared.imageURL(v.avatar), maxPixel: 640)
        } else if v.isPlaylist {
            thumb.setRemote(Core.shared.imageURL(v.thumb), fallback: nil, maxPixel: 640)
        } else if let t = v.dearrowTime {
            thumb.setRemote(Core.shared.local("/dthumb/\(v.id)?t=\(t)"), fallback: Core.shared.thumbURL(v.id), maxPixel: 640)
        } else {
            thumb.setRemote(Core.shared.thumbURL(v.id), maxPixel: 640)
        }
        let loaded: (Bool) -> Void = { [weak self] ok in
            guard ok, let self = self else { return }
            self.initial.isHidden = true
            self.avatar.backgroundColor = .clear
        }
        if showAvatar, !v.isChannel, let a = v.avatar, !a.isEmpty {
            avatar.setRemote(Core.shared.imageURL(a), maxPixel: 96, done: loaded)
        } else if showAvatar, let c = v.channelId, !c.isEmpty,
                  let enc = c.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@_-."))) {
            avatar.setRemote(Core.shared.local("/cavatar/\(enc)"), maxPixel: 96, done: loaded)
        } else {
            avatar.cancelRemote()
            avatar.image = nil
        }
    }

    func retryMissingImages() {
        guard let v = currentVideo else { return }
        if (thumb.image == nil && !thumb.isLoadingRemote) || (showAvatar && avatar.image == nil && !avatar.isLoadingRemote) {
            configureImages(v)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentVideo = nil
        thumb.cancelRemote()
        avatar.cancelRemote()
        avatar.image = nil
        onMore = nil
    }

    static func color(for key: String) -> UIColor {
        let palette: [UInt32] = [0x5c6bc0, 0x26a69a, 0xef6c00, 0x8e24aa, 0x43a047, 0xd81b60, 0x1e88e5, 0x6d4c41]
        var h: UInt32 = 0
        for u in key.unicodeScalars { h = h &* 31 &+ u.value }
        return UIColor(hex: palette[Int(h % UInt32(palette.count))])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let th = round(w * 9 / 16)
        if isChannel {
            let d = th - 8
            thumb.frame = CGRect(x: (w - d) / 2, y: 4, width: d, height: d)
            thumb.layer.cornerRadius = d / 2
        } else {
            thumb.frame = CGRect(x: 0, y: 0, width: w, height: th)
            thumb.layer.cornerRadius = 12
        }
        durationLabel.sizeToFit()
        let ds = durationLabel.bounds.size
        let tw = thumb.bounds.width
        durationLabel.frame = CGRect(x: tw - ds.width - 8, y: th - ds.height - 8, width: ds.width, height: ds.height)
        progress.isHidden = progressValue <= 0 || isChannel
        progress.frame = CGRect(x: 0, y: th - 4, width: tw * progressValue, height: 4)
        if isChannel {
            let tsize = titleLabel.sizeThatFits(CGSize(width: w, height: 40))
            titleLabel.frame = CGRect(x: 0, y: th + 12, width: w, height: min(tsize.height, 40))
            channelLabel.frame = CGRect(x: 0, y: titleLabel.frame.maxY + 4, width: w, height: 17)
            metaLabel.frame = .zero
            return
        }
        let a = VideoCell.avatarSize
        avatar.frame = CGRect(x: 0, y: th + 12, width: a, height: a)
        initial.frame = avatar.bounds
        let x = a + 12
        let mw: CGFloat = 28
        let tw2 = w - x - mw
        let tsize = titleLabel.sizeThatFits(CGSize(width: tw2, height: 40))
        titleLabel.frame = CGRect(x: x, y: th + 11, width: tw2, height: min(tsize.height, 40))
        moreButton.frame = CGRect(x: w - mw, y: th + 6, width: mw, height: 32)
        channelLabel.frame = CGRect(x: x, y: titleLabel.frame.maxY + 3, width: tw2, height: 17)
        metaLabel.frame = CGRect(x: x, y: channelLabel.frame.maxY, width: tw2, height: 17)
    }
}

final class PaddedLabel: UILabel {
    var inset = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let s = super.sizeThatFits(size)
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }
}
