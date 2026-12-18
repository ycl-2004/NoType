import AppKit

/// One choice in a settings menu: a short name, and a line under it saying what it does.
protocol MenuOption: CaseIterable, Equatable, Sendable {
    var menuTitle: String { get }
    var menuDetail: String { get }
}

/// A menu item that runs a closure when it is chosen.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let choose: @MainActor () -> Void

    init(
        _ title: String, symbol: String? = nil, value: String? = nil, keyEquivalent: String = "",
        choose: @escaping @MainActor () -> Void
    ) {
        self.choose = choose
        super.init(title: title, action: #selector(runChoice), keyEquivalent: keyEquivalent)
        target = self
        show(symbol: symbol, value: value)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Menus are built in code") }

    @objc private func runChoice() { choose() }
}

@MainActor
extension NSMenuItem {
    /// A line that only tells something.
    static func note(_ title: String, symbol: String? = nil, value: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.show(symbol: symbol, value: value)
        return item
    }

    static func submenu(_ title: String, symbol: String? = nil, value: String? = nil, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = NSMenu(items: items)
        item.show(symbol: symbol, value: value)
        return item
    }

    fileprivate func show(symbol: String?, value: String?) {
        if let symbol { show(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)) }
        if let value { show(value: value) }
    }

    /// From macOS 27 on, menus hide images unless an item asks for its own.
    func show(image: NSImage?) {
        self.image = image
        if #available(macOS 27.0, *) { preferredImageVisibility = .visible }
    }

    /// The current setting, in grey at the trailing edge. Not a `badge`: on an item with a submenu
    /// the badge runs into the arrow. A value too long for the line is left out, since it would make
    /// the whole menu wider. AppKit makes the line the item's `title`: name, tab, value.
    private func show(value: String) {
        let font = NSFont.menuFont(ofSize: 0)
        let needed = [title, value].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.reduce(8, +)
        guard needed <= Self.valueEdge else { return }
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: Self.valueEdge)]
        let line = NSMutableAttributedString(string: "\(title)\t", attributes: [.font: font, .paragraphStyle: style])
        line.append(NSAttributedString(string: value, attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: NSColor.secondaryLabelColor
        ]))
        attributedTitle = line
    }

    /// Where values end, from the start of the title. Every item uses the same, so they line up.
    private static let valueEdge: CGFloat = 205
}

@MainActor
extension NSMenu {
    /// Items keep the `isEnabled` they were given. By default AppKit enables every item whose target
    /// can perform its action, which overrides it.
    convenience init(items: [NSMenuItem]) {
        self.init(title: "")
        autoenablesItems = false
        self.items = items
    }
}
