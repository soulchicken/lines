import AppKit

enum InkStyleMenu {
    static let widths = [2, 4, 6, 8, 12]
    static let fontSizes = [14, 18, 22, 28, 36, 48, 64]
    static let fillOpacities = [25, 50, 75, 100]

    static func stroke(_ style: InkStroke.Style, shape: InkStroke.Shape,
                       apply: @escaping (InkStroke.Style) -> Void) -> NSMenu {
        let menu = NSMenu()
        addColors(to: menu, selected: style.color) { color in
            var updated = style
            updated.color = color
            apply(updated)
        }
        addChoices(to: menu, title: "선 굵기", values: widths, selected: style.width, label: { String($0) + " pt" }) { width in
            var updated = style
            updated.width = width
            apply(updated)
        }
        addLineStyle(to: menu, selected: style.lineStyle, color: style.color) { lineStyle in
            var updated = style
            updated.lineStyle = lineStyle
            apply(updated)
        }
        if shape == .rectangle {
            addFill(to: menu, selected: style.fill) { fill in
                var updated = style
                updated.fill = fill
                apply(updated)
            }
        }
        return menu
    }

    static func text(_ style: InkText.Style, in menu: NSMenu = NSMenu(),
                     apply: @escaping (InkText.Style) -> Void) -> NSMenu {
        func update<Value>(_ key: WritableKeyPath<InkText.Style, Value>, to value: Value) {
            var updated = style
            updated[keyPath: key] = value
            apply(updated)
        }
        addColors(to: menu, selected: style.color) { update(\.color, to: $0) }
        addChoices(to: menu, title: "글자 크기", values: fontSizes, selected: style.size, label: { String($0) + " pt" }) {
            update(\.size, to: $0)
        }
        addChoices(to: menu, title: "글자 굵기", values: InkText.Style.Weight.allCases,
                   selected: style.weight, label: { $0.title }) { update(\.weight, to: $0) }
        menu.addItem(StyleMenuItem("기울임", isSelected: style.italic) { update(\.italic, to: !style.italic) })
        return menu
    }

    static func colors(selected: PenColor?, apply: @escaping (PenColor) -> Void) -> NSMenu {
        let menu = NSMenu(title: "색상")
        for color in PenColor.allCases {
            let item = StyleMenuItem(color.name, isSelected: color == selected) { apply(color) }
            item.image = color.swatch
            menu.addItem(item)
        }
        return menu
    }

    static func addLineStyle(to menu: NSMenu, selected: InkStroke.LineStyle, color: PenColor,
                             apply: @escaping (InkStroke.LineStyle) -> Void) {
        addChoices(to: menu, title: "선 스타일", values: InkStroke.LineStyle.allCases, selected: selected,
                   label: { $0.title }, image: { lineSample($0, color: color) }, apply: apply)
    }

    private static func lineSample(_ lineStyle: InkStroke.LineStyle, color: PenColor) -> NSImage {
        NSImage(size: NSSize(width: 40, height: 14), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let style = InkStroke.Style(color: color, width: 3, lineStyle: lineStyle)
            let stroke = InkStroke(start: CGPoint(x: rect.minX + 4, y: rect.midY), shape: .line, style: style)
            _ = stroke.append(CGPoint(x: rect.maxX - 4, y: rect.midY))
            stroke.draw(in: context, dirtyRect: rect)
            return true
        }
    }

    static func addFill(to menu: NSMenu, selected: InkStroke.Fill, apply: @escaping (InkStroke.Fill) -> Void) {
        func chooseColor(_ color: PenColor?) {
            var updated = selected
            updated.color = color
            apply(updated)
        }
        let item = NSMenuItem(title: "채우기 색상", action: nil, keyEquivalent: "")
        let submenu = colors(selected: selected.color) { chooseColor($0) }
        submenu.title = item.title
        submenu.insertItem(StyleMenuItem("채우기 없음", isSelected: selected.color == nil) { chooseColor(nil) }, at: 0)
        item.submenu = submenu
        menu.addItem(item)

        guard selected.color != nil else { return }
        addChoices(to: menu, title: "채우기 불투명도", values: fillOpacities,
                   selected: selected.opacity, label: { "\($0)%" }) { opacity in
            var updated = selected
            updated.opacity = opacity
            apply(updated)
        }
    }

    static func addLaserDuration(to menu: NSMenu, selected: LaserPointerView.Duration,
                                 apply: @escaping (LaserPointerView.Duration) -> Void) {
        addChoices(to: menu, title: "사라지는 시간", values: LaserPointerView.Duration.allCases,
                   selected: selected, label: { String(format: "%g초", $0.rawValue) }, apply: apply)
    }

    private static func addColors(to menu: NSMenu, selected: PenColor, apply: @escaping (PenColor) -> Void) {
        let item = NSMenuItem(title: "색상", action: nil, keyEquivalent: "")
        item.submenu = colors(selected: selected, apply: apply)
        menu.addItem(item)
    }

    private static func addChoices<Value: Equatable>(to menu: NSMenu, title: String, values: [Value],
                                                     selected: Value, label: (Value) -> String,
                                                     image: ((Value) -> NSImage)? = nil,
                                                     apply: @escaping (Value) -> Void) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        for value in values {
            let choice = StyleMenuItem(label(value), isSelected: value == selected) { apply(value) }
            choice.image = image?(value)
            submenu.addItem(choice)
        }
        item.submenu = submenu
        menu.addItem(item)
    }
}

private final class StyleMenuItem: NSMenuItem {
    private let choose: () -> Void

    init(_ title: String, isSelected: Bool, choose: @escaping () -> Void) {
        self.choose = choose
        super.init(title: title, action: #selector(selectValue), keyEquivalent: "")
        target = self
        state = isSelected ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("Programmatic menu item") }

    @objc private func selectValue() { choose() }
}
