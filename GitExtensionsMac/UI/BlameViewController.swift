import GitExtensionsCore
import GitCommands
import AppKit

@MainActor
final class BlameViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {

    struct Context {

        var revisionInGrid: (ObjectID) -> Commit?

        var selectFileInRevision: (ObjectID, String) -> Bool

        var hostedRemotes: () async -> [HostedRemote] = { [] }
    }

    var source: (any RepositoryBlameDataSource)?
    var context: Context?
    var onShowChanges: ((ObjectID) -> Void)?

    let table = BlameTableView()
    private let scroll = NSScrollView()
    private var contentWidthObserver: NSObjectProtocol?
    private var widestContentLine: CGFloat = 0
    private let authorTable = BlameTableView()
    private let authorScroll = NSScrollView()
    private let viewerToolbar = DiffViewerToolbar(preferences: AppSettingsStore.shared.preferencesForNewFileViewer())
    private var viewerPreferences = AppSettingsStore.shared.preferencesForNewFileViewer()
    private var initialAuthorWidth: NSLayoutConstraint?
    private var hasSizedAuthorPane = false
    var defaultAuthorDistance: CGFloat = 186
    var restoredAuthorDistance: ((CGFloat) -> CGFloat?)?
    var authorSplitter: (distance: CGFloat, size: CGFloat)? {
        guard hasSizedAuthorPane, let panes = authorScroll.superview as? NSSplitView, panes.bounds.width > 0 else { return nil }
        return (authorScroll.frame.width, panes.bounds.width)
    }

    static func splitterDistance(_ name: String, size: CGFloat, fixed: RetainingSplitViewController.ResizeBehavior) -> CGFloat? {
        BrowserLayoutPreferences.restoredDistance(AppSettingsStore.shared.splitterSetting(name), size: Double(size), fixed: fixed).map { CGFloat($0) }
    }

    func restoreSplitters(_ prefix: String, infoSplit: RetainingSplitViewController) {
        let distance = Self.splitterDistance("\(prefix).splitContainer1", size: infoSplit.primaryLength, fixed: .fixedLeadingPane)
        infoSplit.setRetainedPosition(distance.flatMap { $0 > Self.authorPanelMinSize ? $0 : nil } ?? Self.authorPanelMinSize + 1)
        defaultAuthorDistance = Self.authorPanelMinSize + 1
        restoredAuthorDistance = { Self.splitterDistance("\(prefix).splitContainer2", size: $0, fixed: .proportional) }
    }

    func saveSplitters(_ prefix: String, infoSplit: RetainingSplitViewController) {
        guard let authorSplitter, let distance = infoSplit.dividerPosition, infoSplit.primaryLength > 0 else { return }
        let store = AppSettingsStore.shared
        store.saveSplitterSetting(SplitterSetting(distance: distance, size: infoSplit.primaryLength), for: "\(prefix).splitContainer1")
        store.saveSplitterSetting(SplitterSetting(distance: authorSplitter.distance, size: authorSplitter.size), for: "\(prefix).splitContainer2")
    }

    private var synchronizing = false
    private var scrollObservers: [NSObjectProtocol] = []
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var blame: BlameResult?
    private var syntaxStates: [Int?] = []
    private(set) var blameID: ObjectID?
    private(set) var fileName: String?
    private var encoding: RepositoryTextEncoding?
    private var gutterTexts: [String] = []
    private var ageBuckets: [Int] = []
    private var actualParents: [ObjectID: [ObjectID]] = [:]

    private var clickedBlameLine: BlameLine?

    private(set) var lastBlameLine: BlameLine?
    private(set) var highlightedCommit: BlameCommit?
    private(set) var isLoading = false
    private var loadTask: Task<Void, Never>?
    private var hostedRemotes: [HostedRemote] = []
    private var preferencesObserver: NSObjectProtocol?
    private var generation = 0
    let searchState = FileViewerSearchState()
    private var searchOffsets: [Int] = []
    let previewPresentation = FilePreviewPresentation<BlameResult>()
    private lazy var findPanel = FileViewerFindPanel(state: searchState, caret: { [weak self] in
        guard let self else { return 0 }
        return searchState.currentMatch.map(NSMaxRange) ?? (searchOffsets.indices.contains(table.selectedRow) ? searchOffsets[table.selectedRow] : 0)
    }, changed: { [weak self] in self?.applySearch() })
    private var occurrences = FileViewerOccurrences()
    private var syntaxEnabled = AppSettingsStore.shared.preferencesForNewFileViewer().showsSyntaxHighlighting
    var onSelectedCommit: ((BlameCommit) -> Void)?

    static let ageBucketColors: [NSColor] = [(247, 252, 245), (199, 233, 192), (161, 217, 155), (116, 196, 118), (65, 171, 93), (35, 139, 69), (0, 68, 27)]
        .map { red, green, blue in
            NSColor(name: nil) { appearance in
                let color = NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
                guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return color }
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                return NSColor(calibratedHue: hue, saturation: saturation, brightness: 1 - brightness * 0.8, alpha: alpha)
            }
        }

    deinit {
        loadTask?.cancel()
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
        for observer in scrollObservers { NotificationCenter.default.removeObserver(observer) }
        if let contentWidthObserver { NotificationCenter.default.removeObserver(contentWidthObserver) }
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        table.headerView = nil
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.rowHeight = AppSettingsStore.shared.diffLineHeight
        table.backgroundColor = ApplicationColors.color("EditorBackground", fallback: .textBackgroundColor)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.onHover = { [weak self] row in self?.hover(row: row) }
        table.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        table.setAccessibilityIdentifier("Blame.Lines")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        table.menu = menu
        authorTable.headerView = nil
        authorTable.intercellSpacing = .zero
        authorTable.rowHeight = table.rowHeight
        authorTable.backgroundColor = table.backgroundColor
        authorTable.dataSource = self
        authorTable.allowsMultipleSelection = true
        authorTable.delegate = self
        authorTable.columnAutoresizingStyle = .noColumnAutoresizing
        authorTable.target = self
        authorTable.doubleAction = #selector(doubleClicked)
        authorTable.onHover = table.onHover
        authorTable.onKey = table.onKey
        let authorMenu = NSMenu()
        authorMenu.delegate = self
        authorMenu.autoenablesItems = false
        authorTable.menu = authorMenu
        rebuildColumns()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.isHidden = true
        messageLabel.isSelectable = true
        scroll.contentView.postsFrameChangedNotifications = true
        contentWidthObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateContentColumnWidth() }
        }
        authorScroll.documentView = authorTable
        authorScroll.hasVerticalScroller = false
        authorScroll.hasHorizontalScroller = true
        authorScroll.autohidesScrollers = false
        scroll.autohidesScrollers = false
        let panes = NSSplitView()
        panes.isVertical = true
        panes.dividerStyle = .thin
        panes.translatesAutoresizingMaskIntoConstraints = false
        authorScroll.frame = NSRect(x: 0, y: 0, width: defaultAuthorDistance, height: 500)
        panes.addArrangedSubview(authorScroll)
        panes.addArrangedSubview(scroll)
        authorScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.authorPanelMinSize).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.authorPanelMinSize).isActive = true
        SplitterManager.applyFixedPanel(.proportional, to: panes)
        let initialWidth = authorScroll.widthAnchor.constraint(equalToConstant: defaultAuthorDistance)
        initialWidth.priority = .defaultLow
        initialWidth.isActive = true
        initialAuthorWidth = initialWidth
        root.addSubview(panes)
        for (from, to) in [(scroll, authorScroll), (authorScroll, scroll)] {
            from.contentView.postsBoundsChangedNotifications = true
            scrollObservers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: from.contentView, queue: .main) { [weak self, weak from, weak to] _ in
                MainActor.assumeIsolated {
                    guard let self, let from, let to, !self.synchronizing else { return }
                    self.synchronizing = true
                    to.contentView.scroll(to: NSPoint(x: to.contentView.bounds.origin.x, y: from.contentView.bounds.origin.y))
                    to.reflectScrolledClipView(to.contentView)
                    self.synchronizing = false
                }
            })
        }
        root.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            panes.topAnchor.constraint(equalTo: root.topAnchor),
            panes.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panes.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panes.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            messageLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            messageLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            messageLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8)
        ])
        previewPresentation.install(in: root)
        viewerToolbar.configure(for: .text)
        viewerToolbar.install(in: root)
        viewerToolbar.isHidden = false
        viewerToolbar.onAction = { [weak self] action, state in self?.performViewerAction(action, state: state) }
        view = root
        preferencesObserver = NotificationCenter.default.addObserver(forName: .blamePreferencesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferencesChanged() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(viewerSettingsChanged), name: .fileViewerSettingsApplied, object: nil)
    }

    @objc private func viewerSettingsChanged() {
        viewerPreferences = AppSettingsStore.shared.preferencesForNewFileViewer()
        viewerToolbar.apply(preferences: viewerPreferences, resolvedEncoding: blame?.contentEncoding)
        syntaxEnabled = AppSettingsStore.shared.preferencesForNewFileViewer().showsSyntaxHighlighting
        table.rowHeight = AppSettingsStore.shared.diffLineHeight
        authorTable.rowHeight = table.rowHeight
        preferencesChanged()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        sizeAuthorPaneIfNeeded()
    }

    private func sizeAuthorPaneIfNeeded() {
        guard !hasSizedAuthorPane, blame != nil, let panes = authorScroll.superview as? NSSplitView, panes.bounds.width > 100 else { return }
        hasSizedAuthorPane = true
        initialAuthorWidth?.isActive = false
        let distance = Self.authorDistance(restored: restoredAuthorDistance?(panes.bounds.width), default: defaultAuthorDistance,
                                           size: panes.bounds.width, divider: panes.dividerThickness)
        panes.setPosition(distance, ofDividerAt: 0)
    }

    static let authorPanelMinSize: CGFloat = 25

    static func authorDistance(restored: CGFloat?, default fallback: CGFloat, size: CGFloat, divider: CGFloat) -> CGFloat {
        let valid: (CGFloat) -> Bool = { $0 > authorPanelMinSize && $0 < size - authorPanelMinSize - divider }
        if let restored, valid(restored) { return restored }
        return valid(fallback) ? fallback : authorPanelMinSize + 1
    }

    private func performViewerAction(_ action: String, state: NSControl.StateValue) {
        if action == "Show nonprinting characters" {
            viewerPreferences.showsNonPrintingCharacters = state == .on
            var preferences = AppSettingsStore.shared.fileViewerPreferences
            preferences.showsNonPrintingCharacters = state == .on
            AppSettingsStore.shared.updateFileViewerPreferences(preferences)
            reloadLines()
        } else if action == "Settings" {
            BrowserCommandCenter.perform(.settings)
        } else if action.hasPrefix("Encoding:"), let selected = RepositoryTextEncoding(rawValue: String(action.dropFirst("Encoding:".count))) {
            viewerPreferences.textEncoding = selected
            viewerToolbar.apply(preferences: viewerPreferences, resolvedEncoding: blame?.contentEncoding)
            if let blameID, let fileName { load(revision: blameID, file: fileName, encoding: selected, force: true) }
        }
    }

    private func preferencesChanged() {
        let line = currentFileLine
        rebuildColumns()
        guard let blameID, let fileName, let encoding else { return }
        load(revision: blameID, file: fileName, encoding: encoding, initialLine: line, force: true)
    }

    private var preferences: BlamePreferences { AppSettingsStore.shared.blamePreferences }

    private func rebuildColumns() {
        for column in table.tableColumns { table.removeTableColumn(column) }
        for column in authorTable.tableColumns { authorTable.removeTableColumn(column) }
        func add(_ id: String, width: CGFloat, resizable: Bool = false) {
            let column = NSTableColumn(identifier: .init(id))
            column.width = width
            column.minWidth = id == "content" ? 100 : 4
            column.resizingMask = resizable ? .userResizingMask : []
            (id == "content" || id == "line" ? table : authorTable).addTableColumn(column)
        }
        let lineHeight = table.rowHeight

        if preferences.showAuthorAvatar { add("margin", width: lineHeight + 6) }

        if preferences.showLineNumbers { add("authorLine", width: 40) }
        add("author", width: 186, resizable: true)
        add("line", width: 44)
        add("content", width: 800, resizable: true)
        reloadLines()
    }

    private func updateContentColumnWidth() {
        guard let column = table.tableColumn(withIdentifier: .init("content")) else { return }
        let others = table.tableColumns.filter { $0 !== column }.reduce(0) { $0 + $1.width }
        let width = max(scroll.contentView.bounds.width - others - table.rect(ofColumn: 0).minX * 2, widestContentLine + 8, column.minWidth)
        if abs(column.width - width) > 0.5 { column.width = width }
    }

    private func reloadLines() {
        synchronizing = true
        let selection = table.selectedRowIndexes
        table.reloadData()
        authorTable.reloadData()
        let attributes = AppSettingsStore.shared.codeTextAttributes
        widestContentLine = blame?.lines.reduce(0) { max($0, ceil(($1.text as NSString).size(withAttributes: attributes).width)) } ?? 0
        updateContentColumnWidth()
        let restored = selection.intersection(IndexSet(integersIn: 0..<table.numberOfRows))
        table.selectRowIndexes(restored, byExtendingSelection: false)
        authorTable.selectRowIndexes(restored, byExtendingSelection: false)
        synchronizing = false
    }

    var currentFileLine: Int { table.selectedRow >= 0 ? table.selectedRow + 1 : 1 }

    func cancel() {
        previewPresentation.cancel()
        generation += 1
        loadTask?.cancel()
        isLoading = false
    }

    func load(revision: ObjectID, file: String, encoding: RepositoryTextEncoding, initialLine: Int? = nil, force: Bool = false) {
        _ = view
        if !force, blame != nil, !isLoading, revision == blameID, file == fileName, encoding == self.encoding {
            if let initialLine, !isLoading { goToLine(initialLine) }
            return
        }
        let line = clickedBlameLine?.originLineNumber ?? initialLine ?? (file == fileName ? currentFileLine : 1)
        fileName = file
        self.encoding = encoding
        isLoading = true
        blame = nil
        searchState.setText("")
        searchOffsets = []
        blameID = nil
        gutterTexts = []
        ageBuckets = []
        highlightedCommit = nil
        occurrences.row = -1
        occurrences.column = -1
        lastBlameLine = nil
        actualParents = [:]
        hostedRemotes = []
        messageLabel.isHidden = true
        reloadLines()
        cancel()
        isLoading = true
        let requestGeneration = generation
        let options = Self.options(preferences)
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let source else { isLoading = false; return }
            do {
                let result = try await source.blame(file: file, revision: revision, encoding: encoding, options: options)
                guard !Task.isCancelled, generation == requestGeneration else { return }
                process(result, revision: revision, file: file, line: line)
                let ids = Array(Set(result.lines.map(\.commit.objectID)))
                let parents = await source.actualParentsMap(ids)
                guard !Task.isCancelled, generation == requestGeneration else { return }
                actualParents = parents
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == requestGeneration else { return }
                blame = nil
                messageLabel.stringValue = error.localizedDescription
                messageLabel.isHidden = false
                reloadLines()
            }
            isLoading = false
            let remotes = await context?.hostedRemotes() ?? []
            guard !Task.isCancelled, generation == requestGeneration else { return }
            hostedRemotes = remotes
        }
    }

    static func options(_ preferences: BlamePreferences) -> BlameOptions {
        BlameOptions(ignoreWhitespace: preferences.ignoreWhitespace, detectCopyInFile: preferences.detectCopyInFile,
                     detectCopyInAll: preferences.detectCopyInAll,
                     histogramDiffAlgorithm: AppSettingsStore.shared.fileViewerPreferences.usesHistogram)
    }

    func process(_ result: BlameResult, revision: ObjectID, file: String, line: Int, confirmed: Bool = false) {
        _ = view
        let length = result.lines.reduce(0) { $0 + $1.text.utf16.count + 1 }
        if !confirmed, length > FilePreview<BlameResult>.threshold {
            blame = nil
            searchState.setText("")
            reloadLines()
            previewPresentation.present(.deferred(length: length, load: { result }), display: { [weak self] in self?.process($0, revision: revision, file: file, line: line, confirmed: true) }, failure: { [weak self] in self?.messageLabel.stringValue = $0.localizedDescription })
            return
        }
        previewPresentation.cancel()
        blame = result
        viewerPreferences.textEncoding = encoding ?? viewerPreferences.textEncoding
        viewerToolbar.apply(preferences: viewerPreferences, resolvedEncoding: result.contentEncoding)
        var offset = 0
        searchOffsets = result.lines.map { value in defer { offset += value.text.utf16.count + 1 }; return offset }
        searchState.setText(result.lines.map(\.text).joined(separator: "\n") + (result.lines.isEmpty ? "" : "\n"))
        syntaxStates = DiffSyntaxHighlighter.lineStates(result.lines.enumerated().map {
            DiffLine(id: String($0.offset), oldLineNumber: nil, newLineNumber: $0.offset + 1, kind: .context, text: $0.element.text)
        }, filePath: file)
        gutterTexts = Self.gutter(result, fileName: file, preferences: preferences)
        ageBuckets = Self.ageBuckets(result.lines.map(\.commit.authorTime), now: Date())
        let font = AppSettingsStore.shared.codeFont
        let authorWidth = max(186, ceil(gutterTexts.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 16)
        authorTable.tableColumn(withIdentifier: .init("author"))?.width = authorWidth
        let documentWidth = authorTable.tableColumns.reduce(0) { $0 + $1.width }
        authorTable.setFrameSize(NSSize(width: documentWidth, height: authorTable.frame.height))
        if !hasSizedAuthorPane {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            sizeAuthorPaneIfNeeded()
        }

        table.tableColumn(withIdentifier: .init("content"))?.width = max(800, result.lines.map {
            ($0.text as NSString).size(withAttributes: AppSettingsStore.shared.codeTextAttributes).width + 16
        }.max() ?? 0)
        reloadLines()
        goToLine(min(line, result.lines.count))

        lastBlameLine = nil
        clickedBlameLine = nil
        blameID = revision
    }

    func goToLine(_ line: Int) {
        guard line >= 1, line <= table.numberOfRows else { return }
        table.selectRowIndexes(IndexSet(integer: line - 1), byExtendingSelection: false)
        table.scrollRowToVisible(line - 1)
    }

    static func gutter(_ blame: BlameResult, fileName: String, preferences: BlamePreferences) -> [String] {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = preferences.showAuthorTime ? .short : .none
        var cache: [ObjectID: String] = [:]
        var previous: BlameCommit?
        return blame.lines.map { line in
            defer { previous = line.commit }
            if line.commit === previous { return "" }
            if let cached = cache[line.commit.objectID] { return cached }
            let text = authorLine(line.commit, fileName: fileName, preferences: preferences, formatter: formatter)
            cache[line.commit.objectID] = text
            return text
        }
    }

    static func authorLine(_ commit: BlameCommit, fileName: String, preferences: BlamePreferences, formatter: DateFormatter) -> String {
        var text = ""
        if preferences.showAuthor && preferences.displayAuthorFirst {
            text += commit.author
            if preferences.showAuthorDate { text += " - " }
        }
        if preferences.showAuthorDate { text += formatter.string(from: commit.authorTime) }
        if preferences.showAuthor && !preferences.displayAuthorFirst {
            if preferences.showAuthorDate { text += " - " }
            text += commit.author
        }
        if preferences.showOriginalFilePath && fileName != commit.fileName { text += " - " + commit.fileName }
        return text
    }

    static func ageBuckets(_ dates: [Date], now: Date) -> [Int] {
        let boundary = Calendar.current.date(byAdding: .year, value: -3, to: now) ?? now
        let oldest = min(boundary, dates.filter { $0 != .distantPast }.min() ?? boundary)
        let interval = (now.timeIntervalSince(oldest) + 0.000_000_1) / Double(ageBucketColors.count)
        return dates.map { date in
            let relative = max(0, date.timeIntervalSince(oldest))
            return min(Int(relative / interval), ageBucketColors.count - 1)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        guard let blame, !blame.lines.isEmpty else { return 0 }
        return blame.lines.count + 1
    }

    private static let tooltipFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let blame, let id = tableColumn?.identifier.rawValue else { return nil }
        if row == blame.lines.count, !blame.lines.isEmpty {
            return id == "line" ? lineNumberCell(row) : NSView()
        }
        guard blame.lines.indices.contains(row) else { return nil }
        let line = blame.lines[row]
        let font = AppSettingsStore.shared.codeFont
        switch id {
        case "margin":
            let cell = BlameMarginCell()
            cell.color = Self.ageBucketColors[ageBuckets.indices.contains(row) ? ageBuckets[row] : 0]

            if row == 0 || blame.lines[row - 1].commit !== line.commit {
                cell.avatar.apply(name: line.commit.author, email: line.commit.authorMail.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))
            } else {
                cell.avatar.isHidden = true
            }
            return cell
        case "line":
            return lineNumberCell(row)
        case "authorLine":
            let field = NSTextField(labelWithString: String(row + 1))
            field.font = font
            field.textColor = .secondaryLabelColor
            field.alignment = .right
            return field
        case "author":
            let field = NSTextField(labelWithString: gutterTexts.indices.contains(row) ? gutterTexts[row] : "")
            field.font = font
            field.lineBreakMode = .byClipping
            field.toolTip = line.commit.description(dateFormatter: Self.tooltipFormatter)
            return field
        default:
            let field = NSTextField(labelWithString: "")
            field.isSelectable = true
            let diffLine = DiffLine(id: String(row), oldLineNumber: nil, newLineNumber: row + 1, kind: .context, text: line.text)
            let displayed = viewerPreferences.showsNonPrintingCharacters
                ? FileViewerWhitespace.patchLine(line.text, glyph: AppSettingsStore.shared.fontPreferences.showEolMarkerAsGlyph) : line.text
            let text = DiffSyntaxHighlighter.attributedText(for: diffLine, displayText: displayed,
                                                            enabled: syntaxEnabled,
                                                            filePath: fileName ?? "",
                                                            openSpan: syntaxStates.indices.contains(row) ? syntaxStates[row] : nil)
            let attributed = NSMutableAttributedString(attributedString: text)
            FileViewerOccurrences.highlight(occurrences.term, in: attributed)
            attributed.addAttribute(.font, value: font, range: NSRange(location: 0, length: attributed.length))
            let lineRange = NSRange(location: searchOffsets[row], length: line.text.utf16.count)
            for match in searchState.highlightedRanges {
                let range = NSIntersectionRange(match, lineRange)
                if range.length > 0 { attributed.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.5), range: NSRange(location: range.location - lineRange.location, length: range.length)) }
            }
            if let match = searchState.currentMatch {
                let range = NSIntersectionRange(match, lineRange)
                if range.length > 0 { attributed.addAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.6), range: NSRange(location: range.location - lineRange.location, length: range.length)) }
            }
            field.attributedStringValue = attributed
            field.lineBreakMode = .byClipping
            return field
        }
    }

    private func lineNumberCell(_ row: Int) -> BlameLineNumberCell {
        let cell = BlameLineNumberCell(row + 1, background: table.backgroundColor)
        cell.offset = table.lineNumberOffset
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = BlameRowView()
        rowView.isCommitHighlighted = isHighlighted(row)
        return rowView
    }

    private func isHighlighted(_ row: Int) -> Bool {
        guard let highlightedCommit, let blame, blame.lines.indices.contains(row) else { return false }
        return blame.lines[row].commit === highlightedCommit
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !synchronizing else { return }
        synchronizing = true
        if notification.object as? NSTableView === authorTable {
            table.selectRowIndexes(authorTable.selectedRowIndexes, byExtendingSelection: false)
        } else {
            authorTable.selectRowIndexes(table.selectedRowIndexes, byExtendingSelection: false)
        }
        synchronizing = false
        guard let blame, blame.lines.indices.contains(table.selectedRow) else { return }
        let line = blame.lines[table.selectedRow]
        let previous = lastBlameLine?.commit
        lastBlameLine = line
        if !isLoading, previous !== line.commit { onSelectedCommit?(line.commit) }
    }

    func hover(row: Int?) {
        let commit = row.flatMap { row in blame?.lines.indices.contains(row) == true ? blame?.lines[row].commit : nil }
        guard commit !== highlightedCommit else { return }
        highlightedCommit = commit
        table.enumerateAvailableRowViews { rowView, row in
            (rowView as? BlameRowView)?.isCommitHighlighted = self.isHighlighted(row)
        }
        authorTable.enumerateAvailableRowViews { rowView, row in
            (rowView as? BlameRowView)?.isCommitHighlighted = self.isHighlighted(row)
        }
    }

    @objc private func doubleClicked(_ sender: NSTableView) {
        guard sender === authorTable, sender.clickedRow >= 0,
              let line = lastBlameLine ?? blame?.lines[safe: sender.clickedRow] else { return }
        guard context?.revisionInGrid(line.commit.objectID) != nil else { return }
        blameRevision(line.commit.objectID, fileName: line.commit.fileName, line: line)
    }

    func blameRevision(_ commit: ObjectID, fileName: String, line: BlameLine) {
        clickedBlameLine = line
        guard let context else { return }
        if !context.selectFileInRevision(commit, fileName) {
            RevisionGridMessages.revisionFilteredInGrid(.object(commit))
        }
    }

    private var fileLines: [DiffLine] {
        (blame?.lines ?? []).map { DiffLine(id: String($0.finalLineNumber), oldLineNumber: nil,
                                          newLineNumber: $0.finalLineNumber, kind: .context, text: $0.text) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if let id = ApplicationHotkeys.shared.matching(event, category: "File viewer"),
           let shortcut = FileViewerShortcut(rawValue: String(id.dropFirst("viewer.".count))) {
            switch shortcut {
            case .find: findText()
            case .findNext: findNext(forward: true)
            case .findPrevious: findNext(forward: false)
            case .nextOccurrence, .previousOccurrence:
                if occurrences.next(in: fileLines.map(\.text), forward: shortcut == .nextOccurrence) {
                    goToLine(occurrences.row + 1)
                    reveal(NSRange(location: occurrences.column, length: occurrences.term.utf16.count), row: occurrences.row)
                }
            case .goToLine: goToFileLine()
            case .syntax: toggleSyntax()
            default: return false
            }
            return true
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case ("c", .command): copySelectedLines()
        default: return false
        }
        return true
    }

    @objc private func toggleSyntax() {
        syntaxEnabled.toggle()
        let selected = table.selectedRowIndexes
        reloadLines()
        table.selectRowIndexes(selected, byExtendingSelection: false)
    }

    @objc private func copySelectedLines() {
        guard let blame else { return }
        copy(table.selectedRowIndexes.compactMap { blame.lines[safe: $0]?.text }.joined(separator: "\n"))
    }

    @objc private func findText() { if blame != nil { findPanel.present(owner: view.window) } }

    func findNext(forward: Bool, query: String? = nil) {
        if let query { searchState.query = query }
        let caret = searchState.currentMatch.map(NSMaxRange) ?? (searchOffsets.indices.contains(table.selectedRow) ? searchOffsets[table.selectedRow] : 0)
        _ = searchState.find(forward ? .next : .previous, caret: caret, viaKeyboard: true)
        applySearch()
    }

    private func applySearch() {
        if let match = searchState.currentMatch, let row = searchOffsets.lastIndex(where: { $0 <= match.location }) {
            goToLine(row + 1)
            reveal(NSRange(location: match.location - searchOffsets[row], length: match.length), row: row)
        }
        reloadLines()
    }

    private func reveal(_ range: NSRange, row: Int) {
        guard let text = blame?.lines[safe: row]?.text else { return }
        let line = text as NSString
        let glyph = AppSettingsStore.shared.fontPreferences.showEolMarkerAsGlyph
        func width(_ index: Int) -> CGFloat {
            let prefix = line.substring(to: min(max(0, index), line.length))
            let displayed = viewerPreferences.showsNonPrintingCharacters ? FileViewerWhitespace.patchLine(prefix, glyph: glyph) : prefix
            return (displayed as NSString).size(withAttributes: AppSettingsStore.shared.codeTextAttributes).width
        }
        table.reveal(row: row, from: width(range.location), to: width(NSMaxRange(range)))
    }

    @objc private func goToFileLine() {
        if let row = FileViewerNavigationDialogs.goToLine(lines: fileLines) { goToLine(row + 1) }
    }

    private var menuRow = -1

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menuRow = menu === authorTable.menu ? authorTable.clickedRow : table.clickedRow
        guard let commit = blame?.lines[safe: menuRow]?.commit else { return }
        func item(_ title: String, _ action: Selector?, id: String, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled && action != nil
            item.identifier = .init("blame.\(id)")
            if let image = ["revision": "Blame", "previous": "RecentRepositories", "showChanges": "Information", "copyHash": "CommitId", "copyMessage": "Message", "copyAll": "CommitSummary"][id] { AppKitFactory.setMenuImage(image, for: item) }
            return item
        }
        let gridRevision = context?.revisionInGrid(commit.objectID)
        menu.addItem(item("Blame this revision", #selector(blameThisRevision), id: "revision", enabled: gridRevision != nil))
        let previous = previousRevision(of: commit)
        menu.addItem(item(previous.actual ? "Blame previous revision" : "Blame previous visible revision",
                          #selector(blamePreviousRevision), id: "previous", enabled: previous.target != nil))
        let showChanges = item("Show changes", #selector(showChanges), id: "showChanges", enabled: onShowChanges != nil)
        menu.addItem(showChanges)
        menu.addItem(.separator())
        let copy = NSMenuItem(title: "Copy to clipboard", action: nil, keyEquivalent: "")
        copy.identifier = .init("blame.copy")
        AppKitFactory.setMenuImage("CopyToClipboard", for: copy)
        let copyMenu = NSMenu()
        copyMenu.autoenablesItems = false
        copyMenu.addItem(item("Commit hash", #selector(copyHash), id: "copyHash"))
        copyMenu.addItem(item("Commit message", #selector(copyMessage), id: "copyMessage"))
        copyMenu.addItem(item("All commit info", #selector(copyAll), id: "copyAll"))
        copy.submenu = copyMenu
        menu.addItem(copy)
        if menu !== authorTable.menu {
            menu.addItem(.separator())
            menu.addItem(item("Copy selection", #selector(copySelectedLines), id: "copySelection", enabled: table.selectedRow >= 0))
            menu.addItem(item("Find…", #selector(findText), id: "find"))
            menu.addItem(item("Go to line…", #selector(goToFileLine), id: "goToLine"))
            let syntax = item("Show syntax highlighting", #selector(toggleSyntax), id: "syntax")
            syntax.state = syntaxEnabled ? .on : .off
            menu.addItem(syntax)
        }

        if !hostedRemotes.isEmpty {
            let view = NSMenuItem(title: "View in GitHub", action: nil, keyEquivalent: "")
            view.identifier = .init("blame.viewInHost")
            let remotes = NSMenu()
            remotes.autoenablesItems = false
            for (index, remote) in hostedRemotes.sorted(by: { $0.displayData < $1.displayData }).enumerated() {
                let entry = item(remote.displayData, #selector(viewInHost(_:)), id: "viewInHost.\(index)")
                entry.representedObject = remote.identity
                remotes.addItem(entry)
            }
            view.submenu = remotes
            menu.addItem(view)
        }
    }

    func contextMenu(forRow row: Int, authorPane: Bool = false) -> NSMenu {
        let owner = authorPane ? authorTable : table
        let menu = authorPane ? authorTable.menu! : NSMenu()
        menu.autoenablesItems = false
        let saved = owner.clickedRowOverride
        owner.clickedRowOverride = row
        menuNeedsUpdate(menu)
        owner.clickedRowOverride = saved
        return menu
    }

    func previousRevision(of commit: BlameCommit) -> (target: ObjectID?, actual: Bool, revision: ObjectID?) {
        guard let context, let revision = context.revisionInGrid(commit.objectID) else { return (nil, false, nil) }
        if let actual = actualParents[commit.objectID]?.first, context.revisionInGrid(actual) != nil {
            return (actual, true, commit.objectID)
        }
        if let visible = revision.graphParentIDs.first?.objectID, context.revisionInGrid(visible) != nil {
            return (visible, false, commit.objectID)
        }
        return (nil, false, nil)
    }

    private var menuCommit: BlameCommit? { blame?.lines[safe: menuRow]?.commit }

    @objc private func blameThisRevision() {
        guard let commit = menuCommit, context?.revisionInGrid(commit.objectID) != nil,
              let line = lastBlameLine ?? blame?.lines[safe: menuRow] else { return }
        blameRevision(commit.objectID, fileName: commit.fileName, line: line)
    }

    @objc private func blamePreviousRevision() {
        guard let commit = menuCommit, let source else { return }
        let previous = previousRevision(of: commit)
        guard let parent = previous.target, let selected = lastBlameLine ?? blame?.lines[safe: menuRow] else { return }
        let options = Self.options(preferences)
        let requestGeneration = generation
        Task { @MainActor [weak self] in
            let origin = await source.originalLineInPreviousCommit(commit: commit.objectID, parent: parent, file: commit.fileName,
                                                                  line: selected.originLineNumber, options: options)
            guard let self, generation == requestGeneration, !Task.isCancelled else { return }
            let line = BlameLine(commit: selected.commit, finalLineNumber: selected.originLineNumber, originLineNumber: origin,
                                 text: "Dummy Git blame line used only to store the good 'originLineNumber' value to display and select it")
            blameRevision(parent, fileName: commit.fileName, line: line)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func copyHash() { if let commit = menuCommit { copy(commit.objectID.string) } }
    @objc private func copyMessage() { if let commit = menuCommit { copy(commit.summary) } }
    @objc private func copyAll() { if let commit = menuCommit { copy(commit.description(dateFormatter: Self.tooltipFormatter)) } }
    @objc private func showChanges() { if let commit = menuCommit { onShowChanges?(commit.objectID) } }

    @objc private func viewInHost(_ sender: NSMenuItem) {
        guard let identity = sender.representedObject as? HostedRepositoryIdentity, let blameID, let fileName,
              let url = identity.blameURL(commit: blameID, file: fileName, line: max(menuRow, 0) + 1) else { return }
        NSWorkspace.shared.open(url)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

final class BlameLineNumberCell: NSView {
    private let plate = NSBox()
    private var labelLeading: NSLayoutConstraint!
    let label: NSTextField

    init(_ number: Int, background: NSColor) {
        label = NSTextField(labelWithString: String(number))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 1
        label.font = AppSettingsStore.shared.codeFont
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        plate.boxType = .custom
        plate.borderWidth = 0
        plate.fillColor = background
        plate.isTransparent = true
        for view in [plate, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([
            labelLeading,
            label.widthAnchor.constraint(equalTo: widthAnchor),
            plate.leadingAnchor.constraint(equalTo: label.leadingAnchor, constant: -20),
            plate.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            plate.topAnchor.constraint(equalTo: topAnchor),
            plate.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.topAnchor.constraint(equalTo: plate.topAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    var offset: CGFloat = 0 {
        didSet {
            guard offset != oldValue else { return }
            labelLeading.constant = offset
            plate.isTransparent = offset == 0
        }
    }
}

final class BlameTableView: NSTableView {
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportMoved), name: NSView.boundsDidChangeNotification, object: clip)
    }

    @objc private func viewportMoved() {
        let index = column(withIdentifier: .init("line"))
        guard index >= 0 else { return }
        let offset = lineNumberOffset
        enumerateAvailableRowViews { row, _ in
            guard index < row.numberOfColumns else { return }
            (row.view(atColumn: index) as? BlameLineNumberCell)?.offset = offset
        }
    }

    var lineNumberOffset: CGFloat {
        let index = column(withIdentifier: .init("line"))
        guard index >= 0, let clip = superview as? NSClipView else { return 0 }
        return max(0, clip.bounds.minX - rect(ofColumn: index).minX)
    }

    func reveal(row: Int, from start: CGFloat, to end: CGFloat) {
        scrollRowToVisible(row)
        let index = column(withIdentifier: .init("content"))
        guard index >= 0, let clip = enclosingScrollView?.contentView else { return }
        let content = rect(ofColumn: index)
        let gutter = content.minX
        let right = min(content.minX + end + 16, frame.width)
        let left = right <= clip.bounds.width ? 0 : max(0, min(start, max(start - 16, right - clip.bounds.width)))
        let line = rect(ofRow: row)
        scrollToVisible(NSRect(x: left, y: line.minY, width: min(max(right - left, gutter), clip.bounds.width), height: line.height))
    }

    var onHover: ((Int?) -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        if clicked >= 0 { selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false) }
        super.rightMouseDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    var clickedRowOverride: Int?
    override var clickedRow: Int { clickedRowOverride ?? super.clickedRow }
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        onHover?(row >= 0 ? row : nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
    }
}

final class BlameRowView: NSTableRowView {
    var isCommitHighlighted = false { didSet { if oldValue != isCommitHighlighted { needsDisplay = true } } }
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isCommitHighlighted else { return }
        NSColor.unemphasizedSelectedContentBackgroundColor.withAlphaComponent(0.6).setFill()
        bounds.fill()
    }
}

final class BlameMarginCell: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    let avatar = AuthorAvatarView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(avatar)
        NSLayoutConstraint.activate([
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            avatar.topAnchor.constraint(equalTo: topAnchor),
            avatar.bottomAnchor.constraint(equalTo: bottomAnchor),
            avatar.widthAnchor.constraint(equalTo: avatar.heightAnchor)
        ])
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSRect(x: 0, y: 0, width: 4, height: bounds.height).fill()
    }
}
