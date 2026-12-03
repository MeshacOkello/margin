import UIKit

/// Floating menu for the lasso. Ask AI is always available, whatever was circled.
/// Editing actions appear when the lasso caught ink.
final class SelectionBar: UIView {
    private weak var model: EditorModel?
    private let row = UIStackView()
    private let scroller = UIScrollView()
    private var signature = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 4)
        row.axis = .horizontal
        row.spacing = 2
        row.alignment = .fill
        scroller.showsHorizontalScrollIndicator = false
        scroller.layer.cornerRadius = 14
        scroller.addSubview(row)
        addSubview(scroller)
        isHidden = true
        accessibilityIdentifier = "selection-bar"
    }
    required init?(coder: NSCoder) { fatalError() }

    func attach(_ m: EditorModel) { model = m }

    func fittedSize(maxWidth: CGFloat) -> CGSize {
        let s = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        return CGSize(width: min(maxWidth, s.width + 12), height: 60)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let s = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        scroller.frame = bounds
        row.frame = CGRect(x: 6, y: 4, width: s.width, height: bounds.height - 8)
        scroller.contentSize = CGSize(width: s.width + 12, height: bounds.height)
    }

    func update() {
        guard let m = model else { return }
        let ink = !(m.selection?.strokes.isEmpty ?? true)
        let layers = m.document.layers.map { $0.id.uuidString + $0.name }.joined(separator: ",")
        let sig = [String(m.selection != nil), String(ink), String(m.pasteSpot != nil), layers, m.document.activeLayerID.uuidString, String(m.resizing), String(m.ask != nil)].joined(separator: "|")
        guard sig != signature else { return }
        signature = sig
        row.arrangedSubviews.forEach { $0.removeFromSuperview() }
        setNeedsLayout()

        if m.selection == nil {
            if m.pasteSpot != nil { row.addArrangedSubview(button("Paste", "doc.on.clipboard") { $0.paste() }) }
            return
        }
        row.addArrangedSubview(button("Ask AI", "sparkles", prominent: true) { $0.askAI(explain: false) })
        if m.ask != nil { row.addArrangedSubview(button("Add to chat", "plus.bubble", tinted: true) { $0.addSelectionToAsk() }) }
        row.addArrangedSubview(button("Explain this", "lightbulb", tinted: true) { $0.askAI(explain: true) })
        row.addArrangedSubview(divider())
        if ink {
            row.addArrangedSubview(button("Cut", "scissors") { $0.cutSelection() })
            row.addArrangedSubview(button("Copy", "doc.on.doc") { $0.copySelection(); $0.barVisible = false })
            row.addArrangedSubview(button("Duplicate", "plus.square.on.square") { $0.duplicateSelection() })
            row.addArrangedSubview(button("Resize", "arrow.up.left.and.arrow.down.right", on: m.resizing) { $0.resizing.toggle() })
            row.addArrangedSubview(menu("Style", "paintpalette", styleMenu()))
            row.addArrangedSubview(menu("Layer", "square.3.layers.3d", layerMenu(m)))
        }
        row.addArrangedSubview(button("Card", "rectangle.stack.badge.plus") { $0.draftCardFromSelection() })
        row.addArrangedSubview(button("Copy image", "photo") { $0.copySelectionImage(); $0.barVisible = false })
        if ink { row.addArrangedSubview(button("Delete", "trash", destructive: true) { $0.deleteSelection() }) }
    }

    private func config(_ title: String, _ icon: String) -> UIButton.Configuration {
        var c = UIButton.Configuration.plain()
        c.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16))
        c.imagePlacement = .top
        c.imagePadding = 3
        var t = AttributedString(title)
        t.font = .systemFont(ofSize: 11, weight: .medium)
        c.attributedTitle = t
        c.titleLineBreakMode = .byClipping
        c.contentInsets = .init(top: 4, leading: 9, bottom: 4, trailing: 9)
        c.baseForegroundColor = .label
        c.background.cornerRadius = 10
        return c
    }
    private func button(_ title: String, _ icon: String, prominent: Bool = false, tinted: Bool = false, destructive: Bool = false, on: Bool = false, _ act: @escaping (EditorModel) -> Void) -> UIButton {
        var c = config(title, icon)
        if prominent { c.background.backgroundColor = Theme.accent; c.baseForegroundColor = .white }
        if tinted { c.baseForegroundColor = Theme.accent }
        if destructive { c.baseForegroundColor = .systemRed }
        if on { c.background.backgroundColor = .tertiarySystemFill }
        let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in if let m = self?.model { act(m) } })
        b.accessibilityLabel = title
        b.accessibilityIdentifier = "sel-" + title
        return b
    }
    private func menu(_ title: String, _ icon: String, _ m: UIMenu) -> UIButton {
        let b = UIButton(configuration: config(title, icon))
        b.menu = m
        b.showsMenuAsPrimaryAction = true
        b.accessibilityLabel = title
        return b
    }
    private func divider() -> UIView {
        let v = UIView()
        v.backgroundColor = .separator
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        return v
    }
    private func styleMenu() -> UIMenu {
        let names = ["Ink", "Red", "Blue", "Green"], marks = ["Yellow", "Mint", "Pink", "Sky"]
        func swatch(_ n: String, _ c: InkColor) -> UIAction {
            UIAction(title: n, image: UIImage(systemName: "circle.fill")?.withTintColor(c.ui, renderingMode: .alwaysOriginal)) { [weak self] _ in self?.model?.restyle(color: c) }
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: (zip(names, EditorModel.penColors).map { swatch($0, $1) }) + (zip(marks, EditorModel.markColors).map { swatch($0, $1) })),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "Thinner", image: UIImage(systemName: "minus")) { [weak self] _ in self?.model?.restyle(widthFactor: 0.75) },
                UIAction(title: "Thicker", image: UIImage(systemName: "plus")) { [weak self] _ in self?.model?.restyle(widthFactor: 1.35) },
            ]),
        ])
    }
    private func layerMenu(_ m: EditorModel) -> UIMenu {
        UIMenu(title: "Move to layer", children: m.document.layers.map { l in
            UIAction(title: l.name, state: l.id == m.document.activeLayerID ? .on : .off) { [weak self] _ in self?.model?.moveSelection(toLayer: l.id) }
        })
    }
}
