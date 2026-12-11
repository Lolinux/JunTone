import AppKit

/// Header labels share the same leading edge as the text below them, including
/// the artwork gutter in the title column.
@MainActor
final class PlaylistHeaderCell: NSTableHeaderCell {
    private let leadingInset: CGFloat
    init(_ title: String, leadingInset: CGFloat) {
        self.leadingInset = leadingInset
        super.init(textCell: title)
        font = .systemFont(ofSize: 12, weight: .medium)
        lineBreakMode = .byTruncatingTail
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: stringValue, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ])
        let height = title.size().height
        title.draw(in: NSRect(x: cellFrame.minX + leadingInset, y: cellFrame.midY - height / 2,
                              width: max(0, cellFrame.width - leadingInset - 6), height: height))
    }
}

/// Native backgroundStyle propagation keeps selected text readable in both
/// active and inactive windows; row content does not take over mouse events.
@MainActor
final class PlaylistTextCell: NSTableCellView {
    private let secondary: Bool
    init(_ title: String, secondary: Bool = true, size: CGFloat = 13) {
        self.secondary = secondary
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: size)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = label
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColor()
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() {
        textField?.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : secondary ? .secondaryLabelColor : .labelColor
    }
}

@MainActor
final class PlaylistPositionCell: NSTableCellView {
    private let symbol = NSImageView()
    private let isCurrent: Bool
    init(position: Int, current: Bool, state: PlaybackState, size: CGFloat = 13) {
        isCurrent = current
        super.init(frame: .zero)
        if current {
            let indicator = PlaybackIndicator(state: state)
            symbol.image = NSImage(systemSymbolName: indicator.symbol, accessibilityDescription: "第 \(position) 首，\(indicator.label)")
            symbol.toolTip = indicator.label
            symbol.imageScaling = .scaleProportionallyDown
            addSubview(symbol)
            symbol.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                symbol.centerXAnchor.constraint(equalTo: centerXAnchor),
                symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
                symbol.widthAnchor.constraint(equalToConstant: 14),
                symbol.heightAnchor.constraint(equalToConstant: 14)
            ])
        } else {
            let label = NSTextField(labelWithString: "\(position)")
            label.font = .monospacedDigitSystemFont(ofSize: size - 2, weight: .regular)
            label.alignment = .center
            textField = label
            addSubview(label)
            label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
        updateColor()
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() {
        let selected = backgroundStyle == .emphasized
        textField?.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        if isCurrent { symbol.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor }
    }
}

@MainActor
final class PlaylistSongCell: NSTableCellView {
    private let subtitle = NSTextField(labelWithString: "")
    private let available: Bool
    init(_ row: PlaylistRow, size: CGFloat = 13) {
        available = row.state.canPlay
        super.init(frame: .zero)
        let cover = NSImageView()
        let artwork = row.metadata.artwork.flatMap(NSImage.init(data:))
        cover.image = artwork ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: "暂无专辑封面")
        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.wantsLayer = true
        cover.layer?.cornerRadius = 5
        cover.layer?.masksToBounds = true
        cover.setAccessibilityLabel(artwork == nil ? "暂无专辑封面" : "专辑封面")
        imageView = cover
        let title = NSTextField(labelWithString: row.metadata.displayTitle(for: row.item.track))
        title.font = .systemFont(ofSize: size)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField = title
        var text: [NSView] = [title]
        if let status = row.state.title {
            subtitle.stringValue = status
            subtitle.font = .systemFont(ofSize: size - 2)
            subtitle.lineBreakMode = .byTruncatingTail
            text.append(subtitle)
        }
        let labels = NSStackView(views: text)
        labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 2
        for view in [cover, labels] { addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            cover.widthAnchor.constraint(equalToConstant: 28),
            cover.heightAnchor.constraint(equalToConstant: 28),
            cover.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        toolTip = row.sourceName
        updateColor()
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColor() } }
    private func updateColor() {
        let selected = backgroundStyle == .emphasized
        textField?.textColor = selected ? .alternateSelectedControlTextColor : available ? .labelColor : .secondaryLabelColor
        subtitle.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
}
