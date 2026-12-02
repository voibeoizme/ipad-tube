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

    func configure(_ v: Video) {
        thumb.setRemote(Core.shared.thumbURL(v.id))
        titleLabel.text = v.title
        channelLabel.text = v.channel
        metaLabel.text = v.meta
        durationLabel.text = v.live ? "TRỰC TIẾP" : Fmt.duration(v.duration)
        durationLabel.backgroundColor = v.live ? Theme.accent : UIColor(white: 0, alpha: 0.75)
        durationLabel.isHidden = durationLabel.text?.isEmpty ?? true
        if let h = Library.shared.position(of: v.id), h.position > 10 {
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
        thumb.frame = CGRect(x: 0, y: 0, width: w, height: th)
        durationLabel.sizeToFit()
        let ds = durationLabel.bounds.size
        durationLabel.frame = CGRect(x: w - ds.width - 6, y: th - ds.height - 6, width: ds.width, height: ds.height)
        progress.isHidden = progressValue <= 0
        progress.frame = CGRect(x: 0, y: th - 4, width: w * progressValue, height: 4)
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
