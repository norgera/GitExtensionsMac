import GitExtensionsCore
import GitCommands
import AppKit

@MainActor
enum ToolStripLayout {
    static let buttonWidth: CGFloat = 23
    static let splitButtonWidth: CGFloat = 21
    static let dropDownWidth: CGFloat = 11
    static let imageSize: CGFloat = 16
    static let padding: CGFloat = 3
    static let textToArrow: CGFloat = 6
    static let arrowSize = NSSize(width: 7, height: 4)

    static func textWidth(_ title: String, font: NSFont?) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).width)
    }

    static func contentWidth(title: String, font: NSFont?, hasImage: Bool) -> CGFloat {
        padding + (hasImage ? imageSize + padding : 0) + textWidth(title, font: font)
    }

    static func imageRect(in bounds: NSRect, centered: Bool) -> NSRect {
        let x = centered ? bounds.midX - imageSize / 2 : bounds.minX + padding
        return NSRect(x: x, y: bounds.minY + floor((bounds.height - imageSize) / 2), width: imageSize, height: imageSize)
    }

    static func titleRect(in bounds: NSRect, title: String, font: NSFont?, hasImage: Bool, trailing: CGFloat) -> NSRect {
        let x = bounds.minX + padding + (hasImage ? imageSize + padding : 0)
        let height = ceil((title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 11)]).height)
        let width = min(textWidth(title, font: font), max(0, bounds.maxX - trailing - x))
        return NSRect(x: x, y: bounds.minY + floor((bounds.height - height) / 2), width: width, height: height)
    }

    static func draw(title: String, font: NSFont?, enabled: Bool, in rect: NSRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in: rect, withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 11), .paragraphStyle: style,
            .foregroundColor: enabled ? NSColor.labelColor : NSColor.tertiaryLabelColor
        ])
    }

    static func draw(image: NSImage, enabled: Bool, in rect: NSRect) {
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: enabled ? 1 : 0.4, respectFlipped: true, hints: nil)
    }

    static func arrowPath(in rect: NSRect, flipped: Bool) -> NSBezierPath {
        let base = flipped ? rect.minY : rect.maxY
        let tip = flipped ? rect.maxY : rect.minY
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: base))
        path.line(to: NSPoint(x: rect.maxX, y: base))
        path.line(to: NSPoint(x: rect.midX, y: tip))
        path.close()
        return path
    }
}

final class ToolStripPopUpButtonCell: NSPopUpButtonCell {
    private var shownItem: NSMenuItem? { usesItemFromMenu ? (pullsDown ? item(at: 0) : selectedItem) : menuItem }
    private var shownImage: NSImage? { shownItem?.image }
    private var shownTitle: String { imagePosition == .imageOnly ? "" : shownItem?.title ?? "" }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        ToolStripLayout.imageRect(in: rect, centered: false)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        ToolStripLayout.titleRect(in: rect, title: shownTitle, font: font, hasImage: shownImage != nil, trailing: ToolStripLayout.dropDownWidth)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if let shownImage { ToolStripLayout.draw(image: shownImage, enabled: isEnabled, in: imageRect(forBounds: cellFrame)) }
        if !shownTitle.isEmpty { ToolStripLayout.draw(title: shownTitle, font: font, enabled: isEnabled, in: titleRect(forBounds: cellFrame)) }
        let size = ToolStripLayout.arrowSize
        let arrow = NSRect(x: cellFrame.maxX - ToolStripLayout.dropDownWidth + 2, y: cellFrame.midY - size.height / 2, width: size.width, height: size.height)
        (isEnabled ? NSColor.labelColor : NSColor.tertiaryLabelColor).setFill()
        ToolStripLayout.arrowPath(in: arrow, flipped: controlView.isFlipped).fill()
    }
}

class ToolStripPopUpButton: NSPopUpButton {
    override class var cellClass: AnyClass? {
        get { ToolStripPopUpButtonCell.self }
        set {}
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

final class ToolStripButtonCell: NSButtonCell {
    private var shownTitle: String { imagePosition == .imageOnly ? "" : title }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        ToolStripLayout.imageRect(in: rect, centered: shownTitle.isEmpty)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        ToolStripLayout.titleRect(in: rect, title: shownTitle, font: font, hasImage: image != nil, trailing: ToolStripLayout.padding)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if let image { ToolStripLayout.draw(image: image, enabled: isEnabled, in: imageRect(forBounds: cellFrame)) }
        if !shownTitle.isEmpty { ToolStripLayout.draw(title: shownTitle, font: font, enabled: isEnabled, in: titleRect(forBounds: cellFrame)) }
    }
}

final class ToolStripCheckButton: NSButton {
    private var showsCheckedState = false

    override func setButtonType(_ type: NSButton.ButtonType) {
        super.setButtonType(type)
        showsCheckedState = [.pushOnPushOff, .toggle, .onOff].contains(type)
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsCheckedState && state == .on {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
            path.stroke()
        }
        super.draw(dirtyRect)
    }
}

final class ToolStripButton: NSButton {
    override class var cellClass: AnyClass? {
        get { ToolStripButtonCell.self }
        set {}
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override var title: String { didSet { invalidateIntrinsicContentSize() } }
    override var imagePosition: NSControl.ImagePosition { didSet { invalidateIntrinsicContentSize() } }

    override var intrinsicContentSize: NSSize {
        guard !title.isEmpty, imagePosition != .imageOnly else { return NSSize(width: ToolStripLayout.buttonWidth, height: 22) }
        return NSSize(width: ToolStripLayout.contentWidth(title: title, font: font, hasImage: image != nil) + ToolStripLayout.padding, height: 22)
    }
}

final class SplitToolbarPopUpButton: ToolStripPopUpButton {
    var onPrimaryClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if point.x < bounds.width - ToolStripLayout.dropDownWidth, let onPrimaryClick {
            highlight(true)
            onPrimaryClick()
            highlight(false)
            return
        }
        super.mouseDown(with: event)
    }
}

@MainActor
final class ToolStripHighlightView: NSView {
    static let imageDropDownWidth = ToolStripLayout.splitButtonWidth + ToolStripLayout.dropDownWidth
    weak var stack: NSStackView? { didSet { observeItems() } }
    private var frameObservers: [NSObjectProtocol] = []
    var checkedButtons: [NSButton] = []
    var splitPairs: [(NSControl, NSControl)] = []

    static func dropDownImage(_ description: String) -> NSImage? {
        let image = NSImage(size: ToolStripLayout.arrowSize, flipped: false) { rect in
            ToolStripLayout.arrowPath(in: rect, flipped: false).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    static func configureDropDown(_ button: NSButton, tooltip: String) {
        button.title = ""
        button.image = dropDownImage(tooltip)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .labelColor
        button.toolTip = tooltip
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: ToolStripLayout.dropDownWidth).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }
    private(set) weak var hoveredControl: NSControl?
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func items(in view: NSView?) -> [NSControl] {
        guard let view, !view.isHidden else { return [] }
        if let stack = view as? NSStackView { return stack.arrangedSubviews.flatMap { items(in: $0) } }
        guard let control = view as? NSControl, !(control is NSTextField) else { return [] }
        return control is NSButton ? [control] : []
    }

    static func popUpWidth(_ button: NSPopUpButton, title: String, minimum: CGFloat, includesLeadingImage: Bool) -> CGFloat {
        max(minimum, ToolStripLayout.contentWidth(title: title, font: button.font, hasImage: includesLeadingImage)
            + ToolStripLayout.textToArrow + ToolStripLayout.dropDownWidth)
    }

    static func flatten(_ stack: NSStackView) {
        for item in items(in: stack) {
            if let popUp = item as? NSPopUpButton {
                popUp.isBordered = false
                (popUp.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
            } else if let button = item as? NSButton {
                button.isBordered = false
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func observeItems() {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        frameObservers = Self.items(in: stack).map { item in
            item.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        }
    }

    func hover(at point: NSPoint?) {
        setHovered(point.flatMap { point in Self.items(in: stack).first { frame(of: $0).contains(point) } })
    }

    private func setHovered(_ control: NSControl?) {
        guard control !== hoveredControl else { return }
        hoveredControl = control
        needsDisplay = true
    }

    private func frame(of control: NSControl) -> NSRect {
        convert(control.bounds, from: control)
    }

    private func hoverGroup(for control: NSControl) -> (frame: NSRect, divider: CGFloat?) {
        if let pair = splitPairs.first(where: { $0.0 === control || $0.1 === control }), !pair.0.isHiddenOrHasHiddenAncestor, !pair.1.isHiddenOrHasHiddenAncestor {
            return (frame(of: pair.0).union(frame(of: pair.1)), frame(of: pair.1).minX)
        }
        let rect = frame(of: control)
        if control is SplitToolbarPopUpButton { return (rect, rect.maxX - ToolStripLayout.dropDownWidth) }
        return (rect, nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let checked = checkedButtons.filter { $0.state == .on && !$0.isHiddenOrHasHiddenAncestor && $0.window != nil }
        if let hoveredControl, hoveredControl.isEnabled, !hoveredControl.isHiddenOrHasHiddenAncestor, !checked.contains(where: { $0 === hoveredControl }) {
            let group = hoverGroup(for: hoveredControl)
            let rect = group.frame.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
            if let divider = group.divider {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: floor(divider) + 0.5, y: rect.minY))
                line.line(to: NSPoint(x: floor(divider) + 0.5, y: rect.maxY))
                line.stroke()
            }
        }
    }
}

final class PersistentMenuChoiceView: NSView {
    private weak var item: NSMenuItem?
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(item: NSMenuItem) {
        self.item = item
        let width = ceil((item.title as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width) + 68
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = accessibilityPerformPress() }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76: _ = accessibilityPerformPress()
        case 53: item?.menu?.cancelTracking()
        case 125, 126:
            guard let views = item?.menu?.items.compactMap({ $0.view as? PersistentMenuChoiceView }),
                  let index = views.firstIndex(of: self), !views.isEmpty else { return }
            let next = views[(index + (event.keyCode == 125 ? 1 : views.count - 1)) % views.count]
            hovered = false
            needsDisplay = true
            next.hovered = true
            next.needsDisplay = true
            window?.makeFirstResponder(next)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item, item.isEnabled, let action = item.action else { return false }
        let result = NSApp.sendAction(action, to: item.target, from: item)
        setAccessibilityValue(item.state == .on ? 1 : 0)
        needsDisplay = true
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        if hovered {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
        let color: NSColor = hovered ? .selectedMenuItemTextColor : .labelColor
        if item.state == .on {
            ("✓" as NSString).draw(at: NSPoint(x: 8, y: 4), withAttributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color])
        }
        item.image?.draw(in: NSRect(x: 28, y: 4, width: 16, height: 16))
        (item.title as NSString).draw(at: NSPoint(x: 50, y: 4), withAttributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color])
    }
}

enum BrowserMetrics {
    static let primaryToolbarHeight: CGFloat = 25
    static let filterToolbarHeight: CGFloat = 25
    static let statusHeight: CGFloat = 22
    @MainActor static var revisionRowHeight: CGFloat { AppSettingsStore.shared.applicationRowHeight(minimum: 22) }
    @MainActor static var fileRowHeight: CGFloat { AppSettingsStore.shared.applicationRowHeight(minimum: 18) }
    static let diffRowHeight: CGFloat = 18
}

enum AppKitFactory {
    nonisolated(unsafe) static var imageBundle = Bundle.main

    @MainActor
    static func applyRevisionCopyImages(to menu: NSMenu) {
        for (id, image) in [("revision.copy", "CopyToClipboard"), ("revision.copy.hash", "CommitId"),
                            ("revision.copy.message", "Message"), ("revision.copy.author", "Author"),
                            ("revision.copy.date", "Date"), ("revision.copy.authorDate", "Date"), ("revision.copy.commitDate", "Date")] {
            if let item = menuItem(withIdentifier: id, in: menu) { setMenuImage(image, for: item, adaptLightness: image == "Author") }
        }
        guard let submenu = menuItem(withIdentifier: "revision.copy", in: menu)?.submenu else { return }
        var image: String?
        for item in submenu.items {
            if item.identifier?.rawValue == "revision.copy.caption.branches" { image = "Branch" }
            if item.identifier?.rawValue == "revision.copy.caption.tags" { image = "Tag" }
            if item.identifier?.rawValue.hasPrefix("revision.copy.value.") == true, let image { setMenuImage(image, for: item, adaptLightness: image == "Branch") }
        }
    }

    @MainActor
    static func buttonColumnWidth(minimum: CGFloat, _ buttons: [NSButton]) -> CGFloat {
        max(minimum, buttons.map { ceil($0.intrinsicContentSize.width) }.max() ?? 0)
    }

    static func titledBox(_ title: String, _ content: NSView, inset: CGFloat = 8) -> NSBox {
        let box = NSBox()
        box.title = title
        box.titlePosition = title.isEmpty ? .noTitle : .atTop
        content.translatesAutoresizingMaskIntoConstraints = false
        box.contentView?.addSubview(content)
        if let holder = box.contentView {
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: inset),
                content.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -inset),
                content.topAnchor.constraint(equalTo: holder.topAnchor, constant: inset),
                content.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -inset)
            ])
        }
        return box
    }

    @MainActor
    static func autosizeColumns(_ table: NSTableView, _ identifiers: [String], includeHeader: Bool = false, maximumRows: Int = 1000) {
        guard let delegate = table.delegate, let rows = table.dataSource?.numberOfRows?(in: table) else { return }
        for identifier in identifiers {
            guard let column = table.tableColumns.first(where: { $0.identifier.rawValue == identifier }) else { continue }
            var width: CGFloat = includeHeader ? column.headerCell.cellSize.width : 0
            for row in 0..<min(rows, maximumRows) {
                guard let view = delegate.tableView?(table, viewFor: column, row: row) else { continue }
                let field = (view as? NSTableCellView)?.textField ?? (view as? NSTextField)
                width = max(width, field?.intrinsicContentSize.width ?? view.fittingSize.width)
            }
            guard width > 0 else { continue }
            column.width = max(column.minWidth, ceil(width + 8))
        }
    }

    static func resourceImage(
        _ name: String,
        accessibilityDescription: String? = nil,
        size: NSSize = NSSize(width: 16, height: 16),
        isTemplate: Bool = false,
        adaptLightness: Bool = false
    ) -> NSImage? {
        let loadedImage: NSImage?
        if let url = imageBundle.url(forResource: name, withExtension: "png") ?? imageBundle.url(forResource: name, withExtension: "ico") {
            loadedImage = NSImage(contentsOf: url)
        } else {
            loadedImage = nil
        }
        guard var image = loadedImage else { return nil }
        if adaptLightness,
           NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
           let adapted = image.adaptingGitExtensionsLightness() {
            image = adapted
        }
        image.size = size
        image.isTemplate = isTemplate
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    @MainActor
    static func setMenuImage(_ name: String, for item: NSMenuItem, adaptLightness: Bool = false) {
        setMenuImage(resourceImage(name, accessibilityDescription: item.title, adaptLightness: adaptLightness), for: item)
    }

    @MainActor
    static func setMenuImage(_ image: NSImage?, for item: NSMenuItem) {
        item.image = image
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
    }

    @MainActor
    static func setMenuShortcut(_ id: String, for item: NSMenuItem) {
        guard let chord = ApplicationHotkeys.shared.chord(for: id) else { return }
        item.keyEquivalent = chord.key
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: chord.modifiers)
    }

    static func folderBrowseButton(target: AnyObject? = nil, action: Selector? = nil) -> NSButton {
        let button = LeadingImageButton(title: "Browse…", target: target, action: action)
        button.image = resourceImage("BrowseFileExplorer", accessibilityDescription: "Browse")
        button.imagePosition = .imageLeft
        return button
    }

    static func resourceButton(
        _ imageName: String,
        tooltip: String,
        width: CGFloat = ToolStripLayout.buttonWidth,
        isTemplate: Bool = false,
        adaptLightness: Bool = false,
        target: AnyObject?,
        action: Selector?
    ) -> NSButton {
        let button = ToolStripCheckButton()
        button.image = resourceImage(imageName, accessibilityDescription: tooltip, isTemplate: isTemplate, adaptLightness: adaptLightness) ?? NSImage()
        button.title = ""
        button.target = target
        button.action = action
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.controlSize = .small
        button.toolTip = tooltip
        button.setButtonType(.momentaryPushIn)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
        return button
    }

    static func symbolButton(
        _ symbol: String,
        tooltip: String,
        target: AnyObject?,
        action: Selector?
    ) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage(), target: target, action: action)
        button.bezelStyle = .texturedRounded
        button.imagePosition = .imageOnly
        button.controlSize = .small
        button.toolTip = tooltip
        button.setButtonType(.momentaryPushIn)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 27),
            button.heightAnchor.constraint(equalToConstant: 23)
        ])
        return button
    }

    @MainActor static func textButton(
        _ title: String,
        symbol: String? = nil,
        tooltip: String? = nil,
        target: AnyObject?,
        action: Selector?
    ) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        button.font = AppSettingsStore.shared.applicationFont(size: 11)
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip ?? title)
            button.imagePosition = .imageLeading
        }
        button.toolTip = tooltip
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 23).isActive = true
        return button
    }

    @MainActor static func popUp(_ title: String, width: CGFloat) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small
        button.font = AppSettingsStore.shared.applicationFont(size: 11)
        button.addItem(withTitle: title)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: 23)
        ])
        return button
    }

    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 6).isActive = true
        box.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return box
    }

    static func toolbarBackground() -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .headerView
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    @MainActor static func label(_ text: String, size: CGFloat = 11, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = AppSettingsStore.shared.applicationFont(size: size)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

private extension NSImage {
    func adaptingGitExtensionsLightness() -> NSImage? {
        var proposedRect = NSRect(origin: .zero, size: size)
        guard let source = cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else { return nil }
        let width = source.width
        let height = source.height
        let bytesPerRow = width * 4
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        var foreground = (red: CGFloat(1), green: CGFloat(1), blue: CGFloat(1))
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let color = NSColor.labelColor.usingColorSpace(.deviceRGB) {
                foreground = (color.redComponent, color.greenComponent, color.blueComponent)
            }
        }
        let textLightness = Self.rgbToHSL(foreground.red, foreground.green, foreground.blue).lightness
        let backgroundLightness: CGFloat = 0.20

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * bytesPerRow) + (x * 4)
                let alpha = CGFloat(pixels[offset + 3]) / 255
                guard alpha > 0 else { continue }
                let red = min(1, CGFloat(pixels[offset]) / 255 / alpha)
                let green = min(1, CGFloat(pixels[offset + 1]) / 255 / alpha)
                let blue = min(1, CGFloat(pixels[offset + 2]) / 255 / alpha)
                var hsl = Self.rgbToHSL(red, green, blue)
                let gamma = Self.perceivedGamma(red, green, blue)
                let perceivedLightness = Self.gammaTransform(hsl.lightness, gamma: gamma)
                hsl.saturation = perceivedLightness > 0.1
                    ? hsl.saturation
                    : hsl.saturation * perceivedLightness / 0.1
                let transformed = textLightness + perceivedLightness * (backgroundLightness - textLightness)
                hsl.lightness = Self.gammaTransform(transformed, gamma: 1 / gamma)
                let rgb = Self.hslToRGB(hsl)
                pixels[offset] = UInt8((rgb.red * alpha * 255).rounded().clamped(to: 0...255))
                pixels[offset + 1] = UInt8((rgb.green * alpha * 255).rounded().clamped(to: 0...255))
                pixels[offset + 2] = UInt8((rgb.blue * alpha * 255).rounded().clamped(to: 0...255))
            }
        }
        guard let output = context.makeImage() else { return nil }
        return NSImage(cgImage: output, size: size)
    }

    private struct HSL {
        var hue: CGFloat
        var saturation: CGFloat
        var lightness: CGFloat
    }

    private static func rgbToHSL(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> HSL {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let lightness = (maximum + minimum) / 2
        guard delta > 0 else { return HSL(hue: 0, saturation: 0, lightness: lightness) }
        let saturation = lightness > 0.5 ? delta / (2 - maximum - minimum) : delta / (maximum + minimum)
        let hue: CGFloat
        if maximum == red {
            hue = ((green - blue) / delta + (green < blue ? 6 : 0)) / 6
        } else if maximum == green {
            hue = ((blue - red) / delta + 2) / 6
        } else {
            hue = ((red - green) / delta + 4) / 6
        }
        return HSL(hue: hue, saturation: saturation, lightness: lightness)
    }

    private static func hslToRGB(_ hsl: HSL) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        guard hsl.saturation > 0 else { return (hsl.lightness, hsl.lightness, hsl.lightness) }
        let q = hsl.lightness < 0.5
            ? hsl.lightness * (1 + hsl.saturation)
            : hsl.lightness + hsl.saturation - hsl.lightness * hsl.saturation
        let p = 2 * hsl.lightness - q
        func channel(_ value: CGFloat) -> CGFloat {
            var value = value
            if value < 0 { value += 1 }
            if value > 1 { value -= 1 }
            if value < 1 / 6 { return p + (q - p) * 6 * value }
            if value < 1 / 2 { return q }
            if value < 2 / 3 { return p + (q - p) * (2 / 3 - value) * 6 }
            return p
        }
        return (channel(hsl.hue + 1 / 3), channel(hsl.hue), channel(hsl.hue - 1 / 3))
    }

    private static func perceivedGamma(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
        let denominator = red * 0.8 + green * 1.75 + blue * 0.45
        return denominator > 0 ? (red + green + blue) / denominator : 1
    }

    private static func gammaTransform(_ lightness: CGFloat, gamma: CGFloat) -> CGFloat {
        guard gamma > 0 else { return lightness }
        let threshold = gamma / (gamma + 1)
        return lightness < threshold ? lightness / gamma : 1 + gamma * (lightness - 1)
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

@MainActor
final class OutlineContentWidthFitter {
    private weak var outline: NSOutlineView?
    private let chrome: CGFloat
    private let content: (Any) -> (String, NSFont)?
    var fitsContent: () -> Bool = { true }
    private var observers: [NSObjectProtocol] = []
    private weak var observedClip: NSClipView?

    init(outline: NSOutlineView, chrome: CGFloat, content: @escaping (Any) -> (String, NSFont)?) {
        self.outline = outline
        self.chrome = chrome
        self.content = content
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.tableColumns.first?.resizingMask = []
        for name in [NSOutlineView.itemDidExpandNotification, NSOutlineView.itemDidCollapseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: outline, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setNeedsUpdate() }
            })
        }
    }

    private var updateScheduled = false
    private var isUpdating = false
    private var measuredWidth: CGFloat?

    func setNeedsUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            updateScheduled = false
            measuredWidth = nil
            update()
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func requiredWidth() -> CGFloat {
        guard let outline, fitsContent() else { return 0 }
        var widest: CGFloat = 0
        for row in 0..<outline.numberOfRows {
            guard let item = outline.item(atRow: row), let (text, font) = content(item) else { continue }
            let start = outline.frameOfCell(atColumn: 0, row: row).minX
            widest = max(widest, start + chrome + ceil((text as NSString).size(withAttributes: [.font: font]).width))
        }
        return widest
    }

    func update() {
        guard !isUpdating, let outline, let column = outline.tableColumns.first else { return }
        isUpdating = true
        defer { isUpdating = false }
        observeClip()
        let visible = outline.enclosingScrollView?.contentView.bounds.width ?? outline.bounds.width
        let inset = outline.rect(ofColumn: 0).minX
        let required = measuredWidth ?? requiredWidth()
        measuredWidth = required
        let content = required - inset
        let fill = visible - 2 * inset - (outline.rect(ofColumn: 0).width - column.width)
        let width = max(fill, content, column.minWidth)
        if abs(column.width - width) > 0.5 { column.width = width }
        guard content <= fill else { return }
        outline.tile()
        let overflow = outline.frame.width - visible
        if overflow > 0.5 { column.width = max(column.minWidth, column.width - overflow) }
    }

    private func observeClip() {
        guard let clip = outline?.enclosingScrollView?.contentView, clip !== observedClip else { return }
        observedClip = clip
        clip.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.updateScheduled else { return }
                if self.isUpdating {
                    DispatchQueue.main.async { [weak self] in self?.update() }
                } else {
                    self.update()
                }
            }
        })
    }
}

final class GitExtensionsSelectionRowView: NSTableRowView {
    var repositoryBackgroundColor: NSColor?
    override func drawBackground(in dirtyRect: NSRect) {
        guard let repositoryBackgroundColor else { super.drawBackground(in: dirtyRect); return }
        repositoryBackgroundColor.setFill()
        dirtyRect.fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let color = isEmphasized
            ? ApplicationColors.color("Selection", fallback: NSColor.systemBlue.withAlphaComponent(0.62))
            : ApplicationColors.color("InactiveSelectionHighlight", fallback: NSColor.unemphasizedSelectedContentBackgroundColor)
        color.setFill()
        dirtyRect.fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized ? .emphasized : .normal
    }

    override var isOpaque: Bool { false }
}

class LeadingImageButton: NSButton {
    override class var cellClass: AnyClass? {
        get { LeadingImageButtonCell.self }
        set {}
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        guard let cell = cell as? LeadingImageButtonCell else { return size }
        return NSSize(width: max(size.width, cell.cellSize.width), height: size.height)
    }
}

final class LeadingImageButtonCell: NSButtonCell {
    static let imageInset: CGFloat = 8
    static let imageSpacing: CGFloat = 6

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard let image else { return super.imageRect(forBounds: rect) }
        return NSRect(x: rect.minX + Self.imageInset, y: (rect.midY - image.size.height / 2).rounded(),
                      width: image.size.width, height: image.size.height)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        var frame = super.titleRect(forBounds: rect)
        guard image != nil else { return frame }
        let width = min(ceil(attributedTitle.size().width), rect.width)
        frame.origin.x = (rect.midX - width / 2).rounded()
        frame.size.width = width
        return frame
    }

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        guard image != nil else { return super.drawTitle(title, withFrame: frame, in: controlView) }
        return super.drawTitle(title, withFrame: titleRect(forBounds: controlView.bounds), in: controlView)
    }

    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
        super.drawImage(image, withFrame: imageRect(forBounds: controlView.bounds), in: controlView)
    }

    override var cellSize: NSSize { fitted(super.cellSize) }

    override func cellSize(forBounds rect: NSRect) -> NSSize { fitted(super.cellSize(forBounds: rect)) }

    private func fitted(_ size: NSSize) -> NSSize {
        guard let image else { return size }
        return NSSize(width: max(size.width, ceil(attributedTitle.size().width) + 2 * (Self.imageInset + image.size.width + Self.imageSpacing)), height: size.height)
    }
}

extension NSEvent {
    var isPlainEscape: Bool {
        type == .keyDown && keyCode == 53 && modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    }
}

final class FormWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func keyDown(with event: NSEvent) {
        if event.isPlainEscape { cancelForm() } else { super.keyDown(with: event) }
    }
}

final class FormPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func keyDown(with event: NSEvent) {
        if event.isPlainEscape { cancelForm() } else { super.keyDown(with: event) }
    }
}

private extension NSWindow {
    func cancelForm() {
        let responder: NSResponder = contentViewController ?? self
        responder.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
    }
}

final class MessageLabel: NSTextField {
    static func make() -> MessageLabel {
        let label = MessageLabel(wrappingLabelWithString: "")
        label.isHidden = true
        return label
    }

    override var stringValue: String {
        didSet { isHidden = stringValue.isEmpty }
    }
}

final class TableLabel: NSTextField {
    override class var cellClass: AnyClass? {
        get { CenteredTextCell.self }
        set {}
    }
}

private final class CenteredTextCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let content = super.drawingRect(forBounds: rect)
        let height = min(content.height, cellSize(forBounds: rect).height)
        return NSRect(x: content.minX, y: content.minY + ((content.height - height) / 2).rounded(.down), width: content.width, height: height)
    }
}
