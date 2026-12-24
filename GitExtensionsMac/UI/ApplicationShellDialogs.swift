import GitExtensionsCore
import GitCommands
import AppKit
import UniformTypeIdentifiers

enum NetworkDialogInitialAction: Sendable, Equatable {
    case merge
    case rebase
    case fetch
    case fetchAll
    case fetchPruneAll
}

@MainActor
enum ApplicationShellDialogs {
    @discardableResult
    static func presentSettings(from window: NSWindow, source: (any RepositorySettingsDataSource)? = nil, initialPage: String? = nil, pluginPages: [PluginSettingsPageEntry]? = nil, repositoryChanged: @escaping () -> Void = {}) async -> Bool {
        let controller = SettingsViewController(store: .shared, source: source, initialPage: initialPage, pluginPages: pluginPages ?? GitUICommands.globalPluginSettingsPages(owner: window), repositoryChanged: repositoryChanged)
        let panel = NSPanel(contentViewController: controller)
        panel.title = "Settings"
        panel.styleMask = [.titled, .closable, .resizable]
        panel.setContentSize(NSSize(width: 1040, height: 720))
        panel.minSize = NSSize(width: 900, height: 620)
        panel.contentMaxSize = SettingsViewController.maximumContentSize
        controller.panel = panel
        panel.delegate = controller
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            controller.onClose = { response in
                controller.onClose = nil
                window.endSheet(panel, returnCode: response)
            }
            window.beginSheet(panel) { continuation.resume(returning: $0) }
        }
        return response == .OK
    }
}

@MainActor
final class PullHelpImageView: NSImageView {
    private var primaryImage: NSImage?
    private(set) var alternateImage: NSImage?
    private var tracking: NSTrackingArea?
    private var hoverTimer: Timer?
    private var isShowingAlternate = false

    func setImages(primary: NSImage?, alternate: NSImage?) {
        primaryImage = primary
        alternateImage = alternate
        isShowingAlternate = false
        image = primary
        updateTrackingAreas()
        refreshHoverState()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hoverTimer?.invalidate()
        hoverTimer = nil
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshHoverState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        showAlternate(true)
    }

    override func mouseMoved(with event: NSEvent) {
        showAlternate(true)
    }

    override func mouseExited(with event: NSEvent) {
        showAlternate(false)
    }

    private func refreshHoverState() {
        guard let window, window.isKeyWindow, !isHidden, alternateImage != nil else {
            showAlternate(false)
            return
        }
        let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        showAlternate(bounds.contains(convert(pointInWindow, from: nil)))
    }

    private func showAlternate(_ shouldShow: Bool) {
        let resolved = shouldShow && alternateImage != nil
        guard resolved != isShowingAlternate || image == nil else { return }
        isShowingAlternate = resolved
        image = resolved ? alternateImage : primaryImage
    }
}

final class TopAlignedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class SettingsNode: NSObject {
    let id: String
    let title: String
    let children: [SettingsNode]
    init(_ id: String, _ title: String, _ children: [SettingsNode] = []) {
        self.id = id
        self.title = title
        self.children = children
    }
}

@MainActor
final class SettingsViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSWindowDelegate, NSTextViewDelegate {
    weak var panel: NSPanel?
    var onClose: ((NSApplication.ModalResponse) -> Void)?
    var onOpenManual: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private let store: AppSettingsStore
    private let source: (any RepositorySettingsDataSource)?
    private let repositoryChanged: () -> Void

    static var lastSelectedPage: String?
    private let initialPage: String?
    private let scriptsStore: ApplicationScriptsStore
    private var checklistTask: Task<Void, Never>?
    private(set) var checklist: [GitSettingsCheck] = []
    private(set) var searchMatches: [String] = []
    private var pageKeywords: [String: String] = SettingsViewController.searchKeywords
    private var viewerDraft: FileViewerPreferences
    private var viewerRememberDraft: FileViewerRememberPreferences
    private var fontDraft: ApplicationFontPreferences
    private var avatarDraft: AvatarPreferences
    private var browseDisplayDraft: BrowseDisplayPreferences
    private var pullDraft: PullPreferences
    private var creationDraft: RepositoryCreationPreferences
    private var checkoutDraft: CheckoutBranchPreferences
    private var confirmationDraft: ConfirmationPreferences
    private var showDiffForAllParentsDraft: Bool
    private var showGitGrepDraft: Bool
    private var treeDraft: RepositoryTreePreferences
    private var revisionSortDraft: RevisionSortOrder
    private var tagDraft: TagPreferences
    private var gridTooltipsDraft: Bool
    private var relativeDateDraft: Bool
    private var showGpgInformationDraft: Bool
    private var spellingDictionaryDraft: String
    private var fileHistoryDraft: RevisionGridPreferences
    private var showRepoCurrentBranchDraft = AppSettingsStore.shared.recentRepositorySettings.showCurrentBranch
    private var confirmUndoLastCommitDraft = !UserDefaults.standard.bool(forKey: GitUICommands.dontConfirmUndoLastCommitKey)
    static var configPageScopes: [String: GitSettingsScope] = [:]
    private var configScope: GitSettingsScope {
        get {
            if let scope = Self.configPageScopes[currentCategoryID], source != nil || scope != .local { return scope }
            return source == nil ? .global : .effective
        }
        set { Self.configPageScopes[currentCategoryID] = newValue }
    }
    private var configValues: [GitSettingsScope: [String: [String]]] = [:]
    private var configEdits: [GitSettingsScope: [String: String]] = [:]
    private var loadingConfig = false
    private var supportsUpdateRefs = true
    private(set) var currentCategoryID = ""
    private var saving = false
    private var draft: AppPreferences
    private var pushDraft: PushPreferences
    private var commitDraft: CommitPreferences
    private var stashDraft: StashPreferences
    private var blameDraft: BlamePreferences
    private var mergeDraft: MergePreferences
    private var distributedSettings: DistributedSettings?
    static var distributedPageScopes: [String: DistributedSettingsScope] = [:]
    private var distributedScope: DistributedSettingsScope {
        get { source == nil ? .global : Self.distributedPageScopes[currentCategoryID] ?? .effective }
        set { Self.distributedPageScopes[currentCategoryID] = newValue }
    }
    private var distributedEdits: [DistributedSettingsScope: [String: String]] = [:]
    private var loadingDistributed = false
    private var revisionLinksDraft: [DistributedSettingsScope: [RevisionLinkDefinition]] = [:]
    private var revisionLinksChanged: Set<DistributedSettingsScope> = []
    private var selectedRevisionLink = 0
    private var encodingDraft: [RepositoryTextEncoding]?
    private var hotkeyDraft: [String: ApplicationKeyChord]?
    private var hotkeyCategory: String?
    private var hotkeyCommand: String?
    private var colorDraft: ApplicationColorPreferences?
    private var buildServerPage: BuildServerSettingsPageController?
    private var scriptsDraft: [ScriptDefinition]?
    private var scriptsChanged = false
    private var selectedScript = 0
    private let pluginPages: [PluginSettingsPageEntry]
    private var pluginEditors: [String: PluginSettingsViewController] = [:]
    private lazy var roots: [SettingsNode] = [
        SettingsNode("application", "Git Extensions", [
            SettingsNode("general", "General"),
            SettingsNode("appearance", "Appearance", [
                SettingsNode("sorting", "Sorting"), SettingsNode("colors", "Colors"),
                SettingsNode("fonts", "Fonts")
            ]),
            SettingsNode("revision_links", "Revision links"),
            SettingsNode("build_server", "Build server integration"),
            SettingsNode("scripts", "Scripts"),
            SettingsNode("hotkeys", "Hotkeys"),
            SettingsNode("advanced", "Advanced", [SettingsNode("confirmations", "Confirmations")]),
            SettingsNode("detailed", "Detailed", [
                SettingsNode("browse", "Browse repository window"),
                SettingsNode("commit", "Commit dialog"),
                SettingsNode("diff", "Diff viewer"), SettingsNode("blame", "Blame viewer")
            ]),
            SettingsNode("ssh", "SSH")
        ]),
        SettingsNode("git", "Git", [
            SettingsNode("git_paths", "Paths"), SettingsNode("git_config", "Config"),
            SettingsNode("git_advanced", "Advanced")
        ]),
        SettingsNode("plugins", "Plugins", pluginPages.map { SettingsNode($0.id, $0.plugin.name) })
    ]
    private var visibleRoots: [SettingsNode] = []
    private let outlineView = NSOutlineView()
    private let searchField = NSSearchField()
    private let content = NSStackView()
    private let settingsSplit = NSSplitView()
    private var didSetInitialDivider = false
    private var didClose = false

    init(store: AppSettingsStore, scriptsStore: ApplicationScriptsStore = .shared, source: (any RepositorySettingsDataSource)?, initialPage: String? = nil, initialScope: DistributedSettingsScope? = nil, pluginPages: [PluginSettingsPageEntry] = [], repositoryChanged: @escaping () -> Void) {
        self.store = store
        self.source = source
        self.repositoryChanged = repositoryChanged
        self.initialPage = initialPage
        self.scriptsStore = scriptsStore
        self.pluginPages = pluginPages
        for page in pluginPages { pageKeywords[page.id] = page.plugin.settings.map(\.caption).joined(separator: " ") }
        if let initialScope { Self.distributedPageScopes[initialPage ?? "detailed"] = initialScope }
        viewerDraft = store.fileViewerPreferences
        viewerRememberDraft = store.fileViewerRemember
        fontDraft = store.fontPreferences
        avatarDraft = store.avatarPreferences
        browseDisplayDraft = store.browseDisplayPreferences
        pullDraft = store.pullPreferences
        creationDraft = store.repositoryCreationPreferences
        checkoutDraft = store.checkoutBranchPreferences
        confirmationDraft = store.confirmationPreferences
        showDiffForAllParentsDraft = store.fileStatusListPreferences.showDiffForAllParents
        showGitGrepDraft = store.fileStatusListPreferences.showFindInCommitFilesGitGrep
        treeDraft = store.repositoryTreePreferences
        revisionSortDraft = store.revisionGridRuntime.sortOrder
        tagDraft = store.tagPreferences
        gridTooltipsDraft = store.revisionGridPreferences.showRevisionGridTooltips
        relativeDateDraft = store.revisionGridPreferences.relativeDate
        showGpgInformationDraft = store.revisionGridPreferences.showGpgInformation
        spellingDictionaryDraft = store.spellingDictionary
        fileHistoryDraft = store.revisionGridPreferences
        draft = store.preferences
        pushDraft = store.pushPreferences
        commitDraft = store.commitPreferences
        stashDraft = store.stashPreferences
        blameDraft = store.blamePreferences
        mergeDraft = store.mergePreferences
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { checklistTask?.cancel() }

    override func loadView() {

        let requestedPage = initialPage ?? Self.lastSelectedPage ?? "application"
        let sidebarWidth: CGFloat = 260
        let contentMinimumWidth = max(600, SettingsSourceHeader.minimumWidth + 36 + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 4)
        let paneHeight: CGFloat = 640
        let root = NSView(frame: NSRect(x: 0, y: 0, width: max(1040, 12 + sidebarWidth + 1 + contentMinimumWidth + 12), height: 720))
        let column = NSTableColumn(identifier: .init("Category"))
        column.width = sidebarWidth - 5
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = store.applicationRowHeight(minimum: 23)
        outlineView.indentationPerLevel = 17
        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.setAccessibilityIdentifier("SettingsTree")
        let sidebar = NSScrollView()
        sidebar.documentView = outlineView
        sidebar.autohidesScrollers = true
        sidebar.hasVerticalScroller = true
        sidebar.borderType = .bezelBorder
        searchField.placeholderString = "Type to find"
        searchField.delegate = self
        searchField.setAccessibilityIdentifier("SettingsSearch")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        let sidebarHolder = NSView(frame: NSRect(x: 0, y: 0, width: sidebarWidth, height: paneHeight))
        sidebarHolder.addSubview(searchField)
        sidebarHolder.addSubview(sidebar)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: sidebarHolder.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: sidebarHolder.trailingAnchor),
            searchField.topAnchor.constraint(equalTo: sidebarHolder.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: sidebarHolder.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: sidebarHolder.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            sidebar.bottomAnchor.constraint(equalTo: sidebarHolder.bottomAnchor)
        ])

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        let document = TopAlignedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        let contentScroll = NSScrollView(frame: NSRect(x: sidebarWidth + 1, y: 0, width: contentMinimumWidth, height: paneHeight))
        contentScroll.documentView = document
        contentScroll.autohidesScrollers = true
        contentScroll.hasVerticalScroller = true
        contentScroll.borderType = .bezelBorder
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])

        settingsSplit.isVertical = true
        settingsSplit.dividerStyle = .thin
        settingsSplit.addArrangedSubview(sidebarHolder)
        settingsSplit.addArrangedSubview(contentScroll)
        settingsSplit.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        settingsSplit.translatesAutoresizingMaskIntoConstraints = false
        sidebarHolder.widthAnchor.constraint(greaterThanOrEqualToConstant: sidebarWidth).isActive = true
        contentScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: contentMinimumWidth).isActive = true

        let ok = NSButton(title: "OK", target: self, action: #selector(saveAndClose))
        ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let apply = NSButton(title: "Apply", target: self, action: #selector(applySettings))
        apply.setAccessibilityIdentifier("Settings.Apply")
        instantSaveNotice.alignment = .right
        instantSaveNotice.isHidden = true
        instantSaveNotice.setAccessibilityIdentifier("Settings.InstantSaveNotice")
        let buttons = NSStackView(views: [instantSaveNotice, ok, cancel, apply])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(settingsSplit)
        root.addSubview(buttons)
        NSLayoutConstraint.activate([
            settingsSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            settingsSplit.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            settingsSplit.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            settingsSplit.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        view = root
        visibleRoots = roots
        outlineView.reloadData()
        goToCategory(requestedPage)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !didSetInitialDivider else { return }
        didSetInitialDivider = true
        settingsSplit.setPosition(230, ofDividerAt: 0)
        let prefix = pluginPages.contains { $0.id == currentCategoryID } ? "Plugin: " : ""
        panel?.title = "Settings - " + prefix + (currentCategoryID == "application" ? "Checklist" : allNodes.first { $0.id == currentCategoryID }?.title ?? "")
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SettingsNode)?.children.count ?? visibleRoots.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SettingsNode)?.children[index] ?? visibleRoots[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SettingsNode else { return false }
        return !node.children.isEmpty
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SettingsNode else { return nil }
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: node.title)
        label.font = store.applicationFont(size: 12, weight: node.id == "application" || node.id == "git" || node.id == "plugins" ? .bold : .regular)
        label.translatesAutoresizingMaskIntoConstraints = false
        let symbol: String = switch node.id {
        case "application": "checklist"
        case "general": "house"
        case "appearance", "colors": "paintpalette"
        case "sorting": "arrow.up.arrow.down"
        case "fonts": "textformat"
        case "revision_links": "link"
        case "build_server": "server.rack"
        case "scripts": "terminal"
        case "hotkeys": "keyboard"
        case "ssh": "key"
        case "git_paths": "folder"
        case "git_config": "slider.horizontal.3"
        case "plugins": "puzzlepiece.extension"
        default: "gearshape"
        }
        let icon = NSImageView(image: pluginPages.first { $0.id == node.id }?.plugin.icon ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(icon)
        if searchMatches.contains(node.id) {
            cell.wantsLayer = true
            cell.layer?.backgroundColor = ApplicationColors.resolved(.selectedTextBackgroundColor, for: cell)
            label.textColor = .selectedTextColor
        }
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.toolTip = node.title
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? SettingsNode else { return }
        showCategory(node)
    }

    func controlTextDidChange(_ obj: Notification) {
        searchSettings(searchField.stringValue)
    }

    private var allNodes: [SettingsNode] {
        func flatten(_ nodes: [SettingsNode]) -> [SettingsNode] { nodes.flatMap { [$0] + flatten($0.children) } }
        return flatten(roots)
    }

    var categoryIDs: [String] { allNodes.map(\.id) }
    var rootCategoryIDs: [String] { roots.map(\.id) }

    private func pathToCategory(_ id: String) -> [SettingsNode] {
        func path(_ nodes: [SettingsNode]) -> [SettingsNode]? {
            for node in nodes {
                if node.id == id { return [node] }
                if let children = path(node.children) { return [node] + children }
            }
            return nil
        }
        return path(roots) ?? Array(roots.prefix(1))
    }

    func goToCategory(_ id: String) {
        let path = pathToCategory(id)
        guard let node = path.last else { return }
        path.forEach { outlineView.expandItem($0) }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        if outlineView.selectedRow == row { showCategory(node) }
        else { outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        outlineView.scrollRowToVisible(row)
    }

    func searchSettings(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let words = query.split(separator: " ")
        searchMatches = query.isEmpty ? [] : allNodes.filter { node in
            node.title.lowercased().contains(query) || words.allSatisfy { (pageKeywords[node.id] ?? "").lowercased().contains($0) }
        }.map(\.id)

        for id in searchMatches {
            pathToCategory(id).dropLast().forEach { outlineView.expandItem($0) }
        }
        if outlineView.numberOfRows > 0 {
            outlineView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outlineView.numberOfRows), columnIndexes: IndexSet(integer: 0))
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchField, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        selectNextSearchMatch()
        return true
    }

    func selectNextSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        let next = searchMatches.firstIndex(of: currentCategoryID).map { ($0 + 1) % searchMatches.count } ?? 0
        goToCategory(searchMatches[next])
    }

    static let instantSaveNoticeText = "Changes on the selected page will be saved instantly. \nTherefore the Cancel button does NOT revert any changes made."

    static func isInstantSavePage(_ id: String) -> Bool { id == "application" }

    private let instantSaveNotice = NSTextField(labelWithString: instantSaveNoticeText)
    static let maximumContentSize = NSSize(width: 1280, height: 880)

    private func showCategory(_ node: SettingsNode) {
        view.window?.makeFirstResponder(nil)
        checklistTask?.cancel()
        currentCategoryID = node.id
        if allNodes.contains(where: { $0.id == node.id }) { Self.lastSelectedPage = node.id }
        instantSaveNotice.isHidden = !Self.isInstantSavePage(node.id)
        content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
        let title = node.id == "application" ? "Checklist" : node.title
        panel?.title = "Settings - \(title)"
        let heading = NSTextField(labelWithString: title)
        heading.font = AppSettingsStore.shared.applicationFont(size: 16, weight: .bold)
        content.addArrangedSubview(heading)
        if Self.globalOnlyPages.contains(node.id) {
            content.addArrangedSubview(SettingsSourceHeader(options: SettingsSourceHeader.globalOnly, selected: "global"))
        }
        switch node.id {
        case "application":
            showChecklist()
        case "general":
            let exactRenames = toggle("Follow exact renames and copies only", value: fileHistoryDraft.followRenamesInFileHistoryExactOnly) { self.fileHistoryDraft.followRenamesInFileHistoryExactOnly = $0 }
            exactRenames.isEnabled = fileHistoryDraft.followRenamesInFileHistory
            let submoduleStatus = toggle("Show submodule status in browse menu", value: browseDisplayDraft.showSubmoduleStatus) { self.browseDisplayDraft.showSubmoduleStatus = $0 }
            func updateSubmoduleStatus() {
                submoduleStatus.isEnabled = self.browseDisplayDraft.showChangedFilesOnCommitButton || self.browseDisplayDraft.showArtificialRevisionCounts
                if !submoduleStatus.isEnabled {
                    submoduleStatus.state = .off
                    self.browseDisplayDraft.showSubmoduleStatus = false
                }
            }
            updateSubmoduleStatus()
            content.addArrangedSubview(settingsGroup("Performance", [
                toggle("Show number of changed files on commit button", value: browseDisplayDraft.showChangedFilesOnCommitButton) { self.browseDisplayDraft.showChangedFilesOnCommitButton = $0; updateSubmoduleStatus() },
                toggle("Show number of changed files for artificial commits", value: browseDisplayDraft.showArtificialRevisionCounts) { self.browseDisplayDraft.showArtificialRevisionCounts = $0; updateSubmoduleStatus() },
                submoduleStatus,
                toggle("Show stash count on status bar in browse window", value: stashDraft.showStashCount) { self.stashDraft.showStashCount = $0 },
                toggle("Show ahead and behind information on status bar in browse window", value: browseDisplayDraft.showAheadBehind) { self.browseDisplayDraft.showAheadBehind = $0 },
                toggle("Check for uncommitted changes in checkout branch dialog", value: checkoutDraft.checkForUncommittedChanges) { self.checkoutDraft.checkForUncommittedChanges = $0 },
                commitsLimitRow()
            ]))
            let updateModules = CallbackButton(checkboxWithTitle: "Update submodules on checkout", target: nil, action: nil)
            updateModules.allowsMixedState = true
            updateModules.state = GeneralSettingsPresentation.checkState(checkoutDraft.updateSubmodulesOnCheckout)
            updateModules.callback = { [weak self, weak updateModules] in
                guard let self, let updateModules else { return }
                self.checkoutDraft.updateSubmodulesOnCheckout = GeneralSettingsPresentation.value(updateModules.state)
            }
            updateModules.target = updateModules
            updateModules.action = #selector(CallbackButton.invoke)
            let exactRow = NSStackView(views: [exactRenames])
            exactRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
            let pullActions: [(String, PullActionPreference)] = [
                ("Open pull dialog", .openDialog), ("Pull - merge", .merge), ("Pull - rebase", .rebase),
                ("Fetch", .fetch), ("Fetch all", .fetchAll), ("Fetch and prune all", .fetchPruneAll)
            ]
            content.addArrangedSubview(settingsGroup("Behaviour", [
                toggle("Close Process dialog when process succeeds", value: pullDraft.closeProcessOnSuccess) { self.pullDraft.closeProcessOnSuccess = $0 },
                toggle("Use histogram diff algorithm", value: viewerDraft.usesHistogram) { self.viewerDraft.usesHistogram = $0 },
                toggle("Include untracked files in autostash", value: pullDraft.includeUntrackedInAutoStash) { self.pullDraft.includeUntrackedInAutoStash = $0 },
                updateModules,
                toggle("Follow renames in file history", value: fileHistoryDraft.followRenamesInFileHistory) { self.fileHistoryDraft.followRenamesInFileHistory = $0; exactRenames.isEnabled = $0 },
                exactRow,
                toggle("Open last working directory on startup", value: draft.reopenLastRepository) { self.draft.reopenLastRepository = $0 },
                cloneDestinationRow(),
                popup("Default pull action", values: pullActions.map(\.0), selected: pullActions.first { $0.1 == pullDraft.defaultAction }!.0) { title in
                    self.pullDraft.defaultAction = pullActions.first { $0.0 == title }!.1
                },
                stepper("Revision grid quick search timeout [ms]", value: browseDisplayDraft.quickSearchTimeoutMilliseconds, range: 100...1_000_000) { self.browseDisplayDraft.quickSearchTimeoutMilliseconds = $0 }
            ]))
        case "git":
            content.addArrangedSubview(note("Select one of the subnodes to view or edit the Git settings"))
        case "git_paths":
            content.addArrangedSubview(gitExecutableRow())
            content.addArrangedSubview(note("The configured executable is used for newly opened repositories."))
        case "git_config", "git_advanced":
            showGitConfiguration(advanced: node.id == "git_advanced")
        case "sorting":
            let revisionSort = popup("Sort revisions by", values: RevisionSortOrder.allCases.map(\.settingsTitle), selected: revisionSortDraft.settingsTitle) { value in
                self.revisionSortDraft = RevisionSortOrder.allCases.first { $0.settingsTitle == value } ?? .gitDefault
            }
            revisionSort.toolTip = "Sorting revisions may delay rendering of the revision graph."
            let branchSort = popup("Sort branches by", values: RepositoryTreeSortBy.allCases.map(\.title), selected: treeDraft.sortBy.title) { value in
                self.treeDraft.sortBy = RepositoryTreeSortBy.allCases.first { $0.title == value } ?? .gitDefault
            }
            let branchOrder = popup("Order branches", values: RepositoryTreeSortOrder.allCases.map(\.settingsTitle), selected: treeDraft.sortOrder.settingsTitle) { value in
                self.treeDraft.sortOrder = RepositoryTreeSortOrder.allCases.first { $0.settingsTitle == value } ?? .descending
            }
            let branches = pathField("Prioritized branches", value: treeDraft.prioritizedBranchNames) { self.treeDraft.prioritizedBranchNames = $0 }
            branches.toolTip = "Regex to prioritize branch names in the left panel and commit info.\nThe branches matching the pattern will be shown before the others.\nSeparate the priorities with ';'."
            let remotes = pathField("Prioritized remotes", value: treeDraft.prioritizedRemoteNames) { self.treeDraft.prioritizedRemoteNames = $0 }
            remotes.toolTip = "Regex to prioritize remote names in the left panel and commit info.\nThe remotes matching the pattern will be shown before the others.\nSeparate the priorities with ';'."
            content.addArrangedSubview(settingsGroup("Sorting", [
                withHelp(revisionSort, tooltip: revisionSort.toolTip!, anchor: "sorting-sort-author-date", identifier: "Settings.Sorting.RevisionHelp"),
                branchSort,
                branchOrder,
                withHelp(branches, tooltip: branches.toolTip!, anchor: "sorting-sort-prioritized-branches", identifier: "Settings.Sorting.BranchesHelp"),
                withHelp(remotes, tooltip: remotes.toolTip!, anchor: "sorting-sort-prioritized-remotes", identifier: "Settings.Sorting.RemotesHelp")
            ]))
        case "fonts":
            var rows: [NSView] = []
            for role in ApplicationFontRole.allCases {
                let fallback = role == .application ? NSFont.systemFont(ofSize: 11) : NSFont.monospacedSystemFont(ofSize: role == .commit ? 12 : 11, weight: .regular)
                let font = fontDraft.font(role, fallback: fallback)
                let button = CallbackButton(title: "\(font.displayName ?? font.fontName), \(Int(font.pointSize))", target: nil, action: #selector(CallbackButton.invoke))
                button.font = font
                button.target = button
                button.setAccessibilityIdentifier("Settings.Font.\(role.rawValue)")
                button.callback = { [weak self] in
                    guard let self, let window = self.view.window else { return }
                    FontChooserDialog.present(on: window, font: font, fixedPitchOnly: role == .code) { chosen in
                        self.fontDraft.fonts[role] = StoredApplicationFont(chosen)
                        self.showCategory(SettingsNode("fonts", "Fonts"))
                    }
                }
                var controls: [NSView] = [button]
                if role == .code {
                    controls.append(toggle("Show end-of-line markers as glyph instead of \"\\r\\n\" etc.", value: fontDraft.showEolMarkerAsGlyph) { self.fontDraft.showEolMarkerAsGlyph = $0 })
                }
                let label = NSTextField(labelWithString: role.title)
                label.widthAnchor.constraint(equalToConstant: 130).isActive = true
                let line = NSStackView(views: [label] + controls)
                line.orientation = .horizontal
                line.alignment = .centerY
                line.spacing = 12
                rows.append(line)
            }
            content.addArrangedSubview(settingsGroup("Fonts (restart required)", rows))
            content.addArrangedSubview(note("Native macOS fonts replace Windows-specific font families."))
        case "appearance":
            content.addArrangedSubview(settingsGroup("General", [
                toggle("Show relative date instead of full date", value: relativeDateDraft) { self.relativeDateDraft = $0 },
                toggle("Show current branch names in the dashboard and the recent repositories dropdown menu", value: showRepoCurrentBranchDraft) { self.showRepoCurrentBranchDraft = $0 },
                popup("Truncate long filenames", values: TruncatePathMethod.allCases.map(\.rawValue), selected: draft.truncatePathMethod.rawValue) { value in
                    self.draft.truncatePathMethod = TruncatePathMethod(rawValue: value) ?? .none
                }
            ]))
            var authorRows: [NSView] = [
                toggle("Show author's avatar column in the commit graph", value: fileHistoryDraft.showAuthorAvatarColumn) { self.fileHistoryDraft.showAuthorAvatarColumn = $0 },
                toggle("Show author's avatar in the commit info view", value: avatarDraft.showInCommitInfo) { self.avatarDraft.showInCommitInfo = $0 },
                stepper("Cache images (days)", value: avatarDraft.cacheDays, range: 0...1000) { self.avatarDraft.cacheDays = $0 },
                withHelp(popup("Avatar provider", values: AvatarProvider.allCases.map(\.rawValue), selected: avatarDraft.provider.rawValue) { value in
                    self.avatarDraft.provider = AvatarProvider(rawValue: value) ?? .none
                    self.showCategory(SettingsNode("appearance", "Appearance"))
                }, tooltip: AppearanceSettingsPresentation.avatarProviderTooltip, anchor: "author-images-avatar-provider", identifier: "Settings.AvatarProviderHelp"),
                withHelp(popup("Fallback generated avatar style", values: AvatarFallback.allCases.map(\.rawValue), selected: avatarDraft.fallback.rawValue) { value in
                    self.avatarDraft.fallback = AvatarFallback(rawValue: value) ?? .authorInitials
                }, tooltip: AppearanceSettingsPresentation.fallbackTooltip, anchor: "author-images-avatar-fallback", identifier: "Settings.AvatarFallbackHelp")
            ]
            if avatarDraft.provider == .custom {
                authorRows.append(pathField("Custom avatar template", value: avatarDraft.customTemplate) { self.avatarDraft.customTemplate = $0 })
            }
            let clearImages = CallbackButton(title: "Clear image cache", target: nil, action: #selector(CallbackButton.invoke))
            clearImages.target = clearImages; clearImages.callback = { AvatarService.shared.clearCache() }
            authorRows.append(clearImages)
            content.addArrangedSubview(settingsGroup("Author images", authorRows))
            if avatarDraft.provider == .custom {
                content.addArrangedSubview(note("Separate providers with ;. Variables: {email}, {name}, {md5}, {sha1}, {sha256}, {imagesize}. <Default> and <None> use built-in providers."))
            }
            content.addArrangedSubview(note("Default sends email lookups to GitHub, then Gravatar. None with Author initials uses no network. Generated Gravatar fallbacks still contact Gravatar, even with None."))
            let dictionaries = ["None"] + CommitSpelling.availableDictionaries()
            let selectedDictionary = CommitSpelling.effectiveDictionary(spellingDictionaryDraft) ?? "None"
            content.addArrangedSubview(settingsGroup("Language", [
                popup("Dictionary for spelling checker", values: dictionaries, selected: selectedDictionary) { value in
                    self.spellingDictionaryDraft = value == "None" ? CommitSpelling.none : value
                }
            ]))
        case "colors":
            if colorDraft == nil { colorDraft = store.colorPreferences }
            let initialColors = store.colorPreferences
            let restartNeeded = NSTextField(labelWithString: "Restart required to apply changes")
            restartNeeded.textColor = .systemRed
            restartNeeded.setAccessibilityIdentifier("Settings.ColorsRestartNeeded")
            func updateRestartNeeded() { restartNeeded.isHidden = colorDraft == initialColors }
            content.addArrangedSubview(settingsGroup("Revision graph", [
                toggle("Multicolor branches", value: colorDraft!.multicolorBranches) { self.colorDraft?.multicolorBranches = $0; updateRestartNeeded() },
                toggle("Draw alternate background", value: colorDraft!.alternateRows) { self.colorDraft?.alternateRows = $0; updateRestartNeeded() },
                toggle("Draw non relatives graph gray", value: colorDraft!.nonRelativeGraphGray) { self.colorDraft?.nonRelativeGraphGray = $0; updateRestartNeeded() },
                toggle("Draw non relatives text gray", value: colorDraft!.nonRelativeTextGray) { self.colorDraft?.nonRelativeTextGray = $0; updateRestartNeeded() },
                toggle("Highlight authored revisions", value: colorDraft!.highlightAuthored) { self.colorDraft?.highlightAuthored = $0; updateRestartNeeded() },
                toggle("Fill git ref labels", value: colorDraft!.fillRefLabels) { self.colorDraft?.fillRefLabels = $0; updateRestartNeeded() }
            ]))
            let themes = ["Native system colors"] + store.availableThemeFiles
            let themePopup = CallbackPopUpButton()
            themePopup.addItems(withTitles: themes)
            themePopup.selectItem(withTitle: colorDraft!.themeFile.isEmpty ? themes[0] : colorDraft!.themeFile)
            themePopup.callback = { [weak self, weak themePopup] in
                guard let self, let value = themePopup?.titleOfSelectedItem else { return }
                self.colorDraft?.themeFile = value == themes[0] ? "" : value
                if value == "invariant.css" || value == "light+.css" { self.draft.theme = .light }
                if value == "dark.css" || value == "dark+.css" { self.draft.theme = .dark }
                updateRestartNeeded()
            }
            themePopup.target = themePopup
            themePopup.action = #selector(CallbackPopUpButton.invoke)
            let folders = NSPopUpButton(frame: .zero, pullsDown: true)
            folders.addItem(withTitle: "Open theme folder")
            for (title, url) in [("Application folder", ApplicationThemeReader.bundledDirectory), ("User folder", ApplicationThemeReader.userDirectory)] {
                let item = CallbackMenuItem(title: title, action: #selector(CallbackMenuItem.invoke), keyEquivalent: "")
                item.target = item
                item.callback = { [weak self] in
                    do {
                        if url == ApplicationThemeReader.userDirectory { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
                        NSWorkspace.shared.open(url)
                    } catch {
                        if let panel = self?.panel { Task { await MutationDialogs.showError(error, title: "Themes", window: panel) } }
                    }
                }
                folders.menu?.addItem(item)
            }
            let themeRow = NSStackView(views: [themePopup, folders])
            themeRow.spacing = 8
            content.addArrangedSubview(settingsGroup("Theme", [
                restartNeeded,
                themeRow,
                toggle("Colorblind", value: colorDraft!.colorblind) { self.colorDraft?.colorblind = $0; updateRestartNeeded() },
                popup("Appearance", values: ApplicationTheme.allCases.map(\.rawValue), selected: draft.theme.rawValue) { value in
                    self.draft.theme = ApplicationTheme(rawValue: value) ?? .system
                }
            ]))
            updateRestartNeeded()
            content.addArrangedSubview(note("Custom themes use upstream application-color CSS files in the user themes folder. Reopen this page after adding a file. AppKit retains ownership of system chrome."))
        case "browse":
            NativeShellProvider.shared.refresh()
            content.addArrangedSubview(settingsGroup("General", [
                formRow("Default shell", NativeShellSettingsControl(provider: NativeShellProvider.shared, selected: draft.defaultShell) { [weak self] value in self?.draft.defaultShell = value }),
                pathField("Console shell", value: draft.shellPath) { self.draft.shellPath = $0 },
                toggle("Show file history in the main window", value: fileHistoryDraft.useBrowseForFileHistory) { self.fileHistoryDraft.useBrowseForFileHistory = $0 },
                toggle("Show blame in diff viewer", value: blameDraft.useDiffViewerForBlame) { self.blameDraft.useDiffViewerForBlame = $0 },
                toggle("Show 'Find in commit files using git-grep'", value: showGitGrepDraft) { self.showGitGrepDraft = $0 },
                toggle("Show revision tooltips (restart required)", value: gridTooltipsDraft) { self.gridTooltipsDraft = $0 }
            ]))
            content.addArrangedSubview(settingsGroup("Tabs (restart required)", [
                toggle("Show the Console tab", value: draft.showConsoleTab) { self.draft.showConsoleTab = $0 },
                toggle("Show GPG information", value: showGpgInformationDraft) { self.showGpgInformationDraft = $0 },
                toggle("Show output history as tab (otherwise as panel)", value: draft.showOutputHistoryAsTab) { self.draft.showOutputHistoryAsTab = $0 },
                stepper("Output history depth (0 to disable):", value: draft.outputHistoryDepth, range: 0...10000) { self.draft.outputHistoryDepth = $0 }
            ]))
        case "blame":
            content.addArrangedSubview(settingsGroup("Blame settings", [
                toggle("Ignore whitespace", value: blameDraft.ignoreWhitespace) { self.blameDraft.ignoreWhitespace = $0 },
                toggle("Detect moved or copied lines within blamed file", value: blameDraft.detectCopyInFile, toolTip: Self.blameWarning) { self.blameDraft.detectCopyInFile = $0 },
                toggle("Detect moved or copied lines from all files in same commit", value: blameDraft.detectCopyInAll, toolTip: Self.blameWarning) { self.blameDraft.detectCopyInAll = $0 }
            ]))
            content.addArrangedSubview(settingsGroup("Display result settings", [
                toggle("Display author first", value: blameDraft.displayAuthorFirst) { self.blameDraft.displayAuthorFirst = $0 },
                toggle("Show author", value: blameDraft.showAuthor) { self.blameDraft.showAuthor = $0 },
                toggle("Show author date", value: blameDraft.showAuthorDate) { self.blameDraft.showAuthorDate = $0 },
                toggle("Show author time", value: blameDraft.showAuthorTime) { self.blameDraft.showAuthorTime = $0 },
                toggle("Show line numbers", value: blameDraft.showLineNumbers) { self.blameDraft.showLineNumbers = $0 },
                toggle("Show original file path", value: blameDraft.showOriginalFilePath) { self.blameDraft.showOriginalFilePath = $0 },
                toggle("Show author avatar", value: blameDraft.showAuthorAvatar) { self.blameDraft.showAuthorAvatar = $0 }
            ]))
        case "detailed":
            showDetailedSettings()
        case "diff":
            let saveDefaults = CallbackButton(title: "Save current view settings as default", target: nil, action: #selector(CallbackButton.invoke))
            saveDefaults.target = saveDefaults
            saveDefaults.toolTip = """
            Saves all current view settings as the default for future sessions.
            Note: The checkboxes 'Remember the "xyz" preference' only affect the running instance
            as long as the default has not been saved. These preference values are held in memory
            and must be explicitly saved to become persistent defaults.
            """
            saveDefaults.callback = { [weak self] in
                guard let self else { return }
                self.store.saveCurrentViewSettingsAsDefault()
                self.draft.diffContextLines = self.store.preferences.diffContextLines
                self.draft.ignoreWhitespace = self.store.preferences.ignoreWhitespace
            }
            content.addArrangedSubview(settingsGroup("General", [
                saveDefaults,
                toggle("Remember the 'Ignore whitespaces' preference", value: viewerRememberDraft.whitespace) { self.viewerRememberDraft.whitespace = $0 },
                toggle("Remember the 'Show nonprinting characters' preference", value: viewerRememberDraft.nonPrinting) { self.viewerRememberDraft.nonPrinting = $0 },
                toggle("Remember the 'Show entire file' preference", value: viewerRememberDraft.entireFile) { self.viewerRememberDraft.entireFile = $0 },
                toggle("Remember the 'Diff appearance' preference", value: viewerRememberDraft.diffAppearance, toolTip: "Diff appearance: patch (default), Git word-diff or Difftastic.") { self.viewerRememberDraft.diffAppearance = $0 },
                toggle("Remember the 'Number of context lines' preference", value: viewerRememberDraft.contextLines) { self.viewerRememberDraft.contextLines = $0 },
                toggle("Remember the 'Show syntax highlighting' preference", value: viewerRememberDraft.syntaxHighlighting) { self.viewerRememberDraft.syntaxHighlighting = $0 },
                toggle("Omit uninteresting changes from combined diff", value: viewerDraft.omitUninterestingDiff) { self.viewerDraft.omitUninterestingDiff = $0 },
                toggle("Enable automatic continuous scroll (without Option key)", value: draft.automaticContinuousScroll) { self.draft.automaticContinuousScroll = $0 },
                toggle("Open Submodule Diff in separate window", value: draft.openSubmoduleDiffInSeparateWindow) { self.draft.openSubmoduleDiffInSeparateWindow = $0 },
                toggle("Show file differences for all parents in browse dialog", value: showDiffForAllParentsDraft, toolTip: ChangedFilesViewController.showDiffForAllParentsToolTip) { self.showDiffForAllParentsDraft = $0 },
                toggle("Show all available difftools", value: viewerDraft.showAvailableDiffTools,
                       toolTip: "Show all configured difftools in a dropdown.\nThe primary difftool can still be selected by clicking the main menu entry.") { self.viewerDraft.showAvailableDiffTools = $0 },
                stepper("Vertical ruler position [chars]", value: viewerDraft.verticalRulerPosition, range: 0...1000) { self.viewerDraft.verticalRulerPosition = $0 },
                stepper("Max file size for diff view [MB]", value: viewerDraft.maxDiffFileSizeMegabytes, range: FilePreviewLimit.range) { self.viewerDraft.maxDiffFileSizeMegabytes = $0 }
            ]))
            let reverseColors = toggle("Reverse background color", value: viewerDraft.reverseGitColoring, toolTip: "Color the background at changes (invert colors).") { self.viewerDraft.reverseGitColoring = $0 }
            reverseColors.isEnabled = viewerDraft.useGitColoring
            content.addArrangedSubview(settingsGroup("Diff coloring", [
                toggle("Git coloring", value: viewerDraft.useGitColoring, toolTip: "Use Git coloring engine to show moved code etc.") { self.viewerDraft.useGitColoring = $0; reverseColors.isEnabled = $0 },
                reverseColors
            ]))
        case "commit":
            content.addArrangedSubview(settingsGroup("Behaviour", [
                toggle("Provide auto-completion in commit dialog", value: draft.provideAutocompletion) { self.draft.provideAutocompletion = $0 },
                toggle("Show errors when staging files", value: draft.showErrorsWhenStagingFiles) { self.draft.showErrorsWhenStagingFiles = $0 },
                toggle("Ensure the second line of commit message is empty", value: commitDraft.ensureSecondLineEmpty) { self.commitDraft.ensureSecondLineEmpty = $0 },
                toggle("Compose commit messages in Commit dialog\n(otherwise the message will be requested during commit)", value: draft.composeCommitMessages) {
                    self.draft.composeCommitMessages = $0
                },
                stepper("Number of previous messages in commit dialog", value: commitDraft.historyLimit, range: 1...999) { self.commitDraft.historyLimit = $0 },
                toggle("Remember 'Amend commit' checkbox on commit form close", value: commitDraft.rememberAmendState) { self.commitDraft.rememberAmendState = $0 },
                settingsGroup("Show additional buttons in commit button area", [
                    toggle("Commit & Push", value: commitDraft.showCommitAndPush) { self.commitDraft.showCommitAndPush = $0 },
                    toggle("Reset Unstaged Changes", value: commitDraft.showResetUnstaged) { self.commitDraft.showResetUnstaged = $0 },
                    toggle("Reset All Changes", value: commitDraft.showResetAll) { self.commitDraft.showResetAll = $0 }
                ])
            ]))
        case "revision_links":
            showRevisionLinks()
        case "build_server":
            showBuildServerSettings()
        case "plugins":
            content.addArrangedSubview(note("Select one of the subnodes to view or edit the settings of a Git Extensions Plugin."))
        case "scripts":
            showScripts()
        case "hotkeys":
            showHotkeys()
        case "ssh":
            content.addArrangedSubview(settingsGroup("Specify which ssh client to use", sshClientControls()))
            content.addArrangedSubview(note("PuTTY/Pageant controls are Windows-only."))
        case "advanced":
            content.addArrangedSubview(settingsGroup("Checkout", [
                toggle("Always show checkout dialog", value: checkoutDraft.alwaysShowDialog) { self.checkoutDraft.alwaysShowDialog = $0 },
                toggle("Use last chosen \"local changes\" action as default action.\nThis action will be performed without warning while checking out branch.",
                       value: checkoutDraft.useDefaultLocalChangesAction) { self.checkoutDraft.useDefaultLocalChangesAction = $0 }
            ]))
            let symbols = [("_", "_"), ("-", "-"), ("(none)", "")]
            let symbol = popup("Symbol to use:", values: symbols.map(\.0),
                               selected: symbols.first { $0.1 == checkoutDraft.branchNameReplacement }?.0 ?? "_") { title in
                self.checkoutDraft.branchNameReplacement = symbols.first { $0.0 == title }?.1 ?? "_"
            }
            (symbol as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = checkoutDraft.autoNormaliseBranchName }
            content.addArrangedSubview(settingsGroup("General", [
                toggle("Don't show help images", value: draft.dontShowHelpImages) { self.draft.dontShowHelpImages = $0 },
                toggle("Always show advanced options", value: pushDraft.showAdvancedOptions) { self.pushDraft.showAdvancedOptions = $0 },
                toggle("Auto normalise branch name", value: checkoutDraft.autoNormaliseBranchName) { enabled in
                    self.checkoutDraft.autoNormaliseBranchName = enabled
                    (symbol as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSControl }.forEach { $0.isEnabled = enabled }
                },
                symbol
            ]))
            content.addArrangedSubview(settingsGroup("Commit", [
                toggle("Push forced with lease when Commit & Push action is performed with Amend option checked", value: commitDraft.forceWithLeaseAfterAmend) {
                    self.commitDraft.forceWithLeaseAfterAmend = $0
                }
            ]))
            content.addArrangedSubview(pathField("Signing key:", value: draft.signingKey) { self.draft.signingKey = $0 })
            content.addArrangedSubview(note("The Commit window can use Git's configured signing behavior, disable signing, sign with the default key, or pass this key explicitly."))
        case "confirmations":
            func autoPop(_ title: String, _ value: PullAutoPopPreference, _ changed: @escaping (PullAutoPopPreference) -> Void) -> NSView {
                let titles: [PullAutoPopPreference: String] = [.ask: "Ask", .always: "Apply stash automatically", .never: "Keep stash"]
                return popup(title, values: [.ask, .always, .never].map { titles[$0]! }, selected: titles[value]!) { selected in
                    changed(titles.first { $0.value == selected }?.key ?? .ask)
                }
            }
            content.addArrangedSubview(settingsGroup("Commits:", [
                toggle("Amend last commit", value: commitDraft.confirmAmend) { self.commitDraft.confirmAmend = $0 },
                toggle("Undo last commit", value: confirmUndoLastCommitDraft) { self.confirmUndoLastCommitDraft = $0 },
                toggle("Commit when no branch is currently checked out (headless state)", value: commitDraft.confirmDetachedHead) { self.commitDraft.confirmDetachedHead = $0 },
                toggle("Rebase on top of selected commit", value: !confirmationDraft.dontConfirmRebase) { self.confirmationDraft.dontConfirmRebase = !$0 }
            ]))
            content.addArrangedSubview(settingsGroup("Branches:", [
                toggle("Fetch and prune branches", value: pullDraft.confirmFetchAndPruneAll) { self.pullDraft.confirmFetchAndPruneAll = $0 },
                toggle("Push a new branch for the remote", value: pushDraft.confirmNewBranch) { self.pushDraft.confirmNewBranch = $0 },
                toggle("Add a tracking reference for newly pushed branch", value: pushDraft.confirmAddTrackingReference) { self.pushDraft.confirmAddTrackingReference = $0 },
                toggle("Delete unmerged branches", value: !checkoutDraft.dontConfirmDeleteUnmerged) { self.checkoutDraft.dontConfirmDeleteUnmerged = !$0 },
                toggle("Checkout branch using left panel", value: checkoutDraft.confirmDirectCheckout) { self.checkoutDraft.confirmDirectCheckout = $0 }
            ]))
            content.addArrangedSubview(settingsGroup("Stash:", [
                autoPop("Apply stashed changes after successful checkout:", checkoutDraft.autoPopStash) { self.checkoutDraft.autoPopStash = $0 },
                autoPop("Apply stashed changes after successful pull:", pullDraft.autoPopStash) { self.pullDraft.autoPopStash = $0 },
                toggle("Drop stash", value: !stashDraft.dontConfirmDrop) { self.stashDraft.dontConfirmDrop = !$0 }
            ]))
            content.addArrangedSubview(settingsGroup("Rebase / conflict resolution:", [
                toggle("Resolve conflicts", value: !confirmationDraft.dontConfirmResolveConflicts) { self.confirmationDraft.dontConfirmResolveConflicts = !$0 },
                toggle("Commit changes after conflicts have been resolved", value: !confirmationDraft.dontConfirmCommitAfterConflictsResolved) {
                    self.confirmationDraft.dontConfirmCommitAfterConflictsResolved = !$0
                },
                toggle("Confirm for the second time to abort a merge", value: !confirmationDraft.dontConfirmSecondAbortConfirmation) {
                    self.confirmationDraft.dontConfirmSecondAbortConfirmation = !$0
                }
            ]))
            content.addArrangedSubview(settingsGroup("Submodules:", [
                popup("Update submodules on checkout:", values: ["Ask", "Yes", "No"],
                      selected: confirmationDraft.dontConfirmUpdateSubmodulesOnCheckout.map { $0 ? "Yes" : "No" } ?? "Ask") { title in
                    self.confirmationDraft.dontConfirmUpdateSubmodulesOnCheckout = title == "Ask" ? nil : title == "Yes"
                }
            ]))
            content.addArrangedSubview(settingsGroup("Worktrees:", [
                toggle("Switch worktree", value: !confirmationDraft.dontConfirmSwitchWorktree) { self.confirmationDraft.dontConfirmSwitchWorktree = !$0 }
            ]))
        default:
            if let page = pluginPages.first(where: { $0.id == node.id }) {
                let editor: PluginSettingsViewController
                if let existing = pluginEditors[node.id] { editor = existing }
                else {
                    let credentials = page.plugin is GitHubRepositoryPlugin
                        ? GitHubAccountSettingsController(host: page.host, settings: page.plugin.settings, embeddedCredentials: true) : nil
                    editor = PluginSettingsViewController(settings: page.plugin.settings, host: page.host, embedded: true, additionalContent: credentials)
                    pluginEditors[node.id] = editor
                    addChild(editor)
                    _ = editor.view
                }
                content.addArrangedSubview(editor.view)
                editor.view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
                panel?.title = "Settings - Plugin: " + page.plugin.name
            } else { assertionFailure("Unregistered settings page: \(node.id)") }
        }
        func labels(_ view: NSView) -> [String] {
            let own: [String]
            if let button = view as? NSButton { own = [button.title] }
            else if let label = view as? NSTextField, !label.isEditable { own = [label.stringValue] }
            else { own = [] }
            return own + view.subviews.flatMap(labels)
        }
        pageKeywords[node.id] = (Self.searchKeywords[node.id] ?? "") + " " + labels(content).joined(separator: " ")
        content.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        SettingsFormRow.layOut(in: content)
    }

    private static let globalOnlyPages: Set<String> = [
        "application", "general", "appearance", "sorting", "colors", "fonts", "scripts", "hotkeys", "advanced", "confirmations",
        "browse", "commit", "diff", "blame", "ssh", "git_paths"
    ]

    private static let blameWarning = "Could prevent blame to calculate the accurate line number when blaming previous revisions."

    private static let searchKeywords: [String: String] = [
        "application": "Checklist Git version username email editor merge tool diff tool repair save rescan check settings startup",
        "general": "Performance show number changed files artificial commits submodules status stash count ahead behind uncommitted checkout Behaviour close process dialog succeeds histogram diff algorithm untracked autostash open last working directory startup revision grid quick search timeout milliseconds maximum revisions unlimited default clone destination Pull button action update submodules checkout",
        "appearance": "relative date full date truncate long filenames compact trim start file name only Theme system light dark show current branch names dashboard recent repositories dropdown menu author avatar image Gravatar GitHub custom template provider fallback initials cache days clear dictionary spelling checker",
        "sorting": "Sort revisions by author date topology Sort branches by order branches natural alphabetical version Git default prioritized branches remotes regex",
        "colors": "Theme colorblind multicolor branches non relative graph gray fill ref labels alternate row background highlight authored revisions text user themes folder diff added removed context hunk line selected graph colors reset defaults",
        "fonts": "Code font application font commit font monospace font restart end of line markers glyph",
        "revision_links": "Revision links regex regular expression link caption URL enabled add remove global local distributed effective",
        "build_server": "Build server integration provider project URL credentials enabled status icon text report interval timeout global local distributed effective",
        "scripts": "Name Event Command Enabled Arguments Execute on event Icon or associated file path Ask confirmation Is PowerShell script Run in background Show in RevisionGrid",
        "hotkeys": "Keyboard shortcuts category command modifiers key override reset clear conflicts Scripts",
        "advanced": "Checkout always show checkout dialog use last chosen local changes action default General don't show help images always show advanced options auto normalise branch name symbol Commit push forced with lease amend signing key configured default disable sign",
        "confirmations": "Confirm actions commits amend undo last commit headless rebase selected branches fetch prune push new branch tracking reference delete unmerged checkout left panel stash apply checkout pull drop conflict resolution resolve commit second abort merge submodules update worktrees switch worktree",
        "detailed": "Settings source get remote branches directly from remote add merge log messages count Revision graph merge lanes common parent render diagonals straighten",
        "browse": "Console shell Show the Console tab Default shell Terminal iTerm2 Find in commit files git-grep Browse repository window tabs revision tooltips file history blame diff viewer GPG information output history depth",
        "blame": "Blame options ignore whitespace detect moved copied lines this file all files display author first date time line numbers original file path avatar",
        "commit": "Behaviour provide auto-completion autocompletion show errors when staging files ensure second line empty compose commit messages requested during commit number of previous messages remember amend additional buttons push reset unstaged all changes",
        "diff": "Omit uninteresting changes combined diff all parents available difftools vertical ruler position chars max file size Diff viewer remember whitespace nonprinting entire file context lines appearance highlighting syntax continuous scroll submodule separate window save current view default Git coloring reverse background color",
        "ssh": "OpenSSH executable credential helpers macOS agent Keychain",
        "git": "Select subnodes view edit Git settings",
        "git_paths": "Git executable path newly opened repositories",
        "git_config": "User name email editor commit template credential helper line endings autocrlf files content encoding configure known diff merge tools guitool path command suggest browse global local system effective",
        "git_advanced": "pull rebase fetch prune merge autostash rebase autosquash update refs rerere enabled autoupdate fast-forward status showuntrackedfiles untrackedcache cache fsmonitor file system monitor daemon",
        "plugins": "Native plugins trusted application code configuration global repository preferences identifiers"
    ]

    private func showChecklist() {
        checklist = []
        content.addArrangedSubview(note("Checking settings…"))
        let executable = URL(fileURLWithPath: (draft.gitExecutablePath as NSString).expandingTildeInPath)
        checklistTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let directory = try await source?.settingsDirectories().working ?? FileManager.default.temporaryDirectory
                let checks = try await GitSettingsChecklist.load(executableURL: executable, directory: directory)
                guard !Task.isCancelled, currentCategoryID == "application" else { return }
                checklist = checks
                store.recordSettingsCheck(allValid: !checks.isEmpty && checks.allSatisfy { $0.status == .valid })
                renderChecklist()
            } catch {
                guard !Task.isCancelled, currentCategoryID == "application" else { return }
                checklist = [.init(kind: .git, status: .invalid, message: error.localizedDescription)]
                renderChecklist()
            }
        }
    }

    private func renderChecklist() {
        content.arrangedSubviews.dropFirst(2).forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
        content.addArrangedSubview(note("The checklist below validates the basic settings needed for Git Extensions to work properly."))

        for check in checklist where check.kind != .editor {
            let button = CallbackButton(title: check.message, target: nil, action: #selector(CallbackButton.invoke))
            button.target = button
            button.callback = { [weak self] in self?.repair(check) }
            button.alignment = .left
            button.setButtonType(.momentaryPushIn)
            button.bezelStyle = .regularSquare
            button.cell?.wraps = true
            button.cell?.lineBreakMode = .byWordWrapping
            button.setAccessibilityIdentifier("SettingsCheck.\(check.kind.rawValue)")
            let color: NSColor = switch check.status { case .valid: .systemGreen; case .warning: .systemYellow; case .invalid: .systemRed }
            button.bezelColor = color.withAlphaComponent(0.22)
            button.image = NSImage(systemSymbolName: check.status == .valid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: "\(check.status)")
            button.imagePosition = .imageLeft
            button.contentTintColor = color
            let row = NSStackView(views: [button])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.detachesHiddenViews = false
            row.distribution = .fill
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 430).isActive = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let repairButton = CallbackButton(title: "Repair", target: nil, action: #selector(CallbackButton.invoke))
            repairButton.target = repairButton
            repairButton.callback = { [weak self] in self?.repair(check) }
            repairButton.setAccessibilityIdentifier("SettingsRepair.\(check.kind.rawValue)")
            repairButton.isHidden = check.status == .valid
            row.addArrangedSubview(repairButton)
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
        }
        content.addArrangedSubview(toggle("Check settings at startup (disables automatically if all settings are correct)", value: store.checkSettingsAtStartup) { [weak self] in self?.store.checkSettingsAtStartup = $0 })
        let rescan = CallbackButton(title: "Save and rescan", target: nil, action: #selector(CallbackButton.invoke))
        rescan.target = rescan
        rescan.callback = { [weak self] in self?.saveSettings(closeAfter: false) }
        content.addArrangedSubview(rescan)
    }

    private func repair(_ check: GitSettingsCheck) {
        switch check.kind {
        case .git:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let executable = await GitSettingsChecklist.locateGit()
                let alert = NSAlert()
                alert.messageText = "Locate git"
                alert.addButton(withTitle: "OK")
                if let executable {
                    alert.informativeText = "Git can be run using: \(executable.path)"
                } else {
                    alert.alertStyle = .critical
                    alert.informativeText = "The command to run git could not be determined automatically.\nPlease make sure that Git is installed (run xcode-select --install to install the Command Line Developer Tools, or install Git with Homebrew) or set the correct command manually."
                }
                if let window = panel ?? view.window {
                    await withCheckedContinuation { continuation in
                        alert.beginSheetModal(for: window) { _ in continuation.resume() }
                    }
                }
                goToCategory("git_paths")
                if let executable {
                    draft.gitExecutablePath = executable.path
                    saveSettings(closeAfter: false)
                }
            }
        case .identity, .editor:
            Self.configPageScopes["git_config"] = .global
            goToCategory("git_config")
        case .mergeTool, .diffTool:
            if check.status == .valid { saveSettings(closeAfter: false) }
            else { Self.configPageScopes["git_config"] = .global; goToCategory("git_config") }
        }
    }

    private func showGitConfiguration(advanced: Bool) {
        let scopes = GitSettingsScope.allCases.filter { source != nil || $0 != .local }
        let header = SettingsSourceHeader(options: scopes.map { ($0.rawValue, $0.title) }, selected: configScope.rawValue)
        header.setAccessibilityIdentifier("Settings.gitScope")
        header.onChange = { [weak self] id in
            guard let self else { return }
            self.configScope = GitSettingsScope(rawValue: id) ?? .effective
            self.showCategory(SettingsNode(advanced ? "git_advanced" : "git_config", advanced ? "Advanced" : "Config"))
        }
        content.addArrangedSubview(header)
        guard let loaded = configValues[configScope] else {
            content.addArrangedSubview(note("Loading Git configuration…"))
            guard !loadingConfig else { return }
            loadingConfig = true
            let scope = configScope
            Task {
                do {
                    supportsUpdateRefs = GitVersionFeatures.supportsUpdateRefs(await UserEnvironmentInformation.gitVersion() ?? "")
                    if let source { configValues[scope] = try await source.loadGitSettings(scope) }
                    else { configValues[scope] = try await GitSettingsConfiguration.loadGlobal(scope, executableURL: URL(fileURLWithPath: (draft.gitExecutablePath as NSString).expandingTildeInPath)) }
                    loadingConfig = false
                    if currentCategoryID == "git_config" || currentCategoryID == "git_advanced" {
                        showCategory(SettingsNode(currentCategoryID, currentCategoryID == "git_advanced" ? "Advanced" : "Config"))
                    }
                } catch {
                    loadingConfig = false
                    if currentCategoryID == "git_config" || currentCategoryID == "git_advanced" {
                        content.addArrangedSubview(note(error.localizedDescription))
                    }
                }
            }
            return
        }
        let scope = configScope
        let readOnly = scope == .effective || scope == .system
        func value(_ key: String) -> String { configEdits[scope]?[key] ?? loaded[key]?.last ?? "" }
        let grid = SettingsGridLayout(compact: advanced)
        @discardableResult func field(_ key: String, _ label: String, fill: Bool = true, browse: Bool = false, pickerMessage: String? = nil, allowedExtensions: [String]? = nil) -> CallbackTextField {
            let control = CallbackTextField(string: value(key))
            control.delegate = control
            control.isEnabled = !readOnly && (loaded[key]?.count ?? 0) <= 1
            control.callback = { [weak self, weak control] in
                guard let self, let control else { return }
                self.configEdits[scope, default: [:]][key] = control.stringValue
            }
            var button: CallbackButton?
            if browse {
                let browseButton = CallbackButton(title: "Browse", target: nil, action: #selector(CallbackButton.invoke))
                browseButton.target = browseButton
                browseButton.isEnabled = control.isEnabled
                browseButton.callback = { [weak self, weak control] in
                    guard let self, let control, let owner = self.panel else { return }
                    let picker = NSOpenPanel()
                    picker.canChooseDirectories = false
                    picker.allowsMultipleSelection = false
                    if let pickerMessage { picker.message = pickerMessage; picker.title = pickerMessage }
                    if let allowedExtensions { picker.allowedContentTypes = allowedExtensions.compactMap { UTType(filenameExtension: $0) } }
                    picker.beginSheetModal(for: owner) { result in
                        guard result == .OK, let url = picker.url else { return }
                        control.stringValue = url.path
                        control.callback?()
                    }
                }
                button = browseButton
            }
            content.addArrangedSubview(grid.row(label, control, fill: fill, button: button))
            if !readOnly, (loaded[key]?.count ?? 0) > 1 { content.addArrangedSubview(note("\(key) has multiple values; preserved without collapsing them.")) }
            return control
        }
        content.addArrangedSubview(note(readOnly ? "Effective and System values are read-only. Select Global or Local to edit." : "Blank / Not set removes this scope's override. Other scopes and unrelated keys are preserved."))
        func suggestions(_ key: String, _ label: String, _ values: [String], button: CallbackButton? = nil) {
            let edit = CallbackComboBox()
            edit.setAccessibilityLabel(label)
            edit.addItems(withObjectValues: values)
            edit.stringValue = value(key)
            edit.completes = true
            edit.delegate = edit
            edit.isEnabled = !readOnly && (loaded[key]?.count ?? 0) <= 1
            edit.callback = { [weak self, weak edit] in
                guard let self, let edit else { return }
                self.configEdits[scope, default: [:]][key] = edit.stringValue
            }
            content.addArrangedSubview(grid.row(label, edit, fill: button == nil, button: button))
            if !readOnly, (loaded[key]?.count ?? 0) > 1 { content.addArrangedSubview(note("\(key) has multiple values; preserved without collapsing them.")) }
        }
        if advanced {
            for setting in GitAdvancedSettingsPresentation.settings {
                if setting.key == "rebase.updaterefs", !supportsUpdateRefs { continue }
                let title = GitAdvancedSettingsPresentation.title(key: setting.key, description: setting.description)
                let help = CallbackButton(title: "", target: nil, action: #selector(CallbackButton.invoke))
                help.target = help
                help.image = AppKitFactory.resourceImage("Information", accessibilityDescription: "Git documentation of \(setting.key)")
                help.isBordered = false
                help.toolTip = setting.documentationURL.absoluteString
                help.callback = { NSWorkspace.shared.open(setting.documentationURL) }
                suggestions(setting.key, title, [""] + setting.values, button: help)
            }
            grid.activate(in: content)
        } else {
            field("user.name", "User name", fill: false); field("user.email", "User email", fill: false)
            if scope != .effective { suggestions("credential.helper", "Credential helper", GitSettingsTools.credentialHelpers) }
            suggestions("core.editor", "Editor", GitSettingsTools.editors(configured: draft.editorPath))
            for kind in ["merge", "diff"] {
                let merge = kind == "merge"
                let root = "\(kind).guitool"
                let prefix = "\(kind)tool"
                let toolField = CallbackComboBox()
                toolField.addItems(withObjectValues: GitSettingsTools.names)
                toolField.completes = true
                toolField.delegate = toolField
                toolField.stringValue = value(root)
                if merge, toolField.stringValue.isEmpty, configEdits[scope]?[root] == nil { toolField.stringValue = value("merge.tool") }
                toolField.isEnabled = !readOnly && (loaded[root]?.count ?? 0) <= 1
                let pathField = CallbackTextField(string: "")
                let commandField = CallbackTextField(string: "")
                pathField.delegate = pathField
                commandField.delegate = commandField
                for (suffix, control) in [("Tool", toolField as NSControl), ("Path", pathField), ("Command", commandField)] {
                    control.setAccessibilityIdentifier("Settings.\(kind).\(suffix)")
                }
                let browse = CallbackButton(title: "Browse", target: nil, action: #selector(CallbackButton.invoke))
                browse.target = browse
                let suggest = CallbackButton(title: "Suggest", target: nil, action: #selector(CallbackButton.invoke))
                suggest.target = suggest
                let populate: () -> Void = { [weak self, weak toolField, weak pathField, weak commandField, weak browse, weak suggest] in
                    guard let self, let toolField, let pathField, let commandField, let browse, let suggest else { return }
                    let tool = toolField.stringValue
                    var values = loaded
                    for (key, value) in self.configEdits[scope] ?? [:] { values[key] = [value] }
                    let configuration = GitSettingsToolConfiguration.load(tool: tool, merge: merge, values: values)
                    pathField.stringValue = configuration.path
                    commandField.stringValue = configuration.command
                    let active = !readOnly && !tool.isEmpty
                    pathField.isEnabled = active && (loaded["\(prefix).\(tool).path"]?.count ?? 0) <= 1
                    commandField.isEnabled = active && (loaded["\(prefix).\(tool).cmd"]?.count ?? 0) <= 1
                    browse.isEnabled = pathField.isEnabled
                    suggest.isEnabled = commandField.isEnabled
                    if !readOnly { self.configEdits[scope, default: [:]].merge(configuration.edits(merge: merge), uniquingKeysWith: { _, new in new }) }
                }
                toolField.callback = populate
                commandField.callback = { [weak self, weak toolField, weak commandField] in
                    guard let self, let toolField, let commandField, !toolField.stringValue.isEmpty else { return }
                    self.configEdits[scope, default: [:]]["\(prefix).\(toolField.stringValue).cmd"] = commandField.stringValue
                }
                suggest.callback = { [weak toolField, weak commandField, weak pathField] in
                    guard let toolField, let commandField, let pathField else { return }
                    commandField.stringValue = GitSettingsTools.suggestedCommand(tool: toolField.stringValue, path: pathField.stringValue, merge: merge) ?? ""
                    commandField.callback?()
                }
                pathField.callback = { [weak self, weak toolField, weak pathField, weak suggest] in
                    guard let self, let toolField, let pathField, !toolField.stringValue.isEmpty else { return }
                    self.configEdits[scope, default: [:]]["\(prefix).\(toolField.stringValue).path"] = pathField.stringValue
                    if GitSettingsTools.names.contains(toolField.stringValue.lowercased()), suggest?.isEnabled == true { suggest?.callback?() }
                }
                pathField.endCallback = { [weak self, weak toolField, weak pathField] in
                    guard let self, let toolField, let pathField, !toolField.stringValue.isEmpty else { return }
                    pathField.stringValue = pathField.stringValue.replacingOccurrences(of: "\\", with: "/")
                    self.configEdits[scope, default: [:]]["\(prefix).\(toolField.stringValue).path"] = pathField.stringValue
                }
                browse.callback = { [weak self, weak pathField, weak suggest] in
                    guard let self, let pathField, let owner = self.panel else { return }
                    let picker = NSOpenPanel()
                    picker.canChooseDirectories = false
                    picker.allowsMultipleSelection = false
                    picker.directoryURL = ClonePickerLocation.directory(for: pathField.stringValue)
                    picker.beginSheetModal(for: owner) { result in
                        guard result == .OK, let url = picker.url else { return }
                        pathField.stringValue = url.path
                        pathField.callback?()
                        suggest?.callback?()
                    }
                }
                content.addArrangedSubview(grid.row(merge ? "Mergetool" : "Difftool", toolField, fill: false))
                for (label, control, action) in [(merge ? "Path to mergetool" : "Path to difftool", pathField, browse), (merge ? "Mergetool command" : "Difftool command", commandField, suggest)] {
                    content.addArrangedSubview(grid.row(label, control, fill: true, button: action))
                }
                populate()
            }
            field("commit.template", "Path to commit template", browse: true, pickerMessage: SettingsFilePickers.commitTemplateTitle, allowedExtensions: SettingsFilePickers.commitTemplateExtensions)
            let autocrlf = value("core.autocrlf")
            let autocrlfSelection = autocrlf.isEmpty && loaded["core.autocrlf"] != nil && configEdits[scope]?["core.autocrlf"] == nil ? "false" : autocrlf
            let lineEndings = SettingsRadioGroup(title: "Line endings", options: GitSettingsLineEndings.options, selected: autocrlfSelection)
            lineEndings.isEnabled = !readOnly
            lineEndings.changed = { [weak self] selected in self?.configEdits[scope, default: [:]]["core.autocrlf"] = selected }
            content.addArrangedSubview(lineEndings)
            grid.span(lineEndings)
            let encodingOptions = (encodingDraft ?? store.includedTextEncodings).map(\.ianaName)
            let rawEncoding = value("i18n.filesencoding")
            let encoding = CallbackPopUpButton()
            encoding.addItems(withTitles: ["Not set"] + encodingOptions + (rawEncoding.isEmpty || encodingOptions.contains(rawEncoding) ? [] : [rawEncoding]))
            encoding.selectItem(withTitle: rawEncoding.isEmpty ? "Not set" : rawEncoding)
            encoding.callback = { [weak self, weak encoding] in
                guard let self, let selected = encoding?.titleOfSelectedItem else { return }
                self.configEdits[scope, default: [:]]["i18n.filesencoding"] = selected == "Not set" ? "" : selected
            }
            encoding.target = encoding
            encoding.action = #selector(CallbackPopUpButton.invoke)
            encoding.isEnabled = !readOnly
            let configure = CallbackButton(title: "Configure", target: nil, action: #selector(CallbackButton.invoke))
            configure.target = configure
            configure.isEnabled = !readOnly
            configure.setAccessibilityIdentifier("Settings.ConfigureEncodings")
            configure.callback = { [weak self] in
                guard let self, let owner = self.view.window else { return }
                Task { @MainActor in
                    let editor = AvailableEncodingsDialog(selected: self.store.includedTextEncodings)
                    if let selected = await editor.present(owner: owner) {
                        self.store.updateAvailableTextEncodings(selected)
                        self.encodingDraft = selected
                        self.showCategory(SettingsNode("git_config", "Config"))
                    }
                }
            }
            content.addArrangedSubview(grid.row("Files content encoding", encoding, fill: false, button: configure))
            grid.activate(in: content)
            content.addArrangedSubview(note("Tool defaults are editable. Apply saves the selection, path and command; unused tool definitions are retained."))
        }
    }

    private func showScripts() {
        if scriptsDraft == nil {
            do { scriptsDraft = try scriptsStore.load() }
            catch {
                content.addArrangedSubview(note("Cannot read scripts: \(error.localizedDescription). Existing definitions will not be overwritten."))
                return
            }
        }
        let editor = ScriptsSettingsEditor(scripts: scriptsDraft!, selected: selectedScript)
        editor.onChange = { [weak self] scripts in
            self?.scriptsDraft = scripts
            self?.scriptsChanged = true
        }
        editor.onSelection = { [weak self] index in self?.selectedScript = index }
        content.addArrangedSubview(editor)
        editor.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
        let preferredHeight = editor.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -140)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
    }

    private func showHotkeys() {
        if hotkeyDraft == nil { hotkeyDraft = store.hotkeyOverrides }
        let editor = HotkeysSettingsEditor(overrides: hotkeyDraft!, category: hotkeyCategory, command: hotkeyCommand)
        editor.onChange = { [weak self] overrides in self?.hotkeyDraft = overrides }
        editor.onSelection = { [weak self] category, command in
            self?.hotkeyCategory = category
            self?.hotkeyCommand = command
        }
        content.addArrangedSubview(editor)
        editor.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
        let preferredHeight = editor.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -140)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
    }

    private func showRevisionLinks() {
        if let source, distributedSettings == nil {
            content.addArrangedSubview(note("Loading application settings scopes…"))
            guard !loadingDistributed else { return }
            loadingDistributed = true
            Task {
                defer { loadingDistributed = false }
                do {
                    distributedSettings = try await DistributedSettings.loadLocations(from: source)
                    if currentCategoryID == "revision_links" { showCategory(SettingsNode("revision_links", "Revision links")) }
                } catch { content.addArrangedSubview(note(error.localizedDescription)) }
            }
            return
        }
        content.addArrangedSubview(distributedScopeControl { scope in
            self.distributedScope = scope
            self.selectedRevisionLink = 0
            self.showCategory(SettingsNode("revision_links", "Revision links"))
        })
        do {
            for scope in [DistributedSettingsScope.local, .distributed, .global] where revisionLinksDraft[scope] == nil {
                let xml = scope == .global ? store.revisionLinksXML : try distributedSettings?.values(scope, global: [:])[RevisionLinkDefinition.settingKey]
                revisionLinksDraft[scope] = try RevisionLinkDefinition.decode(xml)
            }
        } catch {
            content.addArrangedSubview(note("Cannot read revision links: \(error.localizedDescription). Existing definitions will not be overwritten."))
            return
        }
        let visibleScopes: [DistributedSettingsScope]
        switch distributedScope {
        case .effective, .local: visibleScopes = [.local, .distributed, .global]
        case .distributed: visibleScopes = [.distributed, .global]
        case .global: visibleScopes = [.global]
        }
        let entries = visibleScopes.flatMap { scope in
            (revisionLinksDraft[scope] ?? []).indices.map { (scope, $0) }
        }
        let refresh = { [weak self] in self?.showCategory(SettingsNode("revision_links", "Revision links")) }
        let selectInserted = { [weak self] (definition: RevisionLinkDefinition, previous: [DistributedSettingsScope: [RevisionLinkDefinition]]) in
            guard let self else { return }
            let updated = visibleScopes.flatMap { scope in (self.revisionLinksDraft[scope] ?? []).indices.map { (scope, $0) } }
            self.selectedRevisionLink = updated.firstIndex { scope, index in
                self.revisionLinksDraft[scope]![index] == definition && previous[scope]?.contains(where: { $0.name == definition.name }) != true
            } ?? -1
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        for provider in RevisionLinkTemplates.allCases {
            let item = CallbackMenuItem(title: provider.actionTitle, action: #selector(CallbackMenuItem.invoke), keyEquivalent: "")
            AppKitFactory.setMenuImage(provider.imageName, for: item)
            item.target = item
            item.callback = { [weak self] in
                guard let self, distributedScope != .effective else { return }
                let scope = distributedScope
                Task { @MainActor in
                    do {
                        let remotes = try await (self.source as? any RepositoryRemoteManagingDataSource)?.loadRemoteConfigurations() ?? []
                        let inserted = provider.definitions(remotes: remotes)
                        let previous = self.revisionLinksDraft
                        let changed = RevisionLinkTemplates.insert(inserted, into: &self.revisionLinksDraft, startingAt: scope)
                        self.revisionLinksChanged.formUnion(changed)
                        if self.currentCategoryID == "revision_links", self.distributedScope == scope {
                            if let first = inserted.first { selectInserted(first, previous) }
                            refresh()
                        }
                    } catch { if let panel = self.panel { await MutationDialogs.showError(error, title: provider.actionTitle, window: panel) } }
                }
            }
            menu.addItem(item)
        }
        if entries.isEmpty { selectedRevisionLink = -1 }
        else { selectedRevisionLink = min(max(-1, selectedRevisionLink), entries.count - 1) }
        let editor = RevisionLinksSettingsEditor(
            definitions: entries.map { revisionLinksDraft[$0.0]![$0.1] }, selected: selectedRevisionLink,
            editable: distributedScope != .effective, menu: menu)
        editor.onSelection = { [weak self] index in self?.selectedRevisionLink = index }
        editor.onChange = { [weak self] row, definition in
            guard let self, entries.indices.contains(row), distributedScope != .effective else { return }
            let (scope, index) = entries[row]
            revisionLinksDraft[scope]![index] = definition
            revisionLinksChanged.insert(scope)
        }
        editor.onAdd = { [weak self] in
            guard let self, distributedScope != .effective else { return }
            let definition = RevisionLinkDefinition()
            let previous = revisionLinksDraft
            let changed = RevisionLinkTemplates.insert([definition], into: &revisionLinksDraft, startingAt: distributedScope)
            revisionLinksChanged.formUnion(changed)
            selectInserted(definition, previous)
            refresh()
        }
        editor.onRemove = { [weak self] row in
            guard let self, entries.indices.contains(row), distributedScope != .effective else { return }
            let (scope, index) = entries[row]
            revisionLinksDraft[scope]?.remove(at: index)
            revisionLinksChanged.insert(scope)
            selectedRevisionLink = min(row, entries.count - 2)
            refresh()
        }
        content.addArrangedSubview(editor)
        editor.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
        let preferredHeight = editor.heightAnchor.constraint(equalTo: view.heightAnchor, constant: -176)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 520).isActive = true
    }

    private func showBuildServerSettings() {
        if let page = buildServerPage {
            content.addArrangedSubview(page.view)
            page.view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
            return
        }
        content.addArrangedSubview(note("Loading build server settings…"))
        guard !loadingDistributed else { return }
        loadingDistributed = true
        Task {
            defer { loadingDistributed = false }
            do {
                if let source, distributedSettings == nil { distributedSettings = try await DistributedSettings.loadLocations(from: source) }
                let remotes = (try? await (source as? any RepositoryRemoteManagingDataSource)?.loadRemoteConfigurations()) ?? []
                let working = try? await source?.settingsDirectories().working
                buildServerPage = BuildServerSettingsPageController(
                    store: BuildServerSettingsStore(locations: distributedSettings),
                    remoteURLs: remotes.map { $0.pushURL?.isEmpty == false ? $0.pushURL! : $0.fetchURL },
                    workingDirectoryName: working?.lastPathComponent)
                if currentCategoryID == "build_server" { showCategory(SettingsNode("build_server", "Build server integration")) }
            } catch {
                if currentCategoryID == "build_server" { content.addArrangedSubview(note(error.localizedDescription)) }
            }
        }
    }

    private func showDetailedSettings() {
        if let source, distributedSettings == nil {
            content.addArrangedSubview(note("Loading application settings scopes…"))
            guard !loadingDistributed else { return }
            loadingDistributed = true
            Task {
                defer { loadingDistributed = false }
                do {
                    distributedSettings = try await DistributedSettings.loadLocations(from: source)
                    if currentCategoryID == "detailed" { showCategory(SettingsNode("detailed", "Detailed")) }
                } catch {
                    if currentCategoryID == "detailed" { content.addArrangedSubview(note(error.localizedDescription)) }
                }
            }
            return
        }
        content.addArrangedSubview(distributedScopeControl { scope in
            self.distributedScope = scope
            self.showCategory(SettingsNode("detailed", "Detailed"))
        })
        let graphControls = [
            toggle("Merge graph lanes having common parent", value: draft.mergeCommonParentLanes) { self.draft.mergeCommonParentLanes = $0 },
            toggle("Render graph with diagonals", value: draft.renderGraphWithDiagonals) { self.draft.renderGraphWithDiagonals = $0 },
            toggle("Straighten graph diagonals", value: draft.straightenGraphDiagonals) { self.draft.straightenGraphDiagonals = $0 }
        ]
        graphControls.forEach { $0.isEnabled = distributedScope == .global }
        content.addArrangedSubview(settingsGroup("Revision graph", graphControls))
        let global = DistributedSettings.globalValues(store)
        do {
            func pending(_ scope: DistributedSettingsScope) throws -> [String: String] {
                var values = try distributedSettings?.values(scope, global: global) ?? global
                for (key, value) in distributedEdits[scope] ?? [:] { values[key] = value.isEmpty ? nil : value }
                return values
            }
            let values: [String: String]
            if distributedScope == .effective {
                values = DistributedSettings.detailedDefaults(try pending(.global).merging(pending(.distributed), uniquingKeysWith: { _, new in new })
                    .merging(pending(.local), uniquingKeysWith: { _, new in new }))
            } else { values = try pending(distributedScope) }
            let scope = distributedScope
            func inheritedToggle(_ key: String, _ title: String) -> NSButton {
                let button = InheritedValueCheckbox(checkboxWithTitle: title, target: nil, action: nil)
                let value = distributedEdits[scope]?[key] ?? values[key] ?? ""
                button.setInherited(value.isEmpty ? nil : value.lowercased() == "true")
                button.isEnabled = scope != .effective
                button.callback = { [weak self, weak button] in
                    guard let self, let button else { return }
                    let enabled = button.state == .on
                    distributedEdits[scope, default: [:]][key] = enabled ? "true" : "false"
                    guard scope == .global else { return }
                    if key == DistributedSettings.remoteBranches { pushDraft.loadRemoteBranchesDirectly = enabled }
                    else { mergeDraft.addLogMessages = enabled }
                }
                button.target = button
                button.action = #selector(InheritedValueCheckbox.invoke)
                return button
            }
            let key = DistributedSettings.mergeLogCount
            let count = CallbackTextField(string: distributedEdits[scope]?[key] ?? values[key] ?? "")
            count.delegate = count
            count.placeholderString = "no value set"
            count.isEnabled = scope != .effective
            count.setAccessibilityLabel("Merge log messages count")
            count.widthAnchor.constraint(equalToConstant: 100).isActive = true
            count.callback = { [weak self, weak count] in
                guard let self, let count else { return }
                distributedEdits[scope, default: [:]][key] = count.stringValue
                if scope == .global, let number = Int(count.stringValue) { mergeDraft.logMessagesCount = number }
                let valid = count.stringValue.isEmpty || DistributedSettings.normalizedMergeLogCount(count.stringValue) != nil
                count.drawsBackground = true
                count.backgroundColor = valid ? .textBackgroundColor : .systemRed
                count.toolTip = valid ? nil : "Invalid number: applying will remove this override."
            }
            let messages = NSStackView(views: [inheritedToggle(DistributedSettings.mergeLog, "Add log messages"), count])
            messages.orientation = .horizontal
            messages.spacing = 6
            content.addArrangedSubview(settingsGroup("Push window", [
                inheritedToggle(DistributedSettings.remoteBranches, "Get remote branches directly from the remote")
            ]))
            content.addArrangedSubview(settingsGroup("Merge window", [messages]))
            let prompt = settingsGroup("AI prompt for diff", aiPromptControls(scope: scope, values: values))
            content.addArrangedSubview(prompt)
            prompt.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -36).isActive = true
            content.addArrangedSubview(note("Local overrides are private to this repository. Distributed overrides are stored in the working directory's GitExtensions.settings file and may be versioned. Effective settings are read-only."))
        } catch { content.addArrangedSubview(note(error.localizedDescription)) }
    }

    private func aiPromptControls(scope: DistributedSettingsScope, values: [String: String]) -> [NSView] {
        var editors: [(key: String, view: NSTextView)] = []
        let reset = CallbackButton(title: "Overwrite with default prompt", target: nil, action: nil)
        reset.target = reset
        reset.action = #selector(CallbackButton.invoke)
        reset.isEnabled = scope != .effective
        var views: [NSView] = [reset]
        for (key, label, height) in [(DistributedSettings.aiDiffPrefix, "Prompt prefix:", CGFloat(80)), (DistributedSettings.aiDiffSuffix, "Prompt suffix:", 120)] {
            let scroll = NSTextView.scrollableTextView()
            guard let text = scroll.documentView as? NSTextView else { continue }
            text.string = distributedEdits[scope]?[key] ?? values[key].map { $0.isEmpty ? GitExtensionPluginSetting.emptyText : $0 } ?? ""
            text.isRichText = false
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
            text.isEditable = scope != .effective
            text.allowsUndo = true
            text.font = AppSettingsStore.shared.applicationFont(size: 12)
            text.identifier = NSUserInterfaceItemIdentifier(key)
            text.setAccessibilityLabel(label)
            text.delegate = self
            scroll.borderType = .bezelBorder
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 420).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
            let hint = NSTextField(wrappingLabelWithString: GitExtensionPluginSetting.textPlaceholder)
            hint.isSelectable = false
            hint.font = text.font
            hint.textColor = .placeholderTextColor
            hint.frame = NSRect(x: 5, y: 0, width: 600, height: hint.sizeThatFits(NSSize(width: 600, height: 80)).height)
            text.addSubview(hint)
            updateEmptyHint(text)
            editors.append((key, text))
            views += [NSTextField(labelWithString: label), scroll]
        }
        reset.callback = { [weak self] in
            for editor in editors {
                editor.view.string = DistributedSettings.aiDiffDefaults[editor.key] ?? ""
                self?.updateEmptyHint(editor.view)
                self?.distributedEdits[scope, default: [:]][editor.key] = editor.view.string
            }
        }
        return views
    }

    private func updateEmptyHint(_ text: NSTextView) {
        text.subviews.compactMap { $0 as? NSTextField }.first?.isHidden = !text.string.isEmpty
    }

    func textDidChange(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, let key = text.identifier?.rawValue,
              DistributedSettings.aiDiffDefaults[key] != nil, distributedScope != .effective else { return }
        updateEmptyHint(text)
        distributedEdits[distributedScope, default: [:]][key] = text.string
    }

    private func settingsGroup(_ title: String, _ views: [NSView]) -> NSBox {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        let box = SettingsGroupBox()
        box.title = title
        box.boxType = .primary
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.contentView?.addSubview(stack)
        if let holder = box.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -12),
                stack.topAnchor.constraint(equalTo: holder.topAnchor, constant: 10),
                stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -12)
            ])
        }
        return box
    }

    private func toggle(_ title: String, value: Bool, toolTip: String? = nil, changed: @escaping (Bool) -> Void) -> NSButton {
        let button = CallbackButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = value ? .on : .off
        button.toolTip = toolTip
        button.callback = { changed(button.state == .on) }
        button.target = button
        button.action = #selector(CallbackButton.invoke)
        return button
    }

    private func popup(_ title: String, values: [String], selected: String, changed: @escaping (String) -> Void) -> NSView {
        let control = CallbackPopUpButton()
        control.addItems(withTitles: values)
        control.selectItem(withTitle: selected)
        control.callback = { changed(control.titleOfSelectedItem ?? selected) }
        control.target = control
        control.action = #selector(CallbackPopUpButton.invoke)
        return formRow(title, control)
    }

    private func distributedScopeControl(changed: @escaping (DistributedSettingsScope) -> Void) -> NSView {
        let scopes = source == nil ? [DistributedSettingsScope.global] : DistributedSettingsScope.allCases
        let header = SettingsSourceHeader(options: scopes.map { ($0.rawValue, $0.title) }, selected: distributedScope.rawValue)
        header.setAccessibilityIdentifier("Settings.appScope")
        header.onChange = { [weak self] id in
            guard let self, let scope = DistributedSettingsScope(rawValue: id) else { return }
            self.view.window?.makeFirstResponder(nil)
            changed(scope)
        }
        return header
    }

    private func stepper(_ title: String, value: Int, range: ClosedRange<Int>, changed: @escaping (Int) -> Void) -> NSView {
        let field = CallbackTextField(string: String(value))
        field.delegate = field
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = NSNumber(value: range.lowerBound)
        formatter.maximum = NSNumber(value: range.upperBound)
        field.formatter = formatter
        field.alignment = .right
        let fieldWidth = field.widthAnchor.constraint(equalToConstant: 100)
        fieldWidth.priority = .defaultHigh
        fieldWidth.isActive = true
        let step = CallbackStepper()
        step.minValue = Double(range.lowerBound)
        step.maxValue = Double(range.upperBound)
        step.integerValue = value
        field.callback = {
            guard let number = Int(field.stringValue), range.contains(number) else { return }
            step.integerValue = number
            changed(number)
        }
        step.callback = { field.integerValue = step.integerValue; changed(step.integerValue) }
        step.target = step
        step.action = #selector(CallbackStepper.invoke)
        let controls = NSStackView(views: [field, step])
        return formRow(title, controls)
    }

    private func sshClientControls() -> [NSView] {
        let openSSH = CallbackButton(radioButtonWithTitle: "OpenSSH", target: nil, action: nil)
        let other = CallbackButton(radioButtonWithTitle: "Other ssh client", target: nil, action: nil)
        openSSH.setAccessibilityIdentifier("Settings.SshOpenSSH")
        other.setAccessibilityIdentifier("Settings.SshOther")
        let otherDraft = draft.sshPath
        let field = CallbackTextField(string: otherDraft)
        field.delegate = field
        field.setAccessibilityIdentifier("Settings.SshOtherPath")
        let width = field.widthAnchor.constraint(equalToConstant: 300)
        width.priority = .defaultHigh
        width.isActive = true
        let browse = CallbackButton(title: "Browse", target: nil, action: nil)
        browse.setAccessibilityIdentifier("Settings.SshOtherBrowse")
        func update() {
            let usesOther = other.state == .on
            field.isEnabled = usesOther
            browse.isEnabled = usesOther
            draft.sshPath = SshSettingsPresentation.path(usesOther: usesOther, otherPath: field.stringValue)
        }
        (otherDraft.isEmpty ? openSSH : other).state = .on
        field.isEnabled = !otherDraft.isEmpty
        browse.isEnabled = !otherDraft.isEmpty
        openSSH.callback = { other.state = openSSH.state == .on ? .off : .on; update() }
        other.callback = { openSSH.state = other.state == .on ? .off : .on; update() }
        for radio in [openSSH, other] {
            radio.target = radio
            radio.action = #selector(CallbackButton.invoke)
        }
        field.callback = { update() }
        field.target = field
        field.action = #selector(CallbackTextField.invoke)
        browse.callback = { [weak self] in
            guard let self, let window = self.view.window else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.title = SettingsFilePickers.commitTemplateTitle
            panel.message = SettingsFilePickers.commitTemplateTitle
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                field.stringValue = url.path
                update()
            }
        }
        browse.target = browse
        browse.action = #selector(CallbackButton.invoke)
        let otherRow = NSStackView(views: [other, field, browse])
        otherRow.orientation = .horizontal
        otherRow.alignment = .centerY
        otherRow.spacing = 8
        return [openSSH, otherRow]
    }

    private func gitExecutableRow() -> NSView {
        let field = CallbackTextField(string: draft.gitExecutablePath)
        field.delegate = field
        field.setAccessibilityIdentifier("Settings.GitExecutable")
        let width = field.widthAnchor.constraint(equalToConstant: 370)
        width.priority = .defaultHigh
        width.isActive = true
        field.callback = { [weak self, weak field] in
            guard let self, let field else { return }
            self.draft.gitExecutablePath = field.stringValue
        }
        field.target = field
        field.action = #selector(CallbackTextField.invoke)
        let browse = CallbackButton(title: "Browse", target: nil, action: nil)
        browse.setAccessibilityIdentifier("Settings.GitExecutableBrowse")
        browse.callback = { [weak self, weak field] in
            guard let self, let field, let window = self.view.window else { return }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.treatsFilePackagesAsDirectories = true
            panel.delegate = SettingsFilePickers.gitExecutableFilter
            let current = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent() }
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                field.stringValue = url.path
                self.draft.gitExecutablePath = url.path
            }
        }
        browse.target = browse
        browse.action = #selector(CallbackButton.invoke)
        let controls = NSStackView(views: [field, browse])
        controls.orientation = .horizontal
        controls.spacing = 6
        return formRow("Command used to run git", controls)
    }

    private func withHelp(_ row: NSView, tooltip: String, anchor: String, identifier: String) -> NSView {
        let help = CallbackButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Help") ?? NSImage(), target: nil, action: nil)
        help.isBordered = false
        help.toolTip = tooltip
        help.setAccessibilityIdentifier(identifier)
        help.callback = { [weak self] in self?.onOpenManual(ApplicationShellLinks.settingsManualURL(anchor: anchor)) }
        help.target = help
        help.action = #selector(CallbackButton.invoke)
        (row as? NSStackView)?.addArrangedSubview(help)
        return row
    }

    private func commitsLimitRow() -> NSView {
        let field = CallbackTextField(string: String(browseDisplayDraft.maximumRevisionCount))
        field.delegate = field
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.usesGroupingSeparator = true
        formatter.numberStyle = .decimal
        formatter.minimum = 0
        formatter.maximum = NSNumber(value: GeneralSettingsPresentation.maximumCommits)
        field.formatter = formatter
        field.objectValue = NSNumber(value: browseDisplayDraft.maximumRevisionCount)
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 85).isActive = true
        let step = CallbackStepper()
        step.minValue = 0
        step.maxValue = Double(GeneralSettingsPresentation.maximumCommits)
        step.increment = 10_000
        step.integerValue = browseDisplayDraft.maximumRevisionCount
        let check = CallbackButton(checkboxWithTitle: "Limit number of commits to be loaded", target: nil, action: nil)
        check.setAccessibilityIdentifier("Settings.CommitsLimit")
        field.setAccessibilityIdentifier("Settings.MaxCommits")
        check.state = browseDisplayDraft.maximumRevisionCount != 0 ? .on : .off
        func apply() {
            let enabled = check.state == .on
            field.isEnabled = enabled
            step.isEnabled = enabled
            browseDisplayDraft.maximumRevisionCount = GeneralSettingsPresentation.maximumCommits(limited: enabled, value: step.integerValue)
        }
        field.isEnabled = check.state == .on
        step.isEnabled = check.state == .on
        field.callback = {
            guard let number = (field.formatter as? NumberFormatter)?.number(from: field.stringValue)?.intValue,
                  (0...GeneralSettingsPresentation.maximumCommits).contains(number) else { return }
            step.integerValue = number
            apply()
        }
        step.callback = { field.objectValue = NSNumber(value: step.integerValue); apply() }
        step.target = step
        step.action = #selector(CallbackStepper.invoke)
        check.callback = { apply() }
        check.target = check
        check.action = #selector(CallbackButton.invoke)
        let row = NSStackView(views: [check, field, step])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func cloneDestinationRow() -> NSView {
        let combo = CallbackComboBox()
        combo.delegate = combo
        combo.isEditable = true
        combo.completes = false
        combo.addItems(withObjectValues: GeneralSettingsPresentation.cloneDestinationHistory(store.recentRepositories.map(\.path)))
        combo.stringValue = creationDraft.cloneDestinationPath
        combo.setAccessibilityIdentifier("Settings.DefaultCloneDestination")
        let width = combo.widthAnchor.constraint(equalToConstant: 300)
        width.priority = .defaultHigh
        width.isActive = true
        combo.callback = { [weak self, weak combo] in
            guard let self, let combo else { return }
            self.creationDraft.cloneDestinationPath = combo.stringValue
        }
        let browse = CallbackButton(title: "Browse", target: nil, action: nil)
        browse.setAccessibilityIdentifier("Settings.DefaultCloneDestinationBrowse")
        browse.callback = { [weak self, weak combo] in
            guard let self, let combo, let window = self.view.window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            let current = combo.stringValue
            if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true) }
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                combo.stringValue = url.path
                self.creationDraft.cloneDestinationPath = url.path
            }
        }
        browse.target = browse
        browse.action = #selector(CallbackButton.invoke)
        let controls = NSStackView(views: [combo, browse])
        controls.orientation = .horizontal
        controls.spacing = 6
        return formRow("Default clone destination", controls)
    }

    private func pathField(_ title: String, value: String, changed: @escaping (String) -> Void) -> NSView {
        let field = CallbackTextField(string: value)
        field.delegate = field
        field.callback = { changed(field.stringValue) }
        field.target = field
        field.action = #selector(CallbackTextField.invoke)
        return formRow(title, field)
    }

    private func formRow(_ title: String, _ control: NSView) -> NSView {
        SettingsFormRow(title, control)
    }

    private func note(_ value: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 0
        label.widthAnchor.constraint(equalToConstant: 450).isActive = true
        return label
    }

    @objc private func applySettings() {
        saveSettings(closeAfter: false)
    }
    @objc private func saveAndClose() {
        saveSettings(closeAfter: true)
    }
    private func saveSettings(closeAfter: Bool) {
        guard panel?.makeFirstResponder(nil) != false else { return }
        guard !saving, validate() else { return }
        saving = true
        func controls(in view: NSView) -> [NSControl] {
            (view as? NSControl).map { [$0] } ?? view.subviews.flatMap { controls(in: $0) }
        }
        let enabledControls = controls(in: view).filter(\.isEnabled)
        enabledControls.forEach { $0.isEnabled = false }
        let edits = configEdits
        Task {
            defer { enabledControls.forEach { $0.isEnabled = true } }
            var changed = false
            do {
                for id in pluginEditors.keys.sorted() { try pluginEditors[id]?.saveDrafts() }
                for scope in revisionLinksChanged where scope != .global {
                    let xml = RevisionLinkDefinition.encode(revisionLinksDraft[scope] ?? [])
                    if let distributedSettings {
                        let url = scope == .local ? distributedSettings.localURL : distributedSettings.distributedURL
                        changed = try DistributedSettings.write([RevisionLinkDefinition.settingKey: xml], to: url) || changed
                    }
                }
                if let buildServerPage { changed = try buildServerPage.save() || changed }
                if let distributedSettings {
                    for (scope, url) in [(DistributedSettingsScope.local, distributedSettings.localURL), (.distributed, distributedSettings.distributedURL)] {
                        let edits = distributedEdits[scope] ?? [:]
                        if !edits.isEmpty {
                            changed = try DistributedSettings.write(edits.mapValues(GitExtensionPluginSetting.textValue), to: url) || changed
                        }
                    }
                }
                for scope in GitSettingsScope.allCases {
                    for (key, value) in (edits[scope] ?? [:]).sorted(by: { $0.key < $1.key }) {
                        let existing = configValues[scope]?[key]
                        if value.isEmpty { guard existing != nil else { continue } }
                        else { guard value != existing?.last else { continue } }
                        if let source { try await source.saveGitSetting(key, value: value.isEmpty ? nil : value, scope: scope) }
                        else { try await GitSettingsConfiguration.saveGlobal(key, value: value.isEmpty ? nil : value, scope: scope, executableURL: URL(fileURLWithPath: (draft.gitExecutablePath as NSString).expandingTildeInPath)) }
                        changed = true
                        configValues[scope]?[key] = value.isEmpty ? nil : [value]
                    }
                }
                store.saveFileViewerRemember(viewerRememberDraft)
                if let colorDraft { store.colorPreferences = colorDraft }
                if let hotkeyDraft { store.hotkeyOverrides = hotkeyDraft }
                if scriptsChanged, let scriptsDraft {
                    try scriptsStore.save(scriptsDraft)
                    scriptsChanged = false
                }
                if let encodingDraft { store.includedTextEncodings = encodingDraft }
                if revisionLinksChanged.contains(.global) {
                    store.revisionLinksXML = RevisionLinkDefinition.encode(revisionLinksDraft[.global] ?? [])
                }
                revisionLinksChanged = []
                store.saveFontPreferences(fontDraft)
                store.saveAvatarPreferences(avatarDraft)
                store.saveBrowseDisplayPreferences(browseDisplayDraft)
                store.applyFileViewerPreferences(viewerDraft)
                store.savePushPreferences(pushDraft); store.saveCommitPreferences(commitDraft)
                store.saveStashPreferences(stashDraft); store.savePullPreferences(pullDraft)
                store.saveRepositoryCreationPreferences(creationDraft)
                store.saveMergePreferences(mergeDraft)
                for (key, value) in distributedEdits[.global] ?? [:] {
                    store.saveDetailedSetting(key, value: GitExtensionPluginSetting.textValue(value))
                }
                store.saveBlamePreferences(blameDraft)
                store.saveCheckoutBranchPreferences(checkoutDraft)
                store.saveConfirmationPreferences(confirmationDraft)
                if store.fileStatusListPreferences.showDiffForAllParents != showDiffForAllParentsDraft
                    || store.fileStatusListPreferences.showFindInCommitFilesGitGrep != showGitGrepDraft {
                    var fileStatus = store.fileStatusListPreferences
                    fileStatus.showDiffForAllParents = showDiffForAllParentsDraft
                    fileStatus.showFindInCommitFilesGitGrep = showGitGrepDraft
                    store.saveFileStatusListPreferences(fileStatus)
                }
                if treeDraft != store.repositoryTreePreferences || revisionSortDraft != store.revisionGridRuntimeDefaults.sortOrder
                    || revisionSortDraft != store.revisionGridRuntime.sortOrder {
                    changed = true
                }
                if revisionSortDraft != store.revisionGridRuntime.sortOrder || revisionSortDraft != store.revisionGridRuntimeDefaults.sortOrder {
                    store.saveRevisionSortOrder(revisionSortDraft)
                }
                store.saveRepositoryTreePreferences(treeDraft); store.saveTagPreferences(tagDraft)
                UserDefaults.standard.set(!confirmUndoLastCommitDraft, forKey: GitUICommands.dontConfirmUndoLastCommitKey)
                var gridPreferences = store.revisionGridPreferences
                gridPreferences.showRevisionGridTooltips = gridTooltipsDraft
                gridPreferences.relativeDate = relativeDateDraft
                gridPreferences.showGpgInformation = showGpgInformationDraft
                if store.spellingDictionary != spellingDictionaryDraft { store.spellingDictionary = spellingDictionaryDraft }
                gridPreferences.useBrowseForFileHistory = fileHistoryDraft.useBrowseForFileHistory
                gridPreferences.followRenamesInFileHistory = fileHistoryDraft.followRenamesInFileHistory
                gridPreferences.followRenamesInFileHistoryExactOnly = fileHistoryDraft.followRenamesInFileHistoryExactOnly
                gridPreferences.showAuthorAvatarColumn = fileHistoryDraft.showAuthorAvatarColumn
                store.saveRevisionGridPreferences(gridPreferences)
                var recentSettings = store.recentRepositorySettings
                if recentSettings.showCurrentBranch != showRepoCurrentBranchDraft {
                    recentSettings.showCurrentBranch = showRepoCurrentBranchDraft
                    store.saveRecentRepositorySettings(recentSettings)
                    RepositoryCurrentBranchNameCache.shared.invalidateAll()
                    RepositoryHistoryUIService.shared.triggerBranchNameCacheUpdate()
                }
                store.save(draft)
                draft = store.preferences
                if colorDraft != nil { colorDraft = store.colorPreferences }
                configEdits = [:]; configValues = [:]
                distributedEdits = [:]
                saving = false
                if changed { repositoryChanged() }
                if closeAfter { finish(.OK) }
                else if let node = outlineView.item(atRow: outlineView.selectedRow) as? SettingsNode { showCategory(node) }
            } catch {
                saving = false
                if changed { repositoryChanged() }
                if let panel { await MutationDialogs.showError(error, title: "Settings", window: panel) }
            }
        }
    }
    @objc private func cancel() { if !saving { finish(.cancel) } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !saving }
    func windowWillClose(_ notification: Notification) { finish(.cancel) }
    private func finish(_ response: NSApplication.ModalResponse) {
        guard !didClose else { return }
        didClose = true
        checklistTask?.cancel()
        onClose?(response)
    }
    private func validate() -> Bool {
        do { for id in pluginEditors.keys.sorted() { try pluginEditors[id]?.validateDrafts() } }
        catch {
            Task { await MutationDialogs.showError(error, title: "Settings", window: panel) }
            return false
        }
        if let colorDraft, !colorDraft.themeFile.isEmpty {
            do { try store.validateTheme(colorDraft) }
            catch {
                if store.colorPreferences.themeFile == colorDraft.themeFile && store.colorPreferences.colorblind == colorDraft.colorblind {
                    store.reloadTheme()
                    self.colorDraft = store.colorPreferences
                    draft.theme = store.preferences.theme
                    if let node = outlineView.item(atRow: outlineView.selectedRow) as? SettingsNode { showCategory(node) }
                } else {
                    let failure = ApplicationThemeFailure(themeFile: colorDraft.themeFile, colorblind: colorDraft.colorblind, invariant: false, detail: error.localizedDescription)
                    Task { await MutationDialogs.showError(failure, title: "Cannot load theme", window: panel, helpURL: ApplicationThemeFailure.helpURL) }
                }
                return false
            }
        }
        for scope in Array(distributedEdits.keys) {
            if let value = distributedEdits[scope]?[DistributedSettings.mergeLogCount] {
                let normalized = DistributedSettings.normalizedMergeLogCount(value)
                distributedEdits[scope]?[DistributedSettings.mergeLogCount] = normalized ?? ""
                if scope == .global { mergeDraft.logMessagesCount = normalized.flatMap(Int.init) ?? 20 }
            }
        }
        let path = (draft.gitExecutablePath as NSString).expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            let alert = NSAlert()
            alert.messageText = "Git executable is invalid"
            alert.informativeText = "Select an executable Git file before applying settings: \(path)"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            if let panel { alert.beginSheetModal(for: panel) }
            return false
        }
        return true
    }
}

private final class CallbackButton: NSButton { var callback: (() -> Void)?; @objc func invoke() { callback?() } }
private final class CallbackPopUpButton: NSPopUpButton { var callback: (() -> Void)?; @objc func invoke() { callback?() } }
private final class CallbackStepper: NSStepper { var callback: (() -> Void)?; @objc func invoke() { callback?() } }
private final class CallbackTextField: NSTextField, NSTextFieldDelegate {
    var callback: (() -> Void)?
    var endCallback: (() -> Void)?
    @objc func invoke() { callback?() }
    func controlTextDidChange(_ notification: Notification) { callback?() }
    func controlTextDidEndEditing(_ notification: Notification) { (endCallback ?? callback)?() }
}

private final class CallbackComboBox: NSComboBox, NSComboBoxDelegate {
    var callback: (() -> Void)?
    func controlTextDidChange(_ notification: Notification) { callback?() }
    func controlTextDidEndEditing(_ notification: Notification) { callback?() }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        if indexOfSelectedItem >= 0 { stringValue = objectValueOfSelectedItem as? String ?? stringValue }
        callback?()
    }
}
private final class CallbackMenuItem: NSMenuItem {
    var callback: (() -> Void)?
    @objc func invoke() { callback?() }
}

enum GeneralSettingsPresentation {
    static let maximumCommits = 1_000_000

    static func maximumCommits(limited: Bool, value: Int) -> Int { limited ? value : 0 }

    static func checkState(_ value: Bool?) -> NSControl.StateValue {
        guard let value else { return .mixed }
        return value ? .on : .off
    }

    static func value(_ state: NSControl.StateValue) -> Bool? {
        switch state {
        case .on: true
        case .off: false
        default: nil
        }
    }

    static func cloneDestinationHistory(_ repositoryPaths: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for path in repositoryPaths {
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, seen.insert(parent.lowercased()).inserted else { continue }
            result.append(parent)
        }
        return result
    }
}

@MainActor
enum SettingsFilePickers {
    static let commitTemplateTitle = "Select file"
    static let commitTemplateExtensions = ["txt"]
    static let gitExecutableNames: Set<String> = ["git"]
    static let gitExecutableFilter = GitExecutableFilter()

    final class GitExecutableFilter: NSObject, NSOpenSavePanelDelegate {
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            return isDirectory.boolValue || SettingsFilePickers.gitExecutableNames.contains(url.lastPathComponent)
        }
    }
}

enum GitAdvancedSettingsPresentation {
    struct Setting: Equatable {
        let key: String
        let description: String
        let values: [String]

        var documentationURL: URL {
            URL(string: "https://git-scm.com/docs/git-config#Documentation/git-config.txt-\(key.replacingOccurrences(of: ".", with: "").lowercased())")!
        }
    }

    private static let booleans = ["false", "true"]

    static let settings: [Setting] = [
        Setting(key: "pull.ff", description: "Fast-forward behavior when pulling", values: booleans + ["only"]),
        Setting(key: "pull.rebase", description: "Rebase local branch when pulling (instead of merge)", values: booleans + ["merges", "interactive"]),
        Setting(key: "fetch.prune", description: "Prune remote branches during fetch", values: booleans),
        Setting(key: "merge.autostash", description: "Automatically stash before doing a merge", values: booleans),
        Setting(key: "rebase.autostash", description: "Automatically stash before doing a rebase", values: booleans),
        Setting(key: "rebase.autosquash", description: "Automatically squash commits when doing an interactive rebase", values: booleans),
        Setting(key: "rebase.updaterefs", description: "Rebase also dependent branches", values: booleans),
        Setting(key: "rerere.enabled", description: "Reuse recorded resolution of conflicted merges", values: booleans),
        Setting(key: "rerere.autoupdate", description: "Automatically apply recorded resolution of conflicted merges", values: booleans),
        Setting(key: "status.showuntrackedfiles", description: "Show untracked files", values: ["no", "normal", "all"]),
        Setting(key: "core.untrackedcache", description: "Cache the untracked files in the index", values: booleans + ["keep"]),
        Setting(key: "core.fsmonitor", description: "Run a file system monitor daemon per working directory", values: booleans)
    ]

    static func title(key: String, description: String) -> String { "\(description) [\(key)]" }
}

enum SshSettingsPresentation {
    static func path(usesOther: Bool, otherPath: String) -> String { usesOther ? otherPath : "" }
}

@MainActor
enum FontChooserDialog {
    static func families(fixedPitchOnly: Bool) -> [String] {
        let manager = NSFontManager.shared
        guard fixedPitchOnly else { return manager.availableFontFamilies }
        let names = Set((manager.availableFontNames(with: .fixedPitchFontMask) ?? []).compactMap { NSFont(name: $0, size: 12)?.familyName })
        return manager.availableFontFamilies.filter { names.contains($0) }
    }

    static func present(on window: NSWindow, font: NSFont, fixedPitchOnly: Bool, completion: @escaping (NSFont) -> Void) {
        let controller = FontChooserViewController(font: font, fixedPitchOnly: fixedPitchOnly)
        let panel = NSPanel(contentViewController: controller)
        panel.title = "Font"
        panel.styleMask = [.titled]
        controller.finish = { [weak panel] chosen in
            guard let panel else { return }
            window.endSheet(panel)
            if let chosen { completion(chosen) }
        }
        window.beginSheet(panel)
    }
}

final class FontChooserViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var finish: ((NSFont?) -> Void)?
    private let originalFont: NSFont
    let families: [String]
    private(set) var family: String
    private(set) var memberName: String
    private(set) var size: CGFloat
    private let familyTable = NSTableView()
    private let stylePopUp = NSPopUpButton()
    private let sizeBox = NSComboBox()
    private let sample = NSTextField(labelWithString: "AaBbYyZz")

    init(font: NSFont, fixedPitchOnly: Bool) {
        originalFont = font
        let currentFamily = font.familyName ?? font.fontName
        let available = FontChooserDialog.families(fixedPitchOnly: fixedPitchOnly)
        families = available.contains(currentFamily) ? available : [currentFamily] + available
        family = currentFamily
        memberName = font.fontName
        size = font.pointSize
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    var selectedFont: NSFont? {
        if memberName == originalFont.fontName { return originalFont.withSize(size) }
        return NSFont(name: memberName, size: size) ?? NSFont(name: family, size: size)
    }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("family"))
        column.title = "Font"
        familyTable.addTableColumn(column)
        familyTable.headerView = nil
        familyTable.dataSource = self
        familyTable.delegate = self
        familyTable.setAccessibilityIdentifier("FontChooser.Families")
        let scroll = NSScrollView()
        scroll.documentView = familyTable
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.widthAnchor.constraint(equalToConstant: 220).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true
        stylePopUp.target = self
        stylePopUp.action = #selector(styleChanged)
        stylePopUp.setAccessibilityIdentifier("FontChooser.Style")
        sizeBox.addItems(withObjectValues: [8, 9, 10, 11, 12, 14, 16, 18, 20, 22, 24, 26, 28, 36, 48, 72].map(String.init))
        sizeBox.stringValue = String(Int(size))
        sizeBox.target = self
        sizeBox.action = #selector(sizeChanged)
        sizeBox.setAccessibilityIdentifier("FontChooser.Size")
        sizeBox.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let sampleBox = NSBox()
        sampleBox.title = "Sample"
        sampleBox.contentView = sample
        sampleBox.widthAnchor.constraint(equalToConstant: 220).isActive = true
        sampleBox.heightAnchor.constraint(equalToConstant: 80).isActive = true
        let side = NSStackView(views: [NSTextField(labelWithString: "Font style:"), stylePopUp, NSTextField(labelWithString: "Size:"), sizeBox, sampleBox])
        side.orientation = .vertical
        side.alignment = .leading
        let main = NSStackView(views: [scroll, side])
        main.alignment = .top
        main.spacing = 12
        let ok = NSButton(title: "OK", target: self, action: #selector(accept))
        ok.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, ok, cancel])
        let root = NSStackView(views: [NSTextField(labelWithString: "Font:"), main, buttons])
        root.orientation = .vertical
        root.alignment = .leading
        buttons.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
        root.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        view = root
        familyTable.reloadData()
        if let index = families.firstIndex(of: family) {
            familyTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            familyTable.scrollRowToVisible(index)
        }
        reloadStyles()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { families.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        TableLabel(labelWithString: families[row])
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard families.indices.contains(familyTable.selectedRow) else { return }
        family = families[familyTable.selectedRow]
        reloadStyles()
    }

    private func reloadStyles() {
        var members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        if members.isEmpty, family == (originalFont.familyName ?? originalFont.fontName) {
            members = [[originalFont.fontName, originalFont.fontDescriptor.object(forKey: .face) as? String ?? "Regular"]]
        }
        stylePopUp.removeAllItems()
        for member in members {
            guard let name = member.first as? String, let style = member.dropFirst().first as? String else { continue }
            stylePopUp.addItem(withTitle: style)
            stylePopUp.lastItem?.representedObject = name
        }
        if let item = stylePopUp.itemArray.first(where: { $0.representedObject as? String == memberName }) {
            stylePopUp.select(item)
        } else {
            stylePopUp.selectItem(at: 0)
        }
        memberName = stylePopUp.selectedItem?.representedObject as? String ?? family
        updateSample()
    }

    @objc private func styleChanged() {
        memberName = stylePopUp.selectedItem?.representedObject as? String ?? family
        updateSample()
    }

    @objc private func sizeChanged() {
        if let value = Double(sizeBox.stringValue), value > 0 { size = CGFloat(value) }
        updateSample()
    }

    private func updateSample() { sample.font = selectedFont }

    @objc private func accept() {
        sizeChanged()
        finish?(selectedFont)
    }

    @objc private func cancel() { finish?(nil) }
}

enum AppearanceSettingsPresentation {
    static let fallbackTooltip = "A default image, if the provider has no image for the email address.\n\nClick this info icon for more details."
    static let avatarProviderTooltip = "The avatar provider defines the source for user-defined avatar images.\nThe \"Default\" provider uses GitHub and Gravatar,\nthe \"Custom\" provider allows you to set custom provider URLs and\n\"None\" disables user-defined avatars.\n\nClick this info icon for more details."

    static func manualURL(anchor: String) -> URL {
        ApplicationShellLinks.settingsManualURL(anchor: anchor)
    }
}

extension ApplicationShellLinks {
    static func settingsManualURL(anchor: String) -> URL {
        URL(string: documentationURL.absoluteString + "settings.html#" + anchor)!
    }
}

enum GitSettingsLineEndings {
    static let options: [(title: String, value: String)] = [
        ("Checkout Windows-style, commit Unix-style line endings (\"core.autocrlf\"  is set to \"true\")", "true"),
        ("Checkout as-is, commit Unix-style line endings (\"core.autocrlf\"  is set to \"input\")", "input"),
        ("Checkout as-is, commit as-is (\"core.autocrlf\"  is set to \"false\")", "false"),
        ("Not set", "")
    ]
}

final class SettingsGroupBox: NSBox {}

@MainActor
final class SettingsFormRow: NSStackView {
    static let maximumLabelWidth: CGFloat = 320
    static let choiceWidth: CGFloat = 160
    private static let fills = NSMapTable<NSView, NSLayoutConstraint>.weakToStrongObjects()
    let label: NSTextField
    let control: NSView
    private var labelWidth: NSLayoutConstraint?
    private var rowWidth: NSLayoutConstraint?

    init(_ title: String, _ control: NSView) {
        label = NSTextField(wrappingLabelWithString: title)
        self.control = control
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        distribution = .fill
        spacing = 8
        label.isSelectable = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        addArrangedSubview(label)
        addArrangedSubview(control)
        if let field = control as? NSTextField, field.isEditable, field.formatter == nil {
            control.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        } else {
            if control is NSPopUpButton { control.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.choiceWidth).isActive = true }
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow - 2, for: .horizontal)
            addArrangedSubview(spacer)
        }
    }

    required init?(coder: NSCoder) { nil }

    static func layOut(in root: NSView) {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(root)
        for view in views where view is SettingsGroupBox || view is SettingsSourceHeader {
            fills.object(forKey: view)?.isActive = false
            fills.removeObject(forKey: view)
            guard let stack = view.superview as? NSStackView, stack.orientation == .vertical else { continue }
            let fill = view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right))
            fill.priority = .defaultHigh + 1
            fill.isActive = true
            fills.setObject(fill, forKey: view)
        }
        let rows = views.compactMap { $0 as? SettingsFormRow }
        let width = min(maximumLabelWidth, rows.map { ceil($0.label.attributedStringValue.size().width) + 4 }.max() ?? 0)
        for row in rows {
            row.labelWidth?.isActive = false
            row.labelWidth = row.label.widthAnchor.constraint(equalToConstant: width)
            row.labelWidth?.isActive = true
            row.label.preferredMaxLayoutWidth = width
            row.rowWidth?.isActive = false
            row.rowWidth = nil
            guard let stack = row.superview as? NSStackView, stack.orientation == .vertical else { continue }
            row.rowWidth = row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right))
            row.rowWidth?.priority = .defaultHigh + 1
            row.rowWidth?.isActive = true
        }
    }
}

@MainActor
final class SettingsGridLayout {
    static let buttonColumnWidth: CGFloat = 123
    static let fixedControlWidth: CGFloat = 241
    static let spacing: CGFloat = 8
    static let compactControlWidth: CGFloat = 150
    static let helpIconWidth: CGFloat = 24
    private let compact: Bool
    private var labels: [NSTextField] = []
    private var rows: [NSView] = []

    init(compact: Bool = false) { self.compact = compact }

    func row(_ title: String, _ control: NSView, fill: Bool, button: NSView? = nil) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .left
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        labels.append(label)
        var views: [NSView] = [label, control]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow - 2, for: .horizontal)
        if fill {
            control.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        } else {
            control.widthAnchor.constraint(equalToConstant: compact ? Self.compactControlWidth : Self.fixedControlWidth).isActive = true
            if !compact { views.append(spacer) }
        }
        let trailing = button ?? NSView()
        trailing.widthAnchor.constraint(equalToConstant: compact ? Self.helpIconWidth : Self.buttonColumnWidth).isActive = true
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        views.append(trailing)
        if compact { views.append(spacer) }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Self.spacing
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        rows.append(row)
        return row
    }

    func span(_ view: NSView) {
        rows.append(view)
    }

    func activate(in content: NSStackView) {
        let labelWidth = ceil(labels.map { $0.fittingSize.width }.max() ?? 0)
        for label in labels { label.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true }
        let inset = content.edgeInsets.left + content.edgeInsets.right
        for row in rows where row.superview === content {
            row.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -inset).isActive = true
        }
    }
}

@MainActor
final class SettingsSourceHeader: NSStackView {
    static let globalOnly = [("global", "Global for all repositories")]
    let optionIDs: [String]
    private(set) var radios: [NSButton] = []
    private var arrows: [NSTextField] = []
    private(set) var selectedID: String
    var onChange: ((String) -> Void)?

    init(options: [(id: String, title: String)], selected: String) {
        optionIDs = options.map(\.id)
        selectedID = optionIDs.contains(selected) ? selected : optionIDs.first ?? selected
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        let label = NSTextField(labelWithString: "Settings source:")
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        var units: [NSView] = []
        for (index, option) in options.enumerated() {
            let radio = NSButton(radioButtonWithTitle: option.title, target: self, action: #selector(radioClicked(_:)))
            radio.setAccessibilityIdentifier("SettingsSource.\(option.id)")
            radios.append(radio)
            guard index > 0 else { units.append(radio); continue }
            let arrow = NSTextField(labelWithString: "<<")
            arrow.textColor = .secondaryLabelColor
            arrows.append(arrow)
            let unit = NSStackView(views: [arrow, radio])
            unit.orientation = .horizontal
            unit.spacing = 8
            units.append(unit)
        }
        let line = SettingsSourceRule()
        line.heightAnchor.constraint(equalToConstant: 3).isActive = true
        let isSingle = options.count == 1
        if !isSingle { addArrangedSubview(label) }
        let row = NSStackView(views: isSingle ? [label] + units : units)
        row.orientation = .horizontal
        row.spacing = 12
        addArrangedSubview(row)
        addArrangedSubview(line)
        setCustomSpacing(8, after: row)
        line.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        updateSelection()
    }

    required init?(coder: NSCoder) { nil }

    static var minimumWidth: CGFloat {
        ceil(SettingsSourceHeader(options: DistributedSettingsScope.allCases.map { ($0.rawValue, $0.title) }, selected: "effective").fittingSize.width)
    }

    func select(_ id: String) {
        guard optionIDs.contains(id) else { return }
        selectedID = id
        updateSelection()
    }

    func choose(_ id: String) {
        guard optionIDs.contains(id), id != selectedID else { return }
        select(id)
        onChange?(id)
    }

    @objc private func radioClicked(_ sender: NSButton) {
        guard let index = radios.firstIndex(of: sender) else { return }
        if optionIDs[index] == selectedID { updateSelection(); return }
        choose(optionIDs[index])
    }

    private func updateSelection() {
        for (id, radio) in zip(optionIDs, radios) { radio.state = id == selectedID ? .on : .off }
        let showArrows = selectedID == "effective"
        for arrow in arrows { arrow.alphaValue = showArrows ? 1 : 0 }
    }
}

final class SettingsSourceRule: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
    }
}

@MainActor
final class SettingsRadioGroup: NSBox {
    var changed: ((String) -> Void)?
    private(set) var buttons: [NSButton] = []
    private let values: [String]

    init(title: String, options: [(title: String, value: String)], selected: String) {
        values = options.map(\.value)
        super.init(frame: .zero)
        self.title = title
        titlePosition = .atTop
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for option in options {
            let button = NSButton(radioButtonWithTitle: option.title, target: self, action: #selector(select(_:)))
            button.state = option.value == selected ? .on : .off
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView?.addSubview(stack)
        if let contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -8),
                stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    var isEnabled: Bool {
        get { buttons.first?.isEnabled ?? false }
        set { buttons.forEach { $0.isEnabled = newValue } }
    }

    var selectedValue: String? {
        buttons.firstIndex { $0.state == .on }.map { values[$0] }
    }

    @objc private func select(_ sender: NSButton) {
        for button in buttons { button.state = button === sender ? .on : .off }
        if let value = selectedValue { changed?(value) }
    }
}
