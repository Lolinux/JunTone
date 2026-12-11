import AppKit

@MainActor
final class LibraryHeaderCell: NSTableHeaderCell {
    private let inset: CGFloat
    init(_ title: String, inset: CGFloat) { self.inset = inset; super.init(textCell: title) }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue, attributes: [.font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        let height = title.size().height
        title.draw(in: NSRect(x: cellFrame.minX + inset, y: cellFrame.midY - height / 2, width: max(0, cellFrame.width - inset - 16), height: height))
    }
}

@MainActor
final class LibraryTextCell: NSTableCellView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13); label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = label; addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColor()
    }
    convenience init() { self.init(frame: .zero) }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ title: String) { textField?.stringValue = title; toolTip = title }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() { textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor }
}

@MainActor
final class LibrarySongCell: NSTableCellView {
    private let marker = NSImageView()
    private let subtitle = NSTextField(labelWithString: "")
    private var artwork: Data?
    private var configured = false
    private var available = true
    override init(frame: NSRect) {
        super.init(frame: frame)
        let cover = NSImageView()
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true; cover.layer?.cornerRadius = 5; cover.layer?.masksToBounds = true
        imageView = cover
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 13); title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = title
        subtitle.font = .systemFont(ofSize: 11); subtitle.lineBreakMode = .byTruncatingTail
        let labels = NSStackView(views: [title, subtitle])
        labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 2
        marker.imageScaling = .scaleProportionallyDown
        for view in [marker, cover, labels] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            marker.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            marker.centerYAnchor.constraint(equalTo: centerYAnchor),
            marker.widthAnchor.constraint(equalToConstant: 14), marker.heightAnchor.constraint(equalToConstant: 14),
            cover.leadingAnchor.constraint(equalTo: marker.trailingAnchor, constant: 8),
            cover.widthAnchor.constraint(equalToConstant: 28), cover.heightAnchor.constraint(equalToConstant: 28),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColor()
    }
    convenience init() { self.init(frame: .zero) }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ row: LibraryTableRow, size: CGFloat = 13) {
        textField?.font = .systemFont(ofSize: size)
        subtitle.font = .systemFont(ofSize: size - 2)
        available = row.state.canPlay
        textField?.stringValue = row.title
        subtitle.stringValue = available ? "" : row.state.title
        subtitle.isHidden = available
        if !configured || artwork != row.metadata.artwork {
            artwork = row.metadata.artwork
            let image = artwork.flatMap(NSImage.init(data:))
            imageView?.image = image ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: "暂无专辑封面")
            imageView?.setAccessibilityLabel(image == nil ? "暂无专辑封面" : "专辑封面")
        }
        configured = true; toolTip = row.title; updateColor()
    }
    func setMarker(current: Bool, state: PlaybackState) {
        marker.isHidden = !current
        let indicator = PlaybackIndicator(state: state)
        marker.image = current ? NSImage(systemSymbolName: indicator.symbol, accessibilityDescription: indicator.label) : nil
        marker.toolTip = current ? indicator.label : nil
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() {
        let selected = backgroundStyle == .emphasized
        textField?.textColor = selected ? .alternateSelectedControlTextColor : available ? .labelColor : .secondaryLabelColor
        subtitle.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        marker.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor
    }
}
