import UIKit

final class VideoCell: UICollectionViewCell {
    static let reuse = "VideoCell"
    let thumb = UIImageView()
    let durationLabel = PaddedLabel()
    let progress = UIView()
    let titleLabel = UILabel()
    let channelLabel = UILabel()
    let metaLabel = UILabel()
    private var progressValue: CGFloat = 0

    static func height(forWidth w: CGFloat) -> CGFloat {
        return round(w * 9 / 16) + 8 + 38 + 4 + 16 + 16 + 10
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.backgroundColor = Theme.card
        thumb.layer.cornerRadius = 8
        durationLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.backgroundColor = UIColor(white: 0, alpha: 0.75)
        durationLabel.layer.cornerRadius = 4
        durationLabel.clipsToBounds = true
        progress.backgroundColor = Theme.accent
        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = Theme.text
        titleLabel.numberOfLines = 2
        channelLabel.font = UIFont.systemFont(ofSize: 13)
        channelLabel.textColor = Theme.sub
        metaLabel.font = UIFont.systemFont(ofSize: 13)
        metaLabel.textColor = Theme.sub
        [thumb, titleLabel, channelLabel, metaLabel].forEach { contentView.addSubview($0) }
        thumb.addSubview(durationLabel)
        thumb.addSubview(progress)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isChannel = false

    func configure(_ v: Video) {
        isChannel = v.isChannel
        backgroundColor = .clear
        thumb.backgroundColor = Theme.card
        titleLabel.textColor = Theme.text
        channelLabel.textColor = Theme.sub
        metaLabel.textColor = Theme.sub
        if v.isChannel {
            thumb.contentMode = .scaleAspectFill
            thumb.setRemote(Core.shared.imageURL(v.avatar))
        } else if v.isPlaylist {
            thumb.contentMode = .scaleAspectFill
            thumb.setRemote(Core.shared.imageURL(v.thumb), fallback: nil)
        } else if let t = v.dearrowTime {
            thumb.contentMode = .scaleAspectFill
            thumb.setRemote(Core.shared.local("/dthumb/\(v.id)?t=\(t)"), fallback: Core.shared.thumbURL(v.id))
        } else {
            thumb.contentMode = .scaleAspectFill
            thumb.setRemote(Core.shared.thumbURL(v.id))
        }
        titleLabel.text = v.title
        titleLabel.textAlignment = v.isChannel ? .center : .natural
        channelLabel.textAlignment = titleLabel.textAlignment
        metaLabel.textAlignment = titleLabel.textAlignment
        channelLabel.text = v.isChannel ? (v.subscribers.map { Fmt.subscribers($0) } ?? "Kênh") : v.channel
        metaLabel.text = v.isChannel ? "" : v.meta
        if v.isPlaylist {
            durationLabel.text = "☰ " + (v.count.map { "\(Int($0))" } ?? "Playlist")
            durationLabel.backgroundColor = UIColor(white: 0, alpha: 0.75)
        } else if v.short == true {
            durationLabel.text = "SHORTS"
            durationLabel.backgroundColor = Theme.accent
        } else {
            durationLabel.text = v.live ? "TRỰC TIẾP" : Fmt.duration(v.duration)
            durationLabel.backgroundColor = v.live ? Theme.accent : UIColor(white: 0, alpha: 0.75)
        }
        durationLabel.isHidden = v.isChannel || (durationLabel.text?.isEmpty ?? true)
        progress.backgroundColor = Theme.accent
        if v.isVideo, let h = Library.shared.position(of: v.id), h.position > 10 {
            progressValue = CGFloat(h.progress)
        } else {
            progressValue = 0
        }
        setNeedsLayout()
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
            thumb.layer.cornerRadius = 8
        }
        durationLabel.sizeToFit()
        let ds = durationLabel.bounds.size
        let tw = thumb.bounds.width
        durationLabel.frame = CGRect(x: tw - ds.width - 6, y: th - ds.height - 6, width: ds.width, height: ds.height)
        progress.isHidden = progressValue <= 0 || isChannel
        progress.frame = CGRect(x: 0, y: th - 4, width: tw * progressValue, height: 4)
        let tsize = titleLabel.sizeThatFits(CGSize(width: w, height: 40))
        titleLabel.frame = CGRect(x: 0, y: th + 8, width: w, height: min(tsize.height, 40))
        channelLabel.frame = CGRect(x: 0, y: titleLabel.frame.maxY + 4, width: w, height: 16)
        metaLabel.frame = CGRect(x: 0, y: channelLabel.frame.maxY, width: w, height: 16)
    }
}

final class PaddedLabel: UILabel {
    var inset = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let s = super.sizeThatFits(size)
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }
}
