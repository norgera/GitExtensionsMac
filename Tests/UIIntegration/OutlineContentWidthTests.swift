import AppKit
import Testing

@testable import GitUI

extension UIIntegrationTests {
    @Suite("Outline content width")
    @MainActor
    enum OutlineContentWidthTests {
        final class Source: NSObject, NSOutlineViewDataSource {
            var items: [String] = []
            func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? items.count : 0 }
            func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { items[index] }
            func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
        }

        private static func settle() async throws { try await Task.sleep(for: .milliseconds(80)) }

        private static func clipFrameChanges(_ scroll: NSScrollView) async throws -> Int {
            scroll.contentView.postsFrameChangedNotifications = true
            var count = 0
            let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { _ in count += 1 }
            defer { NotificationCenter.default.removeObserver(observer) }
            try await Task.sleep(for: .milliseconds(300))
            return count
        }

        @Test("Narrowing a list that fits never shows its horizontal scroll bar", arguments: [6, 60])
        static func narrowingKeepsScrollerHidden(rows: Int) async throws {
            let source = Source()
            source.items = (0..<rows).map { "File\($0).swift" }
            let outline = NSOutlineView()
            let column = NSTableColumn(identifier: .init("File"))
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.dataSource = source
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: 200))
            scroll.scrollerStyle = .legacy
            scroll.documentView = outline
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 200), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            defer { window.close() }
            let font = NSFont.systemFont(ofSize: 11)
            var measured = 0
            let fitter = OutlineContentWidthFitter(outline: outline, chrome: 25) { item in
                measured += 1
                return (item as? String).map { ($0, font) }
            }
            outline.reloadData()
            fitter.setNeedsUpdate()
            try await settle()
            measured = 0
            var shown: [CGFloat] = []
            for width in stride(from: CGFloat(260), through: 500, by: 20).map({ $0 }) + stride(from: CGFloat(500), through: 160, by: -7).map({ $0 }) {
                window.setContentSize(NSSize(width: width, height: 200))
                scroll.layoutSubtreeIfNeeded()
                if scroll.horizontalScroller?.isHidden == false || outline.frame.width > scroll.contentView.bounds.width + 0.5 { shown.append(width) }
            }
            #expect(shown.isEmpty, "scroll bar or overflow at widths \(shown)")
            #expect(measured == 0, "resizing does not measure the rows again")
        }

        @Test("Scrollable outlines keep full row width instead of shrinking to the viewport")
        static func keepsContentWidth() async throws {
            let source = Source()
            let outline = NSOutlineView()
            let column = NSTableColumn(identifier: .init("File"))
            column.width = 330
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.dataSource = source
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
            scroll.documentView = outline
            scroll.hasHorizontalScroller = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            defer { window.close() }
            let font = NSFont.systemFont(ofSize: 11)
            var keepsFullWidth = true
            let fitter = OutlineContentWidthFitter(outline: outline, chrome: 25) { ($0 as? String).map { ($0, font) } }
            fitter.fitsContent = { keepsFullWidth }
            outline.reloadData()
            fitter.setNeedsUpdate()
            try await settle()
            #expect(outline.frame.width == scroll.contentView.bounds.width, "empty list fills the viewport")
            window.setContentSize(NSSize(width: 300, height: 200))
            try await settle()
            #expect(outline.frame.width == scroll.contentView.bounds.width, "narrowing does not leave a stale wider column")

            let long = "src/very/deeply/nested/directory/AnExtremelyLongFileNameThatMustRemainScrollable.swift"
            source.items = [long, "short.txt"]
            outline.reloadData()
            fitter.setNeedsUpdate()
            try await settle()
            let textWidth = ceil((long as NSString).size(withAttributes: [.font: font]).width)
            #expect(column.width >= textWidth + 25, "column keeps the full width of the longest row")
            #expect(outline.frame.width > scroll.contentView.bounds.width, "content is wider than the viewport, so it scrolls horizontally")
            scroll.contentView.scroll(to: NSPoint(x: outline.frame.width - scroll.contentView.bounds.width, y: 0))
            #expect(scroll.contentView.bounds.maxX == outline.frame.width, "horizontal scrolling reaches the end of the row")

            window.setContentSize(NSSize(width: 1200, height: 200))
            try await settle()
            #expect(outline.frame.width == scroll.contentView.bounds.width, "widening fills the viewport again")
            window.setContentSize(NSSize(width: 300, height: 200))
            try await settle()
            #expect(column.width >= textWidth + 25, "narrowing again restores the full content width")

            scroll.scrollerStyle = .legacy
            scroll.autohidesScrollers = true
            scroll.hasVerticalScroller = true
            source.items = (0..<60).map { "File\($0).swift" }
            outline.reloadData()
            fitter.setNeedsUpdate()
            try await settle()
            #expect(scroll.hasVerticalScroller && outline.frame.height > scroll.contentView.bounds.height, "list needs a vertical scrollbar")
            #expect(outline.frame.width <= scroll.contentView.bounds.width + 0.5, "short rows never need a horizontal scrollbar, even next to a legacy vertical scroller: outline \(outline.frame.width) clip \(scroll.contentView.bounds.width)")
            #expect(try await clipFrameChanges(scroll) == 0, "fitting settles instead of toggling the legacy horizontal scroller")

            outline.intercellSpacing = .zero
            for style in [NSTableView.Style.automatic, .fullWidth, .inset] {
                outline.style = style
                source.items = ["a.txt", "b.txt", "c.txt"]
                outline.reloadData()
                fitter.setNeedsUpdate()
                try await settle()
                #expect(try await clipFrameChanges(scroll) == 0, "\(style.rawValue)-style list without intercell spacing settles next to legacy scrollers")
                #expect(abs(outline.frame.width - scroll.contentView.bounds.width) <= 0.5, "\(style.rawValue)-style list without intercell spacing fills the viewport without overflow: outline \(outline.frame.width) clip \(scroll.contentView.bounds.width)")
            }
            outline.style = .automatic
            outline.intercellSpacing = NSTableView().intercellSpacing
            source.items = (0..<60).map { "File\($0).swift" }
            outline.reloadData()

            keepsFullWidth = false
            fitter.setNeedsUpdate()
            try await settle()
            #expect(outline.frame.width <= scroll.contentView.bounds.width + 0.5, "truncating path modes fit the visible width")

            for style in [NSTableView.Style.automatic, .inset, .fullWidth, .plain] {
                outline.style = style
                source.items = []
                outline.reloadData()
                fitter.setNeedsUpdate()
                try await settle()
                #expect(outline.frame.width <= scroll.contentView.bounds.width + 0.5, "empty \(style.rawValue)-style list has no horizontal overflow: outline \(outline.frame.width) clip \(scroll.contentView.bounds.width)")
                #expect(try await clipFrameChanges(scroll) == 0, "empty \(style.rawValue)-style list settles")
            }
        }
    }
}
