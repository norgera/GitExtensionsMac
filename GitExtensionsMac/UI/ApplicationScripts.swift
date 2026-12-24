import AppKit
import GitCommands
import GitExtensionsCore

@MainActor
final class ApplicationScriptsMenu: NSMenu, NSMenuDelegate {
    enum Placement { case toolbar, revisions, files }
    private let placement: Placement
    private let execute: (ScriptDefinition) -> Void
    private let manage: (() -> Void)?

    init(placement: Placement, execute: @escaping (ScriptDefinition) -> Void, manage: (() -> Void)? = nil) {
        self.placement = placement; self.execute = execute; self.manage = manage
        super.init(title: "Scripts")
        delegate = self
        autoenablesItems = false
        menuNeedsUpdate(self)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    static func includes(_ script: ScriptDefinition, placement: Placement) -> Bool {
        guard script.enabled else { return false }
        switch placement {
        case .toolbar: return script.onEvent == .showInUserMenuBar
        case .revisions: return script.addToRevisionGridContextMenu
        case .files: return script.onEvent == .showInFileList
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        if placement == .toolbar { addItem(withTitle: "Scripts", action: nil, keyEquivalent: "") }
        do {
            for script in try ApplicationScriptsStore.shared.load() where script.enabled {
                guard Self.includes(script, placement: placement) else { continue }
                let item = NSMenuItem(title: script.displayName, action: #selector(run(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = script
                if let image = script.menuImage { AppKitFactory.setMenuImage(image, for: item) }
                addItem(item)
            }
            if items.isEmpty { let item = addItem(withTitle: "No scripts configured", action: nil, keyEquivalent: ""); item.isEnabled = false }
        } catch {
            let item = addItem(withTitle: error.localizedDescription, action: nil, keyEquivalent: ""); item.isEnabled = false
        }
        if manage != nil {
            addItem(.separator())
            let item = addItem(withTitle: "Configure scripts…", action: #selector(configure), keyEquivalent: ""); item.target = self
        }
    }
    @objc private func run(_ item: NSMenuItem) { if let script = item.representedObject as? ScriptDefinition { execute(script) } }
    @objc private func configure() { manage?() }
}

@MainActor
struct ApplicationScriptHooks {
    let begin: () -> Void
    let end: () -> Void
    let run: (ScriptEvent) async -> Bool
    var contextualRun: ((ScriptEvent, [String: [String]]) async -> Bool)? = nil
    var manualRun: ((ScriptDefinition, [String: [String]]) async -> Bool)? = nil
    var childHooks: ((any RepositoryBrowsingDataSource) -> ApplicationScriptHooks)? = nil

    func runWithOptions(_ event: ScriptEvent, options: [String: [String]]) async -> Bool {
        if let contextualRun { return await contextualRun(event, options) }
        return await run(event)
    }
}

@MainActor
final class ApplicationScriptsStore {
    static let shared = ApplicationScriptsStore()
    private let defaults: UserDefaults
    private let key = "GitExtensionsMac.applicationScripts.v1"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() throws -> [ScriptDefinition] {
        guard let data = defaults.data(forKey: key) else { return Self.defaultScripts }
        var scripts = try JSONDecoder().decode([ScriptDefinition].self, from: data)
        var used = Set<Int>()
        var next = max(8999, scripts.map(\.hotkeyCommandIdentifier).max() ?? 8999) + 1
        for index in scripts.indices {
            if !used.insert(scripts[index].hotkeyCommandIdentifier).inserted {
                scripts[index].hotkeyCommandIdentifier = next
                used.insert(next); next += 1
            }
        }
        return scripts
    }

    func save(_ scripts: [ScriptDefinition]) throws {
        defaults.set(try JSONEncoder().encode(scripts), forKey: key)
    }

    static var defaultScripts: [ScriptDefinition] {
        [("Fetch changes after commit", "fetch", ScriptEvent.afterCommit),
         ("Update submodules after pull", "submodule update --init --recursive", .afterPull)].enumerated().map { index, definition in
            var script = ScriptDefinition()
            script.name = definition.0; script.arguments = definition.1
            script.command = "git"; script.onEvent = definition.2
            script.enabled = false; script.askConfirmation = true
            script.hotkeyCommandIdentifier = 9000 + index
            return script
        }
    }
}

@MainActor
enum ApplicationScriptEvents {
    static func run(_ event: ScriptEvent, scripts: [ScriptDefinition],
                    execute: (ScriptDefinition) async throws -> Bool) async throws -> Bool {
        for script in scripts where script.enabled && script.onEvent == event {
            try Task.checkCancellation()
            if try await !execute(script) { return false }
        }
        return true
    }
}

@MainActor
enum ScriptPrompts {
    static func resolve(_ definition: ScriptDefinition, options: [String: [String]],
                        input: (String?, String) async -> String?,
                        files: () async -> String?) async -> ScriptDefinition? {
        var script = definition
        let pattern = #"\{UserInput:([^}=]+)(=([^{}]*((\{[^{}]+\})+[^{}]*)*))?\}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        while let match = regex.firstMatch(in: script.arguments, range: NSRange(script.arguments.startIndex..., in: script.arguments)) {
            let token = String(script.arguments[Range(match.range, in: script.arguments)!].dropFirst().dropLast())
            let label = String(script.arguments[Range(match.range(at: 1), in: script.arguments)!])
            let value = Range(match.range(at: 3), in: script.arguments).map { String(script.arguments[$0]) } ?? ""
            let initial = ScriptExecution.expand(value, options: options, powerShell: script.isPowerShell)
            guard let answer = await input(label, initial) else { return nil }
            script.arguments = ScriptExecution.replaceOption(token, in: script.arguments, values: [answer], powerShell: script.isPowerShell)
            script.arguments = ScriptExecution.replaceOption("UserInput:\(label)", in: script.arguments, values: [answer], powerShell: script.isPowerShell)
        }
        if script.arguments.contains("{UserInput}") {
            guard let answer = await input(nil, "") else { return nil }
            script.arguments = ScriptExecution.expand(script.arguments, options: ["UserInput": [answer]], powerShell: script.isPowerShell)
        }
        if script.arguments.contains("{UserFiles}") {
            guard let selected = await files() else { return nil }
            script.arguments = ScriptExecution.replaceOption("UserFiles", in: script.arguments, values: [selected], powerShell: script.isPowerShell)
        }
        return script
    }

    static func resolve(_ script: ScriptDefinition, options: [String: [String]]) async -> ScriptDefinition? {
        let result = await resolve(script, options: options, input: { label, initial in
            ScriptInputWindow(scriptName: script.displayName, label: label, initial: initial).run()
        }, files: {
            ScriptInputWindow(scriptName: script.displayName, label: nil, initial: "", files: true).run()
        })
        if result == nil {
            let alert = NSAlert(); alert.messageText = script.displayName
            alert.informativeText = "Script not started."
            alert.addButton(withTitle: "OK"); alert.runModal()
        }
        return result
    }
}

@MainActor
final class ScriptsSettingsEditor: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    private static let minimumUserScriptID = 9000
    private static let noIcon = "(none)"
    private static let iconNames: [String] = (Bundle.main.urls(forResourcesWithExtension: "png", subdirectory: nil) ?? [])
        .map { $0.deletingPathExtension().lastPathComponent }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    private(set) var scripts: [ScriptDefinition]
    var onChange: (([ScriptDefinition]) -> Void)?
    var onSelection: ((Int) -> Void)?
    let table = NSTableView()
    let addButton = NSButton(), deleteButton = NSButton(), upButton = NSButton(), downButton = NSButton()
    let argumentsHelpButton = NSButton(title: "?", target: nil, action: nil)
    let nameField = NSTextField(string: ""), commandField = NSTextField(string: ""), argumentsField = NSTextField(), iconFileField = NSTextField(string: "")
    let enabledCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let confirmationCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let powerShellCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let backgroundCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let revisionGridCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let eventPopUp = NSPopUpButton(), iconPopUp = NSPopUpButton()
    private let commandBrowse = NSButton(title: "Browse", target: nil, action: nil)
    private let iconFileBrowse = NSButton(title: "Browse", target: nil, action: nil)
    private var argumentsHelp: ScriptArgumentsHelpWindow?

    init(scripts: [ScriptDefinition], selected: Int = 0) {
        self.scripts = scripts
        super.init(frame: .zero)
        build()
        table.reloadData()
        select(min(max(0, selected), scripts.count - 1))
    }

    required init?(coder: NSCoder) { nil }

    private var selectedIndex: Int? { scripts.indices.contains(table.selectedRow) ? table.selectedRow : nil }

    private func build() {
        for (id, title, width) in [("name", "Name", 200.0), ("event", "Event", 130.0), ("command", "Command", 330.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title; column.width = width
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsEmptySelection = true
        table.rowHeight = 20
        table.dataSource = self; table.delegate = self
        table.setAccessibilityIdentifier("Scripts.List")
        let list = NSScrollView()
        list.documentView = table; list.hasVerticalScroller = true; list.borderType = .bezelBorder
        list.autohidesScrollers = true

        let buttons: [(NSButton, String, String, Selector)] = [
            (addButton, "RemoteAdd", "Add", #selector(add)), (deleteButton, "RemoteDelete", "Delete", #selector(deleteScript)),
            (upButton, "ArrowUp", "Move up", #selector(moveScriptUp)), (downButton, "ArrowDown", "Move down", #selector(moveScriptDown))
        ]
        for (button, image, title, action) in buttons {
            button.image = AppKitFactory.resourceImage(image, accessibilityDescription: title)
            button.imagePosition = .imageOnly; button.bezelStyle = .rounded
            button.toolTip = title; button.setAccessibilityLabel(title)
            button.target = self; button.action = action
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        }
        argumentsHelpButton.bezelStyle = .helpButton; argumentsHelpButton.title = ""
        argumentsHelpButton.toolTip = "Arguments help"
        argumentsHelpButton.setAccessibilityIdentifier("Scripts.ArgumentsHelp")
        argumentsHelpButton.target = self; argumentsHelpButton.action = #selector(showArgumentsHelp)
        let side = NSStackView(views: [addButton, deleteButton, upButton, downButton, argumentsHelpButton])
        side.orientation = .vertical; side.spacing = 6

        for field in [nameField, commandField, argumentsField, iconFileField] { field.delegate = self }
        argumentsField.usesSingleLineMode = false
        argumentsField.maximumNumberOfLines = 3
        argumentsField.lineBreakMode = .byCharWrapping
        for check in [enabledCheck, confirmationCheck, powerShellCheck, backgroundCheck, revisionGridCheck] {
            check.target = self; check.action = #selector(controlChanged)
        }
        eventPopUp.addItems(withTitles: ScriptEvent.allCases.map(\.rawValue))
        iconPopUp.addItems(withTitles: [Self.noIcon] + Self.iconNames)
        iconPopUp.menu?.delegate = self
        for popUp in [eventPopUp, iconPopUp] { popUp.target = self; popUp.action = #selector(controlChanged) }
        commandBrowse.target = self; commandBrowse.action = #selector(browseCommand)
        iconFileBrowse.target = self; iconFileBrowse.action = #selector(browseIconFile)

        let grid = NSGridView()
        grid.rowSpacing = 5; grid.columnSpacing = 10; grid.rowAlignment = .firstBaseline
        func category(_ title: String) {
            let label = NSTextField(labelWithString: title)
            label.font = AppSettingsStore.shared.applicationFont(size: NSFont.systemFontSize, weight: .bold)
            let row = grid.addRow(with: [label, NSGridCell.emptyContentView])
            row.mergeCells(in: NSRange(location: 0, length: 2))
            if grid.numberOfRows > 1 { row.topPadding = 6 }
        }
        func property(_ title: String, _ control: NSView, browse: NSButton? = nil, toolTip: String? = nil) {
            let label = NSTextField(labelWithString: title)
            label.toolTip = toolTip; control.toolTip = toolTip
            control.setAccessibilityLabel(title)
            control.setContentHuggingPriority(.defaultLow, for: .horizontal)
            var value = control
            if let browse {
                browse.setAccessibilityLabel("Browse \(title)")
                let row = NSStackView(views: [control, browse])
                row.spacing = 6; row.alignment = .firstBaseline
                value = row
            }
            let row = grid.addRow(with: [label, value])
            if control is NSTextField { row.cell(at: 1).xPlacement = .fill }
        }
        category("Script")
        property("Name", nameField)
        property("Enabled", enabledCheck)
        property("Command", commandField, browse: commandBrowse)
        property("Arguments", argumentsField)
        property("Execute on event", eventPopUp)
        property("Icon", iconPopUp)
        property("Icon or associated file path", iconFileField, browse: iconFileBrowse,
                 toolTip: "This can either be a path to an .ico file or to any other file in which case its \"associated icon\" is used.")
        category("Script behaviour")
        property("Ask confirmation", confirmationCheck)
        property("Is PowerShell script", powerShellCheck)
        property("Run in background", backgroundCheck)
        category("Script context")
        property("Show in RevisionGrid", revisionGridCheck)
        grid.column(at: 0).width = 200

        for part in [list, side, grid] as [NSView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            addSubview(part)
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: topAnchor), list.leadingAnchor.constraint(equalTo: leadingAnchor),
            list.trailingAnchor.constraint(equalTo: side.leadingAnchor, constant: -6),
            list.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            side.topAnchor.constraint(equalTo: topAnchor), side.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 10),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor), grid.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { scripts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let script = scripts[row]
        let id = tableColumn?.identifier.rawValue
        let label = NSTextField(labelWithString: id == "name" ? script.name : id == "event" ? script.onEvent.rawValue : "\(script.command) \(script.arguments)")
        label.lineBreakMode = .byTruncatingTail
        label.textColor = script.enabled ? .labelColor : .disabledControlTextColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        cell.textField = label
        cell.toolTip = "\(script.command) \(script.arguments)"
        let content = NSStackView(views: [label])
        content.spacing = 4
        if id == "name" {
            let icon = NSImageView()
            icon.image = script.menuImage
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            content.insertArrangedSubview(icon, at: 0)
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(selectCheckedRow(_:)))
            check.state = script.enabled ? .on : .off
            check.setAccessibilityLabel("Enabled")
            content.insertArrangedSubview(check, at: 0)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        loadSelection()
        if let selectedIndex { onSelection?(selectedIndex) }
    }

    private func select(_ row: Int) {
        if scripts.indices.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        loadSelection()
    }

    private func loadSelection() {
        let index = selectedIndex
        let script = index.map { scripts[$0] }
        deleteButton.isEnabled = index != nil
        upButton.isEnabled = (index ?? 0) > 0
        downButton.isEnabled = index.map { $0 < scripts.count - 1 } ?? false
        for control in [nameField, commandField, argumentsField, iconFileField, enabledCheck, confirmationCheck, powerShellCheck,
                        backgroundCheck, revisionGridCheck, eventPopUp, iconPopUp, commandBrowse, iconFileBrowse] as [NSControl] {
            control.isEnabled = script != nil
        }
        nameField.stringValue = script?.name ?? ""
        commandField.stringValue = script?.command ?? ""
        argumentsField.stringValue = script?.arguments ?? ""
        iconFileField.stringValue = script?.iconFilePath ?? ""
        enabledCheck.state = script?.enabled == true ? .on : .off
        confirmationCheck.state = script?.askConfirmation == true ? .on : .off
        powerShellCheck.state = script?.isPowerShell == true ? .on : .off
        backgroundCheck.state = script?.runInBackground == true ? .on : .off
        revisionGridCheck.state = script?.addToRevisionGridContextMenu == true ? .on : .off
        eventPopUp.selectItem(withTitle: (script?.onEvent ?? ScriptEvent.none).rawValue)
        let icon = script?.icon ?? Self.noIcon
        if iconPopUp.item(withTitle: icon) == nil { iconPopUp.addItem(withTitle: icon) }
        iconPopUp.selectItem(withTitle: icon)
        if icon != Self.noIcon, let item = iconPopUp.selectedItem { AppKitFactory.setMenuImage(icon, for: item) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items where item.image == nil && item.title != Self.noIcon { AppKitFactory.setMenuImage(item.title, for: item) }
    }

    func controlTextDidChange(_ notification: Notification) { controlChanged() }

    @objc private func controlChanged() {
        guard let index = selectedIndex else { return }
        scripts[index].name = nameField.stringValue
        scripts[index].command = commandField.stringValue
        scripts[index].arguments = argumentsField.stringValue
        scripts[index].iconFilePath = iconFileField.stringValue.isEmpty ? nil : iconFileField.stringValue
        scripts[index].enabled = enabledCheck.state == .on
        scripts[index].askConfirmation = confirmationCheck.state == .on
        scripts[index].isPowerShell = powerShellCheck.state == .on
        scripts[index].runInBackground = backgroundCheck.state == .on
        scripts[index].addToRevisionGridContextMenu = revisionGridCheck.state == .on
        scripts[index].onEvent = ScriptEvent.allCases[max(0, eventPopUp.indexOfSelectedItem)]
        scripts[index].icon = iconPopUp.titleOfSelectedItem.flatMap { $0 == Self.noIcon ? nil : $0 }
        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        onChange?(scripts)
    }

    private func rebind(selecting row: Int) {
        table.deselectAll(nil)
        table.reloadData()
        select(row)
        onChange?(scripts)
    }

    @objc private func selectCheckedRow(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard scripts.indices.contains(row) else { return }
        sender.state = scripts[row].enabled ? .on : .off
        select(row)
    }

    @objc private func add() {
        var script = ScriptDefinition()
        script.hotkeyCommandIdentifier = max(Self.minimumUserScriptID, scripts.map(\.hotkeyCommandIdentifier).max() ?? 0) + 1
        script.name = "<New Script>"
        script.enabled = true
        scripts.append(script)
        rebind(selecting: scripts.count - 1)
        window?.makeFirstResponder(nameField)
    }

    @objc private func deleteScript() {
        guard let index = selectedIndex else { return }
        scripts.remove(at: index)
        rebind(selecting: 0)
        if scripts.isEmpty { window?.makeFirstResponder(addButton) }
    }

    @objc private func moveScriptUp() { move(by: -1) }
    @objc private func moveScriptDown() { move(by: 1) }

    private func move(by offset: Int) {
        guard let index = selectedIndex, scripts.indices.contains(index + offset) else { return }
        scripts.swapAt(index, index + offset)
        rebind(selecting: index + offset)
    }

    @objc private func browseCommand() { browse(into: commandField) }
    @objc private func browseIconFile() { browse(into: iconFileField) }

    private func browse(into field: NSTextField) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        let current = field.stringValue
        if current.hasPrefix("/") { panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            field.stringValue = url.path
            self?.controlChanged()
        }
    }

    @objc private func showArgumentsHelp() {
        if argumentsHelp?.window?.isVisible != true { argumentsHelp = ScriptArgumentsHelpWindow(owner: window) }
        argumentsHelp?.showWindow(nil)
        argumentsHelp?.window?.makeKeyAndOrderFront(nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { argumentsHelp?.close() }
    }
}

@MainActor
extension ScriptDefinition {
    var menuImage: NSImage? {
        if let iconFilePath, FileManager.default.fileExists(atPath: iconFilePath) {
            let image = NSImage(contentsOfFile: iconFilePath) ?? NSWorkspace.shared.icon(forFile: iconFilePath)
            image.size = NSSize(width: 16, height: 16)
            return image
        }
        return icon.flatMap { AppKitFactory.resourceImage($0) }
    }
}

@MainActor
enum ScriptMessages {
    static func confirmation(_ script: ScriptDefinition) -> NSAlert {
        MutationDialogs.question("Script", "Do you want to execute script: '\(script.displayName)'?")
    }

    static func notStarted(_ script: ScriptDefinition) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = script.displayName
        alert.informativeText = "Script not started."
        return alert
    }

    static func failure(_ error: Error, script: ScriptDefinition) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Error"
        alert.informativeText = if case ScriptExecutionError.missingOption = error {
            "Script: '\(script.displayName)'\nA valid revision is required to substitute the argument options"
        } else {
            "Failed to execute script: '\(script.displayName)'\n\n\(error.localizedDescription)"
        }
        return alert
    }
}

enum ScriptArgumentsHelp {
    static let text = """
    Use {option} for normal replacement.
    Use {{option}} for quoted replacement.

    User inputs:
    {UserInput}
    {UserInput:a popup label}
    {UserInput:a popup label=a default value}
    {UserInput:a popup label=a default value using {sLocalBranch}}
    {UserFiles}

    Working directory:
    {WorkingDir}

    Repository:
    {RepoName}

    Selected commits:
    {sHashes}

    Selected revision:
    {sTag}
    {sBranch}
    {sLocalBranch}
    {sRemoteBranch}
    {sRemoteBranchName}   (without the remote's name)
    {sRemote}
    {sRemoteUrl}
    {sRemotePathFromUrl}
    {sHash}
    {sMessage}
    {sSubject}
    {sAuthor}
    {sCommitter}
    {sAuthorDate}
    {sCommitDate}

    Currently checked out revision:
    {HEAD}   (checked out branch name or checked out commit hash)
    {cTag}
    {cBranch}
    {cLocalBranch}
    {cRemoteBranch}
    {cRemoteBranchName}   (without the remote's name)
    {cHash}
    {cMessage}
    {cSubject}
    {cAuthor}
    {cCommitter}
    {cAuthorDate}
    {cCommitDate}
    {cDefaultRemote}
    {cDefaultRemoteUrl}
    {cDefaultRemotePathFromUrl}

    Diff selection:
    {SelectedRelativePaths}   (relative paths as they were in the selected commit)
    {LineNumber}
    {ColumnNumber}
    """
}

@MainActor
final class ScriptArgumentsHelpWindow: NSWindowController, NSWindowDelegate {
    let textView = NSTextView()
    private var ownerObserver: NSObjectProtocol?

    init(owner: NSWindow?) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 299, height: 439),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = "Arguments help"
        panel.isReleasedWhenClosed = false
        panel.worksWhenModal = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.standardWindowButton(.zoomButton)?.isEnabled = false
        super.init(window: panel)
        panel.delegate = self
        textView.isEditable = false
        textView.isRichText = false
        textView.font = AppSettingsStore.shared.applicationFont(size: 12)
        textView.string = ScriptArgumentsHelp.text
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("Scripts.ArgumentsHelp.Text")
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        panel.contentView = scroll
        panel.initialFirstResponder = textView
        if let owner {
            owner.addChildWindow(panel, ordered: .above)
            ownerObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: owner, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
        OwnedModalWindow.center(panel, over: owner)
    }

    required init?(coder: NSCoder) { nil }
    deinit { if let ownerObserver { NotificationCenter.default.removeObserver(ownerObserver) } }
    func windowWillClose(_ notification: Notification) {
        if let ownerObserver { NotificationCenter.default.removeObserver(ownerObserver); self.ownerObserver = nil }
    }
}
