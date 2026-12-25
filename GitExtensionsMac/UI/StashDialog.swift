import GitExtensionsCore
import GitCommands
import AppKit

struct StashDialogResult: Sendable {
    let selectedCommitID: RevisionID?
    let repositoryChanged: Bool
}

struct StashFileCommands {
    var repositoryURL: URL?
    var changes: RepositoryChangedNotifier?
    var perform: @MainActor (FileStatusListCommand, NSWindow) -> Void
}

@MainActor
enum StashDialog {
    static func present(
        source: any RepositoryStashDataSource,
        context: RepositoryStashContext,
        manageStashes: Bool,
        initialStash: String?,
        owner: NSWindow,
        openWithDifftool: (@MainActor (Commit, ChangedFile) -> Void)?,
        fileCommands: StashFileCommands? = nil,
        handleMergeConflicts: @escaping @MainActor (NSWindow) async -> Bool
    ) async -> StashDialogResult {
        let controller = StashViewController(
            source: source,
            context: context,
            manageStashes: manageStashes,
            initialStash: initialStash,
            openWithDifftool: openWithDifftool,
            fileCommands: fileCommands,
            handleMergeConflicts: handleMergeConflicts
        )
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 708, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = controller
        panel.title = "Stash"
        panel.minSize = NSSize(width: 627, height: 443)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        let preferences = AppSettingsStore.shared.stashPreferences
        panel.setContentSize(NSSize(
            width: max(627, preferences.windowWidth),
            height: max(443, preferences.windowHeight)
        ))
        controller.panel = panel
        panel.delegate = controller

        let windowController = NSWindowController(window: panel)
        return await withCheckedContinuation { continuation in
            controller.onClose = { [windowController] result in
                controller.onClose = nil
                panel.orderOut(nil)
                owner.makeKeyAndOrderFront(nil)
                _ = windowController
                continuation.resume(returning: result)
            }
            windowController.showWindow(nil)
            panel.setFrameOrigin(NSPoint(
                x: owner.frame.midX - panel.frame.width / 2,
                y: owner.frame.midY - panel.frame.height / 2
            ))
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

@MainActor
private final class StashViewController: RetainingSplitViewController, NSWindowDelegate {
    private enum Selection: Equatable {
        case workingDirectory
        case stash(ObjectID)
    }

    private struct DisplayFileContext {
        let commit: Commit
        let sourceFile: ChangedFile
    }

    weak var panel: NSWindow?
    var onClose: ((StashDialogResult) -> Void)?

    private let source: any RepositoryStashDataSource
    private var context: RepositoryStashContext
    private var selectsFirstStash: Bool
    private let initialStash: String?
    private let handleMergeConflicts: @MainActor (NSWindow) async -> Bool
    private let openWithDifftool: (@MainActor (Commit, ChangedFile) -> Void)?
    private let fileCommands: StashFileCommands?
    private var changesSubscription: RepositoryChangedSubscription?

    private let leadingController = NSViewController()
    private let filesController = ChangedFilesViewController(mode: .diff)
    private let diffController = DiffContentViewController()
    private let selector = NSPopUpButton()
    private let messageView = NSTextView()
    private let includeUntracked = WrappingCheckbox(checkboxWithTitle: "Include untracked files", target: nil, action: nil)
    private let keepIndex = NSButton(checkboxWithTitle: "Keep index", target: nil, action: nil)
    private let stashAllButton = NSButton(title: "Stash all changes", target: nil, action: nil)
    private let stashSelectedButton = NSButton(title: "Stash selected changes", target: nil, action: nil)
    private let dropButton = NSButton(title: "Drop Selected Stash", target: nil, action: nil)
    private let applyButton = NSButton(title: "Apply Selected Stash", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let progress = NSProgressIndicator()

    private var displayFiles: [String: DisplayFileContext] = [:]
    private var submodulePaths: Set<String>?
    private var mutationTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var didClose = false
    private var isMutating = false
    private var isLoadingSelection = false
    private var lastOperationSelectedCommitID: RevisionID?
    private var repositoryChanged = false
    private var didSetInitialDivider = false

    private var isBusy: Bool { isMutating || isLoadingSelection }

    init(
        source: any RepositoryStashDataSource,
        context: RepositoryStashContext,
        manageStashes: Bool,
        initialStash: String?,
        openWithDifftool: (@MainActor (Commit, ChangedFile) -> Void)?,
        fileCommands: StashFileCommands?,
        handleMergeConflicts: @escaping @MainActor (NSWindow) async -> Bool
    ) {
        self.source = source
        self.context = context
        selectsFirstStash = manageStashes
        self.initialStash = initialStash
        self.openWithDifftool = openWithDifftool
        self.fileCommands = fileCommands
        self.handleMergeConflicts = handleMergeConflicts
        super.init(resizeBehavior: .fixedLeadingPane)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        mutationTask?.cancel()
        selectionTask?.cancel()
        diffTask?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .paneSplitter
        splitView.frame = NSRect(x: 0, y: 0, width: 708, height: 520)

        configureLeadingView()
        let leadingItem = NSSplitViewItem(viewController: leadingController)
        leadingItem.minimumThickness = 170
        leadingItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: 270)
        addSplitViewItem(leadingItem)

        let diffItem = NSSplitViewItem(viewController: diffController)
        diffItem.minimumThickness = 350
        diffItem.holdingPriority = .defaultLow
        addSplitViewItem(diffItem)
        diffController.selectionScope = .revision
        diffController.supportsDiffAppearance = true
        diffController.difftasticAvailability = { [source] in await source.isDifftasticEnabled() }
        diffController.linePatchingSupported = { [weak self] in
            guard let self, !isBusy, let file = filesController.currentlySelectedFiles().first else { return false }
            return !file.isSubmodule && source is any RepositoryFileStatusDataSource
        }
        diffController.onLinePatch = { [weak self] kind, file, diff, ids in
            guard let self else { return }
            mutate(statusText: "Applying selected lines…") { source in
                guard let files = source as? any RepositoryFileStatusDataSource else { throw RepositoryDataSourceError.unavailable }
                let result = try await files.applyLinePatch(kind, file: file, diff: diff, lineIDs: ids)
                if !result.succeeded {
                    let state = try await (source as? any RepositoryStashWorkflowDataSource)?.loadMutationState()
                    if let paths = state?.conflictedPaths, !paths.isEmpty {
                        return RepositoryMutationResult(selectedCommitID: .workingDirectory, outcome: .conflicts(paths), message: result.output)
                    }
                    throw GitError.commandFailed(arguments: [], status: 1, stderr: result.output + "\n\n" + result.patch)
                }
                return RepositoryMutationResult(selectedCommitID: .workingDirectory, outcome: .completed, message: "Selected lines applied.")
            } completion: { [weak self] _ in self?.reloadSelector() }
        }
        diffController.supportedFileCommands = openWithDifftool == nil ? [] : ["file.difftool"]
        diffController.onFileCommand = { [weak self] identifier, displayFile in
            guard identifier == "file.difftool",
                  let context = self?.displayFiles[displayFile.id] else { return }
            self?.openWithDifftool?(context.commit, context.sourceFile)
        }
        diffController.onOptionsChanged = { [weak self] _ in
            guard let file = self?.filesController.currentlySelectedFiles().first else { return }
            self?.showDiff(for: file)
        }

        filesController.onSelectionChanged = { [weak self] items, _ in
            guard let self else { return }
            if let file = items.first?.file { showDiff(for: file) } else { clearDiff() }
            updateButtonStates()
        }
        configureFileCommands()

        let preferences = AppSettingsStore.shared.stashPreferences
        keepIndex.state = preferences.keepIndex ? .on : .off
        includeUntracked.state = preferences.includeUntracked ? .on : .off
        reloadSelector(initial: true)
    }

    private func configureFileCommands() {
        filesController.supportsFindInCommitFilesGitGrep = false
        filesController.canCherryPick = true
        filesController.supportLinePatching = { [weak self] in self?.diffController.linePatchingSupported() ?? false }
        filesController.onRefreshArtificial = { [weak self] in self?.refreshWorkingDirectoryIfSelected() }
        guard let fileCommands else { return }
        filesController.repositoryURL = fileCommands.repositoryURL
        filesController.canFileHistory = true
        filesController.blameOpensHistory = true
        filesController.canOpenSubmodule = true
        filesController.currentLineNumber = { [weak self] in self?.diffController.scriptLineNumber }
        filesController.onCommand = { [weak self] in self?.performFileCommand($0) }
        filesController.onDoubleClick = { [weak self] item in
            let opensSubmodule = item.file.isSubmodule && AppSettingsStore.shared.preferences.openSubmoduleDiffInSeparateWindow
            self?.performFileCommand(FileStatusListCommand(
                identifier: opensSubmodule ? "file.openSubmodule" : "file.history", items: [item], folder: nil, tool: nil, focused: item, remembered: nil))
        }
        changesSubscription = fileCommands.changes?.subscribe { [weak self] _, _ in self?.reloadAfterFileCommand() }
        if let files = source as? any RepositoryFileStatusDataSource {
            Task { [weak self] in
                let tools = AppSettingsStore.shared.fileViewerPreferences.availableDiffTools((try? await files.loadDiffTools()) ?? [])
                self?.filesController.diffTools = tools
            }
        }
    }

    private func performFileCommand(_ command: FileStatusListCommand) {
        guard !isBusy, let panel else { return }
        guard ["file.stage", "file.unstage"].contains(command.identifier) else {
            fileCommands?.perform(command, panel)
            return
        }
        guard let source = source as? any RepositoryBrowserMutationDataSource else { return }
        let stages = command.identifier == "file.stage"
        let paths = command.items.filter { $0.file.staged == (stages ? .workTree : .index) }.map(\.file.path)
        guard !paths.isEmpty else { return }
        Task { @MainActor [weak self, weak panel] in
            do {
                _ = stages ? try await source.stage(paths: paths) : try await source.unstage(paths: paths)
            } catch {
                if let panel { await MutationDialogs.showError(error, title: stages ? "Stage failed" : "Unstage failed", window: panel) }
            }
            self?.reloadAfterFileCommand()
        }
    }

    private func reloadAfterFileCommand() {
        guard !didClose, !isMutating else { return }
        repositoryChanged = true
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self, let refreshed = try? await source.loadRepositoryState().stashContext, !Task.isCancelled else { return }
            context = refreshed
            submodulePaths = nil
            reloadSelector()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        installKeyMonitor()
        focusInitialControl()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didSetInitialDivider, splitView.bounds.width >= 600 else { return }
        didSetInitialDivider = true
        let optionsWidth = 2 * max(keepIndex.fittingSize.width, includeUntracked.singleLineWidth) + 4 + 16
        setRetainedPosition(max(AppSettingsStore.shared.stashPreferences.dividerPosition, ceil(optionsWidth)))
    }

    private func configureLeadingView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        let showLabel = NSTextField(labelWithString: "Show:")
        showLabel.font = AppSettingsStore.shared.applicationFont(size: 12)
        selector.target = self
        selector.action = #selector(selectionChanged)
        selector.controlSize = .small
        selector.toolTip = "Select a stash"

        let selectorRow = NSStackView(views: [showLabel, selector])
        selectorRow.orientation = .horizontal
        selectorRow.alignment = .centerY
        selectorRow.spacing = 5
        selector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addChild(filesController)
        let filesView = filesController.view
        filesView.translatesAutoresizingMaskIntoConstraints = false

        let messageLabel = NSTextField(labelWithString: "Message:")
        messageLabel.font = AppSettingsStore.shared.applicationFont(size: 12)
        messageView.font = AppSettingsStore.shared.applicationFont(size: 12)
        messageView.isRichText = false
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.textContainerInset = NSSize(width: 4, height: 4)
        let messageScroll = NSScrollView()
        messageScroll.documentView = messageView
        messageScroll.autohidesScrollers = true
        messageScroll.hasVerticalScroller = true
        messageScroll.borderType = .noBorder
        messageScroll.drawsBackground = true
        messageScroll.backgroundColor = ApplicationColors.infoBackground
        messageView.drawsBackground = false
        messageScroll.translatesAutoresizingMaskIntoConstraints = false
        messageScroll.heightAnchor.constraint(equalToConstant: 72).isActive = true

        keepIndex.toolTip = "All changes already added to the index are left intact"
        includeUntracked.toolTip = "All untracked files are also stashed and then cleaned"
        let options = NSView()
        for checkbox in [keepIndex, includeUntracked] {
            checkbox.translatesAutoresizingMaskIntoConstraints = false
            options.addSubview(checkbox)
        }
        includeUntracked.cell?.wraps = true
        includeUntracked.lineBreakMode = .byWordWrapping
        includeUntracked.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let optionsHeight = options.heightAnchor.constraint(equalToConstant: 0)
        optionsHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            keepIndex.leadingAnchor.constraint(equalTo: options.leadingAnchor),
            keepIndex.trailingAnchor.constraint(lessThanOrEqualTo: options.centerXAnchor, constant: -2),
            keepIndex.centerYAnchor.constraint(equalTo: options.centerYAnchor),
            includeUntracked.leadingAnchor.constraint(greaterThanOrEqualTo: options.centerXAnchor, constant: 2),
            includeUntracked.trailingAnchor.constraint(equalTo: options.trailingAnchor),
            includeUntracked.centerYAnchor.constraint(equalTo: options.centerYAnchor),
            options.heightAnchor.constraint(greaterThanOrEqualTo: keepIndex.heightAnchor),
            options.heightAnchor.constraint(greaterThanOrEqualTo: includeUntracked.heightAnchor),
            optionsHeight
        ])

        stashAllButton.toolTip = "Save local changes to a new stash, then revert local changes"
        stashSelectedButton.toolTip = "Stash changes for the selected files, then revert them to the original state"
        dropButton.toolTip = "Remove the selected stash from the list"
        applyButton.toolTip = "Apply the selected stash on top of the current working directory state"
        stashAllButton.target = self; stashAllButton.action = #selector(stashAll)
        stashSelectedButton.target = self; stashSelectedButton.action = #selector(stashSelected)
        dropButton.target = self; dropButton.action = #selector(dropSelected)
        applyButton.target = self; applyButton.action = #selector(applySelected)
        [stashAllButton, stashSelectedButton, dropButton, applyButton].forEach {
            $0.controlSize = .regular
            $0.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }

        status.font = AppSettingsStore.shared.applicationFont(size: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let statusRow = NSStackView(views: [progress, status])
        statusRow.orientation = .horizontal
        statusRow.spacing = 5

        let stack = NSStackView(views: [
            selectorRow,
            filesView,
            messageLabel,
            messageScroll,
            options,
            stashAllButton,
            stashSelectedButton,
            dropButton,
            applyButton,
            statusRow
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            selectorRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            filesView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            options.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stashAllButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stashSelectedButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
            dropButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
            applyButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        let filesMinimum = filesView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100)
        filesMinimum.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultHigh.rawValue - 10)
        filesMinimum.isActive = true
        leadingController.view = root
    }

    private var selection: Selection {
        guard selector.indexOfSelectedItem > 0,
              selector.indexOfSelectedItem - 1 < context.stashes.count else { return .workingDirectory }
        return .stash(context.stashes[selector.indexOfSelectedItem - 1].commitID)
    }

    private var selectedStash: Stash? {
        guard case .stash(let commitID) = selection else { return nil }
        return context.stashes.first { $0.commitID == commitID }
    }

    private func reloadSelector(initial: Bool = false, preferredCommitID: RevisionID? = nil, preferredIndex: Int? = nil) {
        let previous = selection
        selector.removeAllItems()
        selector.addItem(withTitle: "Current working directory changes")
        context.stashes.forEach { stash in
            selector.addItem(withTitle: "\(stash.selector.replacingOccurrences(of: "stash", with: "")): \(stash.subject)")
        }

        let selectedIndex: Int
        if let preferredCommitID,
           let stashIndex = context.stashes.firstIndex(where: { .object($0.commitID) == preferredCommitID }) {
            selectedIndex = stashIndex + 1
        } else if selectsFirstStash, preferredIndex == 0, !context.stashes.isEmpty {
            selectedIndex = 1
            selectsFirstStash = false
        } else if let preferredIndex {
            selectedIndex = min(max(0, preferredIndex), max(0, selector.numberOfItems - 1))
        } else if initial,
                  let initialStash,
                  let stashIndex = context.stashes.firstIndex(where: { $0.selector == initialStash }) {
            selectedIndex = stashIndex + 1
        } else if initial, selectsFirstStash, !context.stashes.isEmpty {
            selectedIndex = 1
            selectsFirstStash = false
        } else if !initial,
                  case .stash(let commitID) = previous,
                  let stashIndex = context.stashes.firstIndex(where: { $0.commitID == commitID }) {
            selectedIndex = stashIndex + 1
        } else {
            selectedIndex = 0
        }
        selector.selectItem(at: selectedIndex)
        loadSelectedEntry()
    }

    @objc private func selectionChanged() {
        loadSelectedEntry()
    }

    private func clearDiff() {
        diffTask?.cancel()
        diffController.apply(
            file: ChangedFile(id: "empty", path: "Select a changed file", oldPath: nil, changeType: .modified, additions: 0, deletions: 0),
            diff: nil
        )
    }

    private func loadSelectedEntry() {
        selectionTask?.cancel()
        diffTask?.cancel()
        displayFiles.removeAll()
        clearDiff()

        let requestedSelection = selection
        configureMessage(for: requestedSelection)
        setBusy(true, statusText: "Loading changes…", mutation: false)
        selectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let groups = try await makeGroups(for: requestedSelection)
                guard !Task.isCancelled, selection == requestedSelection else { return }
                filesController.apply(
                    groups: groups, revisions: groups.map(\.second), preferredPaths: filesController.currentlySelectedFiles().map(\.path))
                setBusy(false, statusText: groups.isEmpty ? "No changes." : "", mutation: false)
            } catch is CancellationError {
                return
            } catch {
                guard selection == requestedSelection else { return }
                setBusy(false, statusText: error.localizedDescription, mutation: false)
            }
        }
    }

    private func makeGroups(for selection: Selection) async throws -> [FileStatusGroup] {
        if submodulePaths == nil {
            submodulePaths = Set(try await source.loadRepositoryState().navigation.submodules.map(\.path))
        }
        switch selection {
        case .workingDirectory:
            let artificial = RevisionCommitBuilder.artificialRevisions(headID: context.headID)
            guard let indexCommit = artificial.first(where: { $0.id == .index }),
                  let worktreeCommit = artificial.first(where: { $0.id == .workingDirectory }) else { return [] }
            _ = try await source.loadWorkingDirectoryStatus()
            async let indexDetails = source.loadRevisionDetails(for: indexCommit)
            async let workspaceDetails = source.loadRevisionDetails(for: worktreeCommit)
            let (index, workspace) = try await (indexDetails, workspaceDetails)
            let indexFiles = register(index.files, commit: indexCommit, prefix: "index", staged: .index)
            let workspaceFiles = register(workspace.files, commit: worktreeCommit, prefix: "workspace", staged: .workTree)
            return [
                FileStatusGroup(first: .index, second: .workingDirectory, summary: "Working directory", files: workspaceFiles),
                FileStatusGroup(first: context.headID.map(RevisionID.object), second: .index, summary: "Commit index", files: indexFiles)
            ]

        case .stash(let commitID):
            guard let stash = context.stashes.first(where: { $0.commitID == commitID }) else {
                throw RepositoryMutationError.invalidStash(selectedStash?.selector ?? "stash")
            }
            let commit = RevisionCommitBuilder.stashRevision(stash)
            let details = try await source.loadRevisionDetails(for: commit)
            let files = register(details.files, commit: commit, prefix: stash.selector)
            return [FileStatusGroup(
                first: stash.parentID.map(RevisionID.object), second: .object(stash.commitID),
                summary: FileStatusDiffCalculator.diffWithParent + (stash.parentID?.shortString ?? ""), files: files)]
        }
    }

    private func register(_ files: [ChangedFile], commit: Commit, prefix: String, staged: FileStagedStatus = .none) -> [ChangedFile] {
        files.map { file in
            var file = file
            file.isSubmodule = submodulePaths?.contains(file.path) == true
            var display = file
            display.staged = staged
            display.id = "\(prefix)\u{0}\(file.id)"
            displayFiles[display.id] = DisplayFileContext(commit: commit, sourceFile: file)
            return display
        }
    }

    private func showDiff(for displayFile: ChangedFile) {
        diffController.selectionScope = selection == .workingDirectory ? .workingTree : .revision
        diffTask?.cancel()
        guard let context = displayFiles[displayFile.id] else {
            diffController.apply(file: displayFile, diff: nil)
            return
        }
        diffController.apply(file: displayFile, diff: nil)
        diffTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let diff = try await source.loadDiff(
                    for: context.commit,
                    file: context.sourceFile,
                    options: diffController.diffOptions
                )
                guard !Task.isCancelled else { return }
                diffController.apply(file: displayFile, diff: diff)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                diffController.apply(error: error, file: displayFile)
                status.stringValue = error.localizedDescription
            }
        }
    }

    private func configureMessage(for selection: Selection) {
        switch selection {
        case .workingDirectory:
            messageView.isEditable = true
            messageView.textColor = .labelColor
            messageView.string = context.stashes.isEmpty ? "There are no stashes." : ""
        case .stash:
            messageView.isEditable = false
            messageView.textColor = .labelColor
            messageView.string = selectedStash?.subject ?? ""
        }
        updateButtonStates()
    }

    @objc private func stashAll() {
        createStash(selectedOnly: false)
    }

    @objc private func stashSelected() {
        createStash(selectedOnly: true)
    }

    private func createStash(selectedOnly: Bool) {
        let paths = selectedOnly
            ? Array(Set(filesController.currentlySelectedFiles().map(\.path))).sorted()
            : []
        guard !selectedOnly || !paths.isEmpty else { return }
        let request = RepositoryStashCreateRequest(
            message: messageView.string,
            includeUntracked: includeUntracked.state == .on,
            keepIndex: keepIndex.state == .on,
            stagedOnly: false,
            selectedPaths: paths
        )
        mutate(statusText: selectedOnly ? "Stashing selected changes…" : "Stashing all changes…") {
            try await $0.createStash(request)
        } completion: { [weak self] result in
            self?.lastOperationSelectedCommitID = .workingDirectory
            self?.reloadSelector(preferredIndex: 0)
        }
    }

    @objc private func applySelected() {
        guard let stash = selectedStash else { return }
        mutate(statusText: "Applying \(stash.selector)…") {
            try await $0.applyStash(stash)
        } completion: { [weak self] result in
            self?.lastOperationSelectedCommitID = .workingDirectory
            self?.reloadSelector(preferredIndex: 0)
        }
    }

    @objc private func dropSelected() {
        guard let stash = selectedStash, let panel else { return }
        let droppedComboIndex = selector.indexOfSelectedItem
        mutationTask?.cancel()
        mutationTask = Task { @MainActor [weak self] in
            guard let self, await MutationDialogs.confirmDropStash(window: panel) else { return }
            mutate(statusText: "Dropping \(stash.selector)…", cancelExisting: false) {
                try await $0.dropStash(stash)
            } completion: { [weak self] result in
                guard let self else { return }
                lastOperationSelectedCommitID = result.selectedCommitID
                reloadSelector(preferredCommitID: result.selectedCommitID, preferredIndex: droppedComboIndex)
            }
        }
    }

    private func mutate(
        statusText: String,
        cancelExisting: Bool = true,
        operation: @escaping @Sendable (any RepositoryStashDataSource) async throws -> RepositoryMutationResult,
        completion: @escaping @MainActor (RepositoryMutationResult) -> Void
    ) {
        if cancelExisting { mutationTask?.cancel() }
        setBusy(true, statusText: statusText, mutation: true)
        mutationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let panel else { return }
                let source = source
                var result = try await MutationProcessDialog.perform(source: source, window: panel) { try await operation(source) }
                guard !Task.isCancelled else { return }
                repositoryChanged = true
                context = try await source.loadRepositoryState().stashContext
                if case .conflicts(let paths) = result.outcome {
                    status.stringValue = "\(result.message) \(paths.count) conflicted path(s) remain."
                    if await handleMergeConflicts(panel) {
                        context = try await source.loadRepositoryState().stashContext
                        result = RepositoryMutationResult(
                            selectedCommitID: result.selectedCommitID,
                            outcome: .completed,
                            message: "Repository refreshed after resolving stash conflicts."
                        )
                    }
                }
                guard !Task.isCancelled else { return }
                completion(result)
                setBusy(false, statusText: result.message, mutation: true)
            } catch is CancellationError {
                return
            } catch {
                if let refreshed = try? await source.loadRepositoryState().stashContext, !Task.isCancelled {
                    context = refreshed
                    reloadSelector()
                }
                setBusy(false, statusText: error.localizedDescription, mutation: true)
                if let panel { await MutationDialogs.showError(error, title: "Stash failed", window: panel) }
            }
        }
    }

    private func setBusy(_ busy: Bool, statusText: String, mutation: Bool) {
        if mutation {
            isMutating = busy
        } else {
            isLoadingSelection = busy
        }
        status.stringValue = statusText
        if isBusy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        updateButtonStates()
    }

    private func updateButtonStates() {
        let current = selection == .workingDirectory
        selector.isEnabled = !isBusy
        keepIndex.isEnabled = !isBusy
        includeUntracked.isEnabled = !isBusy
        stashAllButton.isEnabled = !isBusy
        stashSelectedButton.isEnabled = !isBusy && current && !filesController.currentlySelectedFiles().isEmpty
        dropButton.isEnabled = !isBusy && !current && selectedStash != nil
        applyButton.isEnabled = !isBusy && !current && selectedStash != nil
        messageView.isSelectable = !isBusy
        messageView.isEditable = !isBusy && current
    }

    private func focusInitialControl() {
        guard let panel else { return }
        if selection == .workingDirectory {
            panel.makeFirstResponder(messageView)
        } else {
            panel.makeFirstResponder(selector)
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === panel else { return event }
            if event.keyCode == 53 {
                if selector.cell?.isHighlighted == true {
                    return event
                }
                let selectedRange = messageView.selectedRange()
                if selectedRange.length > 0 {
                    messageView.setSelectedRange(NSRange(location: selectedRange.location, length: 0))
                    return nil
                }
                finish()
                return nil
            }
            switch ApplicationHotkeys.shared.matching(event, category: "Stash") {
            case "stash.next": changeSelectedStash(by: -1); return nil
            case "stash.previous": changeSelectedStash(by: 1); return nil
            case "stash.refresh": refreshWorkingDirectoryIfSelected(); return nil
            default: break
            }
            return event
        }
    }

    private func changeSelectedStash(by offset: Int) {
        let next = selector.indexOfSelectedItem + offset
        guard next >= 0, next < selector.numberOfItems else { return }
        selector.selectItem(at: next)
        loadSelectedEntry()
    }

    private func refreshWorkingDirectoryIfSelected() {
        guard selection == .workingDirectory else { return }
        selectionTask?.cancel()
        selectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                context = try await source.loadRepositoryState().stashContext
                guard !Task.isCancelled else { return }
                reloadSelector(preferredIndex: 0)
                status.stringValue = "Refreshed working directory changes."
            } catch { status.stringValue = error.localizedDescription }
        }
    }

    func windowDidResize(_ notification: Notification) {
        persistPreferences()
    }

    func windowWillClose(_ notification: Notification) {
        finish()
    }

    private func persistPreferences() {
        guard let panel else { return }
        var preferences = AppSettingsStore.shared.stashPreferences
        preferences.keepIndex = keepIndex.state == .on
        preferences.includeUntracked = includeUntracked.state == .on
        preferences.windowWidth = panel.contentLayoutRect.width
        preferences.windowHeight = panel.contentLayoutRect.height
        if let leading = splitView.arrangedSubviews.first {
            preferences.dividerPosition = leading.frame.width
        }
        AppSettingsStore.shared.saveStashPreferences(preferences)
    }

    private func finish() {
        guard !didClose else { return }
        didClose = true
        persistPreferences()
        mutationTask?.cancel()
        selectionTask?.cancel()
        diffTask?.cancel()
        refreshTask?.cancel()
        changesSubscription?.cancel()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        let close = onClose
        onClose = nil
        close?(StashDialogResult(
            selectedCommitID: lastOperationSelectedCommitID,
            repositoryChanged: repositoryChanged
        ))
    }
}

private final class WrappingCheckbox: NSButton {
    private var measuredWidth: CGFloat = 0

    var singleLineWidth: CGFloat {
        ceil(cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width ?? 0)
    }

    override var intrinsicContentSize: NSSize {
        guard let cell, bounds.width > 0 else { return super.intrinsicContentSize }
        let single = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let fitted = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude))
        return NSSize(width: ceil(single.width), height: ceil(max(single.height, fitted.height)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard abs(measuredWidth - newSize.width) > 0.5 else { return }
        measuredWidth = newSize.width
        invalidateIntrinsicContentSize()
    }
}
