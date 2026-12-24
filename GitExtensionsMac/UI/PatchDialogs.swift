import AppKit
import GitCommands
import GitExtensionsCore

enum PatchDialogMode { case format, apply, view }

@MainActor
final class PatchWindowController: NSWindowController, NSWindowDelegate {
    private let content: PatchViewController
    private let closed: () -> Void
    var onViewRevisions: (([Commit]) -> Void)? { didSet { content.onViewRevisions = onViewRevisions } }

    init(mode: PatchDialogMode, source: (any RepositoryPatchingDataSource)?, revisions: [Commit],
         selected: [RevisionID], currentBranch: String? = nil, workingDirectory: String? = nil, initialFile: URL? = nil, viewPatch: @escaping (URL) -> Void, changed: @escaping () -> Void,
         conflicts: @escaping (NSWindow) async -> Bool, addFiles: @escaping (@escaping () -> Void) -> Void = { _ in },
         closed: @escaping () -> Void) {
        self.closed = closed
        content = PatchViewController(mode: mode, source: source, revisions: revisions, selected: selected,
                                      currentBranch: currentBranch, workingDirectory: workingDirectory, initialFile: initialFile,
                                      viewPatch: viewPatch, changed: changed, conflicts: conflicts, addFiles: addFiles)
        let window = FormWindow(contentViewController: content)
        window.title = mode == .format ? "Format patch" : mode == .apply ? "Apply patch" + (workingDirectory.map { " (\($0))" } ?? "") : "View patch file"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(mode == .format ? NSSize(width: 1030, height: 665) : mode == .apply ? NSSize(width: 711, height: 436) : NSSize(width: 760, height: 520))
        window.minSize = NSSize(width: mode == .apply ? 720 : 640, height: 410)
        window.isReleasedWhenClosed = false
        if !window.setFrameUsingName("Patch.\(mode)") { OwnedModalWindow.center(window, over: OwnedModalWindow.defaultOwner) }
        window.setFrameAutosaveName("Patch.\(mode)")
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !content.isBusy }
    func windowWillClose(_ notification: Notification) { closed() }
}

@MainActor
private final class PatchViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onViewRevisions: (([Commit]) -> Void)? { didSet { revisionGrid.onViewSelected = onViewRevisions } }
    let mode: PatchDialogMode
    let source: (any RepositoryPatchingDataSource)?
    let revisions: [Commit]
    let selected: [RevisionID]
    let currentBranch: String?
    let changed: () -> Void
    let conflicts: (NSWindow) async -> Bool
    let addFiles: (@escaping () -> Void) -> Void
    let workingDirectory: String?
    let initialFile: URL?
    let viewPatch: (URL) -> Void
    private let path = NSTextField(string: "")
    private let directoryMode = NSButton(radioButtonWithTitle: "Patch directory", target: nil, action: nil)
    private let fileMode = NSButton(radioButtonWithTitle: "Patch file", target: nil, action: nil)
    private let directoryPath = NSTextField(string: "")
    private let conflictNotice = NSButton(title: "There are unresolved merge conflicts", target: nil, action: nil)
    private var showsInitialRecoveryState = true
    private let ignoreWhitespace = NSButton(checkboxWithTitle: "Ignore Wh.spc.", target: nil, action: nil)
    private let signOff = NSButton(checkboxWithTitle: "Sign-Off", target: nil, action: nil)
    private let table = NSTableView()
    private let viewer = DiffContentViewController()
    private var viewPatchSplit: NSSplitView?
    private var didPositionViewPatchSplit = false

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let split = viewPatchSplit, !didPositionViewPatchSplit else { return }
        didPositionViewPatchSplit = true
        split.layoutSubtreeIfNeeded()
        split.setPosition(270, ofDividerAt: 0)
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        guard mode == .apply, let width = table.enclosingScrollView?.contentSize.width, width != fittedTableWidth else { return }
        fittedTableWidth = width
        table.sizeToFit()
    }
    private var fittedTableWidth: CGFloat = 0
    private let revisionGrid = RevisionGridViewController()
    private let status = MessageLabel.make()
    private var buttons: [String: NSButton] = [:]
    private var preview: PatchPreview?
    private var operation: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewGeneration = 0
    private var patchState: RepositoryPatchState?
    private static var sessionSkippedNumbers: Set<Int> = []
    private var skippedNumbers: Set<Int> {
        get { Self.sessionSkippedNumbers }
        set { Self.sessionSkippedNumbers = newValue }
    }
    var isBusy: Bool { operation != nil }

    init(mode: PatchDialogMode, source: (any RepositoryPatchingDataSource)?, revisions: [Commit], selected: [RevisionID],
         currentBranch: String?, workingDirectory: String?, initialFile: URL?, viewPatch: @escaping (URL) -> Void,
         changed: @escaping () -> Void, conflicts: @escaping (NSWindow) async -> Bool, addFiles: @escaping (@escaping () -> Void) -> Void) {
        self.mode = mode; self.source = source; self.revisions = revisions; self.selected = selected
        self.currentBranch = currentBranch
        self.changed = changed; self.conflicts = conflicts; self.addFiles = addFiles
        self.workingDirectory = workingDirectory
        self.initialFile = initialFile; self.viewPatch = viewPatch
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        if mode != .format { stack.distribution = .fill }
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        path.target = self; path.action = #selector(loadPreview)
        path.delegate = self
        let browse = button("Browse", key: "browse", action: #selector(browse(_:)))
        if mode == .apply {
            ignoreWhitespace.state = UserDefaults.standard.bool(forKey: "ApplyPatchIgnoreWhitespace") ? .on : .off
            signOff.state = (UserDefaults.standard.object(forKey: "ApplyPatchSignOff") as? Bool ?? true) ? .on : .off
            for control in [fileMode, directoryMode, ignoreWhitespace, signOff] {
                control.target = self; control.action = #selector(optionsChanged(_:))
            }
            fileMode.state = .on
            path.setAccessibilityIdentifier("ApplyPatch.File")
            directoryPath.setAccessibilityIdentifier("ApplyPatch.Directory")
            fileMode.setAccessibilityIdentifier("ApplyPatch.FileMode")
            directoryMode.setAccessibilityIdentifier("ApplyPatch.DirectoryMode")
            directoryPath.target = self; directoryPath.delegate = self
            let browseDirectory = button("Browse", key: "browseDir", action: #selector(browse(_:)))
            path.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            let fileRow = NSStackView(views: [fileMode, path, browse])
            let directoryRow = NSStackView(views: [directoryMode, directoryPath, browseDirectory])
            let left = NSStackView(views: [fileRow, directoryRow]); left.orientation = .vertical; left.alignment = .leading
            for row in [fileRow, directoryRow] {
                row.distribution = .fill
                row.widthAnchor.constraint(equalTo: left.widthAnchor).isActive = true
            }
            for button in [browse, browseDirectory] {
                button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
            }
            let applyButton = button("Apply patch", key: "apply", action: #selector(apply))
            let right = NSStackView(views: [applyButton, ignoreWhitespace, signOff]); right.orientation = .vertical; right.alignment = .leading
            applyButton.widthAnchor.constraint(equalToConstant: 150).isActive = true
            let top = NSStackView(views: [left, right]); top.alignment = .top; top.distribution = .fill
            top.setAccessibilityIdentifier("ApplyPatch.Top")
            stack.addArrangedSubview(top)
            top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            fileMode.widthAnchor.constraint(equalTo: directoryMode.widthAnchor).isActive = true
            directoryPath.widthAnchor.constraint(equalTo: path.widthAnchor).isActive = true
        } else {
            let pathRow = NSStackView(views: [NSTextField(labelWithString: mode == .view ? "Patch" : "Patch:"), path, browse])
            pathRow.setContentHuggingPriority(.required, for: .vertical)
            pathRow.setAccessibilityIdentifier("ViewPatch.PathRow")
            if mode == .view {
                pathRow.heightAnchor.constraint(equalToConstant: max(path.fittingSize.height, browse.fittingSize.height)).isActive = true
            }
            stack.addArrangedSubview(pathRow)
            pathRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if mode == .format {
            path.stringValue = UserDefaults.standard.string(forKey: "LastFormatPatchDir") ?? ""
            addChild(revisionGrid)
            stack.addArrangedSubview(revisionGrid.view)
            revisionGrid.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            revisionGrid.beginIncrementalLoad()
            revisionGrid.appendIncrementalBatch(revisions.filter { !$0.isArtificial })
            revisionGrid.selectCommits(ids: selected)
        } else {
            for (key, title, width) in mode == .apply
                ? [("status", "Status", 70.0), ("number", "Name", 50.0), ("subject", "Subject", 160.0), ("author", "Author", 110.0), ("date", "Date", 120.0)]
                : [("file", "Filename", 450.0), ("change", "Change", 90.0), ("type", "Type", 65.0)] {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
                column.title = title; column.width = width
                column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
                if mode == .apply {
                    column.resizingMask = key == "subject" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                    if key == "subject" { column.minWidth = 80 }
                }
                table.addTableColumn(column)
            }
            table.delegate = self; table.dataSource = self
            table.target = self; table.doubleAction = #selector(openSeriesPatch)
            let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
            if mode == .view {
                addChild(viewer)
                viewer.supportedFileCommands = []
                viewer.toolbarMode = .fixedDiff
                viewer.showsLocalToolbar = true
                viewer.onOptionsChanged = { [weak self] _ in
                    guard let self else { return }
                    let selected = fileRows.indices.contains(table.selectedRow) ? fileRows[table.selectedRow].id : nil
                    reloadPreview(selecting: selected)
                }
                let split = NSSplitView()
                split.isVertical = false
                split.dividerStyle = .thin
                split.setContentHuggingPriority(.init(1), for: .vertical)
                viewer.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
                split.setAccessibilityIdentifier("ViewPatch.Split")
                scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 150)
                viewer.view.frame = NSRect(x: 0, y: 151, width: 600, height: 300)
                split.addArrangedSubview(scroll)
                split.addArrangedSubview(viewer.view)
                split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
                stack.addArrangedSubview(split)
                split.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                split.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
                viewPatchSplit = split
            } else {
                scroll.borderType = .bezelBorder
                scroll.hasHorizontalScroller = true
                scroll.autohidesScrollers = true
                scroll.setAccessibilityIdentifier("ApplyPatch.Series")
                table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
                table.usesAlternatingRowBackgroundColors = true
                conflictNotice.target = self
                conflictNotice.action = #selector(resolveConflicts)
                conflictNotice.isBordered = false
                conflictNotice.wantsLayer = true
                conflictNotice.layer?.backgroundColor = NSColor(srgbRed: 230 / 255, green: 99 / 255, blue: 99 / 255, alpha: 1).cgColor
                (conflictNotice.cell as? NSButtonCell)?.wraps = true
                conflictNotice.attributedTitle = NSAttributedString(string: conflictNotice.title, attributes: [
                    .foregroundColor: NSColor.black, .font: AppSettingsStore.shared.applicationFont(size: 12)
                ])
                conflictNotice.widthAnchor.constraint(equalToConstant: 150).isActive = true
                conflictNotice.heightAnchor.constraint(equalToConstant: 78).isActive = true
                let column = [button("Solve conflicts", key: "conflicts", action: #selector(resolveConflicts)),
                              button("Add files", key: "add", action: #selector(stageFiles)),
                              button("Conflicts resolved", key: "resolved", action: #selector(resolved)),
                              button("Skip patch", key: "skip", action: #selector(skip)),
                              button("Abort patch", key: "abort", action: #selector(abort))]
                column.forEach { $0.widthAnchor.constraint(equalToConstant: 150).isActive = true }
                let right = NSStackView(views: column + [conflictNotice]); right.orientation = .vertical; right.alignment = .leading
                right.setAccessibilityIdentifier("ApplyPatch.Actions")
                right.setCustomSpacing(18, after: column[0])
                right.setCustomSpacing(18, after: column[1])
                let lower = NSStackView(views: [scroll, right]); lower.alignment = .top; lower.distribution = .fill
                stack.addArrangedSubview(lower)
                NSLayoutConstraint.activate([
                    lower.widthAnchor.constraint(equalTo: stack.widthAnchor),
                    scroll.heightAnchor.constraint(equalTo: lower.heightAnchor),
                    scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200)
                ])
                lower.setContentHuggingPriority(.init(1), for: .vertical)
            }
        }
        stack.addArrangedSubview(status)
        status.maximumNumberOfLines = 2
        status.setContentHuggingPriority(.required, for: .vertical)
        status.lineBreakMode = .byTruncatingTail
        status.heightAnchor.constraint(lessThanOrEqualToConstant: 34).isActive = true
        status.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if mode == .format {
            let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let branchName = NSTextField(labelWithString: "Current branch: \(currentBranch ?? RepositoryHistory.detachedBranch)")
            let bottom = NSStackView(views: [branchName, spacer, button("Create patch(es)", key: "format", action: #selector(format))])
            bottom.setAccessibilityIdentifier("FormatPatch.BottomRow")
            stack.addArrangedSubview(bottom)
            bottom.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        view = root
        if let initialFile {
            path.stringValue = initialFile.path
            if mode == .apply {
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: initialFile.path, isDirectory: &directory), directory.boolValue {
                    directoryMode.state = .on
                    fileMode.state = .off
                    directoryPath.stringValue = initialFile.path
                    path.stringValue = ""
                }
            }
            loadPreview()
        }
        updateButtons()
        if mode == .apply { Task { await reloadState() } }
    }

    private func button(_ title: String, key: String, action: Selector) -> NSButton {
        let result = NSButton(title: title, target: self, action: action)
        buttons[key] = result
        return result
    }
    private func updateButtons() {
        let active = patchState?.isApplying == true
        for button in buttons.values { button.isEnabled = !isBusy; button.keyEquivalent = "" }
        let usesDirectory = mode == .apply && directoryMode.state == .on
        path.isEnabled = !isBusy && !active && !usesDirectory
        directoryPath.isEnabled = !isBusy && !active && usesDirectory
        [fileMode, directoryMode, ignoreWhitespace, signOff].forEach { $0.isEnabled = !isBusy && !active }
        buttons["browse"]?.isEnabled = !isBusy && !active && !usesDirectory
        buttons["browseDir"]?.isEnabled = !isBusy && !active && usesDirectory
        conflictNotice.isHidden = patchState?.hasConflicts != true
        buttons["apply"]?.isEnabled = !isBusy && !active
        for key in ["resolved", "skip", "abort", "add"] { buttons[key]?.isEnabled = !isBusy && active }
        buttons["resolved"]?.isEnabled = !isBusy && active && patchState?.hasConflicts == false
        buttons["conflicts"]?.isEnabled = !isBusy && patchState?.hasConflicts == true
        if showsInitialRecoveryState, !isBusy, mode != .format {
            for key in ["conflicts", "add", "resolved", "skip", "abort"] { buttons[key]?.isEnabled = true }
        }
        let defaultKey = mode == .format ? "format" : active ? (patchState?.hasConflicts == true ? "conflicts" : "resolved") : "apply"
        if !isBusy { buttons[defaultKey]?.keyEquivalent = "\r" }
        buttons["conflicts"]?.title = defaultKey == "conflicts" ? ">Solve conflicts<" : "Solve conflicts"
        buttons["resolved"]?.title = defaultKey == "resolved" ? ">Conflicts resolved<" : "Conflicts resolved"
    }
    @objc private func optionsChanged(_ sender: NSButton) {
        if sender === fileMode { directoryMode.state = fileMode.state == .on ? .off : .on }
        if sender === directoryMode { fileMode.state = directoryMode.state == .on ? .off : .on }
        if showsInitialRecoveryState, sender === directoryMode || sender === fileMode { showsInitialRecoveryState = false }
        UserDefaults.standard.set(ignoreWhitespace.state == .on, forKey: "ApplyPatchIgnoreWhitespace")
        UserDefaults.standard.set(signOff.state == .on, forKey: "ApplyPatchSignOff")
        updateButtons()
    }
    @objc private func browse(_ sender: NSButton) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        let choosesDirectory = mode == .format || sender === buttons["browseDir"]
        panel.canChooseDirectories = choosesDirectory
        panel.canChooseFiles = !choosesDirectory
        let field = mode == .apply && choosesDirectory ? directoryPath : path
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            field.stringValue = url.path
            if self.mode == .format { UserDefaults.standard.set(url.path, forKey: "LastFormatPatchDir") }
            else if self.directoryMode.state != .on { self.loadPreview() }
        }
    }
    @objc private func loadPreview() {
        reloadPreview(selecting: nil)
    }

    private func reloadPreview(selecting selectedFileID: String?) {
        guard mode == .view, !path.stringValue.isEmpty else { return }
        previewTask?.cancel(); previewGeneration += 1
        preview = nil; table.reloadData(); viewer.view.isHidden = false
        let generation = previewGeneration
        let url = URL(fileURLWithPath: (path.stringValue as NSString).expandingTildeInPath)
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let preview = try await PatchPreviewParser.load(url, encoding: viewer.diffOptions.textEncoding)
                guard !Task.isCancelled, generation == previewGeneration else { return }
                self.preview = preview; table.reloadData()
                if !preview.files.isEmpty {
                    let row = fileRows.firstIndex { $0.id == selectedFileID } ?? 0
                    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    showSelectedFile()
                }
            } catch { if generation == previewGeneration { status.stringValue = error.localizedDescription } }
        }
    }
    func controlTextDidChange(_ notification: Notification) {
        guard mode == .format else { return }
        let value = (path.stringValue as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory), isDirectory.boolValue {
            UserDefaults.standard.set(value, forKey: "LastFormatPatchDir")
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        mode == .apply && patchState?.isApplying == true ? patchState?.series.count ?? 0 : preview?.files.count ?? 0
    }
    private var seriesRows: [RepositoryPatchEntry] {
        ordered(patchState?.series ?? []) { entry, key in
            switch key {
            case "status": return skippedNumbers.contains(entry.number) ? "Skipped" : entry.status.rawValue
            case "number": return entry.file.lastPathComponent
            case "author": return entry.author
            case "date": return entry.date
            default: return entry.subject
            }
        }
    }
    private var fileRows: [ChangedFile] {
        ordered(preview?.files ?? []) { file, key in
            switch key {
            case "change": return preview?.metadata[file.id]?.change.rawValue ?? ""
            case "type": return preview?.metadata[file.id]?.fileType.rawValue ?? ""
            default: return file.oldPath ?? file.path
            }
        }
    }
    private func ordered<T>(_ values: [T], field: (T, String) -> String) -> [T] {
        guard let descriptor = table.sortDescriptors.first, let key = descriptor.key else { return values }
        return values.enumerated().sorted { a, b in
            let first = field(a.element, key); let second = field(b.element, key)
            let order = mode == .view ? first.compare(second, options: .literal) : first.localizedCompare(second)
            if order == .orderedSame { return a.offset < b.offset }
            return descriptor.ascending ? order == .orderedAscending : order == .orderedDescending
        }.map(\.element)
    }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        table.reloadData()
        if numberOfRows(in: table) > 0 {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            showSelectedFile()
        }
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if mode == .apply, let state = patchState, state.isApplying, state.series.indices.contains(row) {
            let entry = seriesRows[row]
            let text: String
            switch tableColumn?.identifier.rawValue {
            case "status": text = skippedNumbers.contains(entry.number) ? "Skipped" : entry.status.rawValue
            case "number": text = entry.file.lastPathComponent
            case "author": text = entry.author
            case "date": text = entry.date
            default: text = entry.subject
            }
            let label = TableLabel(labelWithString: text)
            label.lineBreakMode = .byTruncatingTail
            return label
        }
        guard fileRows.indices.contains(row) else { return nil }
        let file = fileRows[row]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "change": text = preview?.metadata[file.id]?.change.rawValue ?? ""
        case "type": text = preview?.metadata[file.id]?.fileType.rawValue ?? ""
        default: text = file.oldPath ?? file.path
        }
        return TableLabel(labelWithString: text)
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showSelectedFile() }
    @objc private func openSeriesPatch() {
        guard mode == .apply, let state = patchState, state.isApplying,
              state.series.indices.contains(table.selectedRow) else { return }
        viewPatch(seriesRows[table.selectedRow].file)
    }
    private func showSelectedFile() {
        guard let preview, preview.files.indices.contains(table.selectedRow) else { return }
        let file = fileRows[table.selectedRow]
        viewer.view.isHidden = false
        viewer.apply(file: file, diff: preview.diffs[file.id])
    }
    @objc private func format() {
        guard let source else { return }
        let ids = Set(revisionGrid.selectedRevisionIDs)
        let chosen = revisions.filter { ids.contains($0.id) }.reversed().compactMap { commit in
            commit.objectID.map { PatchRevision(id: $0, firstParent: commit.parentIDs.first) }
        }
        guard !path.stringValue.isEmpty else {
            Task { @MainActor [weak self] in await MutationDialogs.showValidationError("You need to enter an output path.", caption: "Error", window: self?.view.window) }
            return
        }
        guard !chosen.isEmpty else {
            Task { @MainActor [weak self] in await MutationDialogs.showValidationError("You need to select at least one revision", caption: "Patch error", window: self?.view.window) }
            return
        }
        let url = URL(fileURLWithPath: (path.stringValue as NSString).expandingTildeInPath)
        showsInitialRecoveryState = false
        operation = Task {
            do {
                let output = try await source.formatPatches(chosen, outputDirectory: url)
                operation = nil; updateButtons()
                guard !output.isEmpty else {
                    await MutationDialogs.showValidationError("Unable to create patch file(s)", caption: "Patch error", window: view.window)
                    return
                }
                let alert = NSAlert(); alert.messageText = "Patch result"; alert.informativeText = output
                if let window = view.window { await alert.beginSheetModal(for: window); window.close() }
            } catch { status.stringValue = error.localizedDescription; operation = nil; updateButtons() }
        }
        updateButtons()
    }
    @objc private func apply() {
        guard let source else { return }
        let activePath = directoryMode.state == .on ? directoryPath.stringValue : path.stringValue
        guard !activePath.isEmpty else {
            Task { @MainActor [weak self] in
                await MutationDialogs.showValidationError("Please select a patch to apply", caption: "Error", window: self?.view.window)
                self?.view.window?.close()
            }
            return
        }
        let url = URL(fileURLWithPath: (activePath as NSString).expandingTildeInPath)
        let directoryModeSelected = directoryMode.state == .on
        let input: PatchInput = directoryModeSelected ? .directory(url) : .file(url)
        let sign = signOff.state == .on; let ignore = ignoreWhitespace.state == .on
        skippedNumbers = []
        run(showsProcess: !directoryModeSelected, closesWhenFinished: true) { [source] output in
            try await source.applyPatches(input, signOff: sign, ignoreWhitespace: ignore, output: output)
        }
    }
    @objc private func resolved() { continueWith(.resolved) }
    @objc private func skip() { if let next = patchState?.next { skippedNumbers.insert(next) }; continueWith(.skip) }
    @objc private func abort() { skippedNumbers = []; continueWith(.abort) }
    private func continueWith(_ action: PatchContinuation) {
        guard let source else { return }
        run { [source] output in try await source.continuePatches(action, output: output) }
    }
    private func run(showsProcess: Bool = true, closesWhenFinished: Bool = false,
                     _ action: @escaping @Sendable (@escaping GitOutputHandler) async throws -> RepositoryPatchResult) {
        guard let window = view.window else { return }
        showsInitialRecoveryState = false
        operation = Task { [self] in
            var result: RepositoryPatchResult?
            if showsProcess {
                let title = workingDirectory.map { "Process (\($0))" } ?? "Process"
                result = await HostingProcessDialog.read(title, parent: window, succeeded: { $0.succeeded }, operation: action)
            } else {
                do {
                    result = try await OutputHistoryRecording.perform { try await action { _ in } }
                    if let result, !result.succeeded, !result.state.isApplying {
                        await MutationDialogs.showValidationError(result.output, caption: "Error", window: window)
                    }
                } catch { await MutationDialogs.showError(error, title: "Apply patch", window: window) }
            }
            if result?.changed != false { changed() }
            await reloadState()
            operation = nil
            updateButtons()
            if closesWhenFinished, patchState?.isApplying == false, patchState?.hasConflicts == false { window.close() }
        }
        updateButtons()
    }
    private func reloadState() async {
        guard let source else { return }
        do { patchState = try await source.loadPatchState() }
        catch { status.stringValue = error.localizedDescription }
        refreshSeries()
        updateButtons()
    }
    private func refreshSeries() {
        table.reloadData()
        if let row = seriesRows.firstIndex(where: { $0.status == .applying }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }
    @objc private func resolveConflicts() {
        guard let window = view.window else { return }
        showsInitialRecoveryState = false
        operation = Task {
            if await conflicts(window) { changed() }
            operation = nil; await reloadState()
        }
        updateButtons()
    }
    @objc private func stageFiles() {
        addFiles { [weak self] in Task { await self?.reloadState() } }
    }
}
