import AppKit
import os
import GitCommands
import GitExtensionsCore
import Security

enum RepositoryHostCredentials {
    static let gitHubAccount = "github.com"
    static let hostService = "GitExtensionsMac.RepositoryHosts"
    static let buildServerService = "GitExtensionsMac.BuildServers"
    static func token(for account: String, service: String = hostService) throws -> String {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw PluginError.invalid("Unable to read the repository-host credential from Keychain (\(status)).")
        }
        return value
    }
    static func save(_ token: String?, for account: String, service: String = hostService) throws {
        let key: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let status: OSStatus
        if let token {
            let update = SecItemUpdate(key as CFDictionary, [kSecValueData: Data(token.utf8)] as CFDictionary)
            if update == errSecItemNotFound {
                var attributes = key
                attributes[kSecValueData] = Data(token.utf8)
                attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(attributes as CFDictionary, nil)
            } else { status = update }
        } else { status = SecItemDelete(key as CFDictionary) }
        guard status == errSecSuccess || (token == nil && status == errSecItemNotFound) else {
            throw PluginError.invalid("Unable to update the repository-host credential in Keychain (\(status)).")
        }
    }
    static var gitHubToken: String { (try? token(for: gitHubAccount)) ?? "" }
}

@MainActor
enum HostingMessages {
    static var present: (_ message: String, _ title: String, _ style: NSAlert.Style) -> Void = { message, title, style in
        let alert = NSAlert()
        alert.messageText = title.isEmpty ? message : title
        alert.informativeText = title.isEmpty ? "" : message
        alert.alertStyle = style
        alert.runModal()
    }
    static func error(_ message: String, _ title: String = "Error") { present(message, title, .critical) }
    static func warning(_ message: String, _ title: String) { present(message, title, .warning) }
    static func information(_ message: String, _ title: String) { present(message, title, .informational) }
}

@MainActor
final class GitHubAccountSettingsController: NSViewController {
    private let token = NSSecureTextField(string: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let generated: NSViewController?
    private let embeddedCredentials: Bool
    private let loadToken: () -> String
    private let saveToken: (String?) throws -> Void
    init(host: GitExtensionPluginHost?, settings: [GitExtensionPluginSetting], embeddedCredentials: Bool = false,
         loadToken: @escaping () -> String = { RepositoryHostCredentials.gitHubToken },
         saveToken: @escaping (String?) throws -> Void = { try RepositoryHostCredentials.save($0, for: RepositoryHostCredentials.gitHubAccount) }) {
        self.loadToken = loadToken; self.saveToken = saveToken
        self.embeddedCredentials = embeddedCredentials
        generated = embeddedCredentials ? nil : host.map { PluginSettingsViewController(settings: settings, host: $0) }
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 520))
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.addArrangedSubview(NSTextField(labelWithString: "Personal Access Token"))
        showStoredState(!loadToken().isEmpty)
        stack.addArrangedSubview(token)
        let actions = NSStackView()
        for (title, action) in [("Save token", #selector(save)), ("Remove token", #selector(remove))] {
            actions.addArrangedSubview(NSButton(title: title, target: self, action: action))
        }
        stack.addArrangedSubview(actions)
        for (title, action) in [("Generate a GitHub personal access token", #selector(generate)), ("Manage GitHub personal access token", #selector(manage))] {
            let link = NSButton(title: title, target: self, action: action)
            link.isBordered = false; link.contentTintColor = .linkColor
            stack.addArrangedSubview(link)
        }
        status.stringValue = "Tokens are stored in the macOS Keychain and take effect immediately; existing tokens are never displayed."
        stack.addArrangedSubview(status)
        if let generated {
            addChild(generated)
            stack.addArrangedSubview(generated.view)
            generated.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else if !embeddedCredentials {
            let close = NSButton(title: "Close", target: self, action: #selector(closeWindow)); close.keyEquivalent = "\r"
            stack.addArrangedSubview(close)
        }
        view.addSubview(stack); stack.translatesAutoresizingMaskIntoConstraints = false
        let inset: CGFloat = embeddedCredentials ? 0 : 16
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: inset), token.widthAnchor.constraint(equalTo: stack.widthAnchor), status.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        if embeddedCredentials { stack.bottomAnchor.constraint(equalTo: view.bottomAnchor).isActive = true }
    }
    private func showStoredState(_ isStored: Bool) {
        token.placeholderString = isStored ? "Stored in Keychain — enter a replacement" : "Not set"
    }
    @objc private func save() {
        guard !token.stringValue.isEmpty else { status.stringValue = "Enter a token to replace the existing credential."; return }
        do { try saveToken(token.stringValue); token.stringValue = ""; showStoredState(true); status.stringValue = "Token saved in Keychain." }
        catch { NSAlert(error: error).runModal() }
    }
    @objc private func remove() {
        let alert = NSAlert(); alert.messageText = "Remove the GitHub credential?"; alert.addButton(withTitle: "Cancel"); alert.addButton(withTitle: "Remove")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        removeStoredToken()
    }
    func removeStoredToken() {
        do { try saveToken(nil); showStoredState(false); status.stringValue = "Token removed." }
        catch { NSAlert(error: error).runModal() }
    }
    @objc private func closeWindow() { view.window?.close() }
    @objc private func generate() { NSWorkspace.shared.open(URL(string: "https://github.com/settings/tokens/new?description=Token%20for%20GitExtensions&scopes=repo,public_repo")!) }
    @objc private func manage() { NSWorkspace.shared.open(URL(string: "https://github.com/settings/tokens")!) }
}

@MainActor
final class GitHubRepositoryPlugin: NSObject, GitExtensionPlugin {
    override required init() { super.init() }
    let identifier = UUID(uuidString: "2EC3E1F0-EF37-413F-BEA5-B8FE1F9C505C")!
    let name = "GitHub"
    let pluginDescription = "GitHub"
    var icon: NSImage? { AppKitFactory.resourceImage("IconGitHub", accessibilityDescription: "GitHub") }
    static let helperEnabled = "IssueCommitMessageHelperEnabled"
    static let helperMaxCount = "IssueCommitMessageHelperMaxCount"
    static let noToken = "No GitHub personal access token (PAT) defined"
    static let noAssignedIssues = "No assigned GitHub issues found"
    static var tokenProvider: () -> String = { RepositoryHostCredentials.gitHubToken }
    static var token: String { tokenProvider() }
    var settings: [GitExtensionPluginSetting] {
        [.init(name: Self.helperEnabled, caption: "Enable commit message issue helper", defaultValue: "true", kind: .boolean),
         .init(name: Self.helperMaxCount, caption: "Maximum number of issues retrieved", defaultValue: "10",
               kind: .number(minimum: 0, maximum: Int(Int32.max)))]
    }
    var clientFactory: (String) -> RepositoryHostClient = { token in
        RepositoryHostClient(identity: HostedRepositoryIdentity.parse("https://github.com/api/api")!, token: token)
    }
    private var currentMessages: [String] = []
    private var observers: [UUID] = []
    private(set) var issueTask: Task<Void, Never>?

    func register(with host: GitExtensionPluginHost) throws {
        observers = [
            host.observe("PreCommit") { [weak self, weak host] _ in
                if let self, let host { self.preCommit(host) }
                return true
            },
            host.observe("PostCommit") { [weak self, weak host] _ in
                guard let self, let host else { return true }
                currentMessages.forEach(host.removeCommitTemplate)
                currentMessages.removeAll()
                return true
            }
        ]
    }
    func unregister(from host: GitExtensionPluginHost) {
        observers.forEach(host.removeObserver); observers = []
        issueTask?.cancel()
    }

    private func preCommit(_ host: GitExtensionPluginHost) {
        guard (try? host.setting(Self.helperEnabled))??.lowercased() != "false" else { return }
        let token = Self.token
        guard !token.isEmpty else {
            host.addCommitTemplate(Self.noToken, text: { "" }, icon: icon)
            return
        }
        let maximum = Int((try? host.setting(Self.helperMaxCount)) ?? nil ?? "") ?? 10
        let client = clientFactory(token)
        issueTask?.cancel()
        issueTask = Task { @MainActor [weak self, weak host] in
            guard let host else { return }
            let config = try? await host.runGit(arguments: ["config", "--get-regexp", #"^remote\..*\.url$"#], accessesRemote: false, mayChangeRepository: false)
            let remotes = String(decoding: config?.stdout ?? Data(), as: UTF8.self).split(separator: "\n").compactMap { line -> HostedRepositoryIdentity? in
                guard let space = line.firstIndex(of: " ") else { return nil }
                let identity = HostedRepositoryIdentity.parse(String(line[line.index(after: space)...]))
                return identity?.provider == .gitHub ? identity : nil
            }
            let hosted = Array(Set(remotes))
            guard !hosted.isEmpty, let issues = try? await client.assignedIssues(), !Task.isCancelled, let self else { return }
            if issues.allSatisfy({ $0.number == 0 }) {
                host.addCommitTemplate(Self.noAssignedIssues, text: { "" }, icon: icon)
                return
            }
            let recent = issues.filter { issue in
                issue.number != 0 && hosted.contains { $0.owner == issue.repository?.owner.login && $0.repository == issue.repository?.name }
            }.enumerated().sorted { ($1.element.updated_at, $0.offset) < ($0.element.updated_at, $1.offset) }.map(\.element).prefix(max(0, maximum))
            for issue in recent {
                let suffix = hosted.count > 1 ? " (\(issue.repository?.owner.login ?? "")/\(issue.repository?.name ?? ""))" : ""
                let key = "\(issue.number): \(issue.title)\(suffix)"
                currentMessages.append(key)
                let text = issue.commitTemplate
                host.addCommitTemplate(key, text: { text }, icon: icon)
            }
        }
    }

    func execute(in host: GitExtensionPluginHost) async throws -> Bool {
        if Self.token.isEmpty {
            await Self.presentSettings(host: host, settings: settings, owner: host.owner)
        } else {
            HostingMessages.error("You already have an personal access token. To get a new one, delete your old one in Plugins > Plugin Settings first.")
        }
        return false
    }
    func settingsController(in host: GitExtensionPluginHost) throws -> NSViewController? {
        GitHubAccountSettingsController(host: host, settings: settings)
    }

    static func presentSettings(host: GitExtensionPluginHost?, settings: [GitExtensionPluginSetting], owner: NSWindow?) async {
        let controller = GitHubAccountSettingsController(host: host, settings: settings)
        let window = FormWindow(contentViewController: controller)
        window.title = "Settings — GitHub"; window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .closable, .resizable]
        if let owner { window.setFrameOrigin(NSPoint(x: owner.frame.midX - window.frame.width / 2, y: owner.frame.midY - window.frame.height / 2)) }
        let closed = NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: window)
        window.makeKeyAndOrderFront(nil)
        for await _ in closed { break }
    }

    static func ensureConfigured(owner: NSWindow?, host: GitExtensionPluginHost? = nil) async -> Bool {
        if !token.isEmpty { return true }
        let plugin = GitHubRepositoryPlugin()
        await presentSettings(host: host, settings: plugin.settings, owner: owner)
        return !token.isEmpty
    }
}

@MainActor
struct GitHubHostingContext {
    let remotes: [HostedRemote]
    let currentRemote: String?
    let protocolRemoteURL: String?
    let source: (any RepositoryHostingDataSource)?
    let saveRemote: ((RepositoryRemoteSaveRequest) async throws -> Void)?
    let client: (HostedRepositoryIdentity) throws -> RepositoryHostClient
    var lockNotifier: () -> Void = {}
    var unlockNotifier: () -> Void = {}
    var changed: () -> Void = {}
    var repositoryURL: URL?
    var isBareRepository = false
    var fileCommand: ((FileStatusListCommand, NSWindow?) -> Void)?
}

private actor ProcessDialogResult<Value: Sendable> {
    var value: Value?
    func store(_ value: Value) { self.value = value }
}

@MainActor
enum HostingProcessDialog {
    typealias Operation = @Sendable (@escaping GitOutputHandler) async throws -> Bool
    static var run: (_ title: String, _ parent: NSWindow, _ operation: @escaping Operation) async -> Bool = { title, parent, operation in
        await present(title, parent: parent, useDialogSettings: true, size: NSSize(width: 700, height: 430), minimum: NSSize(width: 520, height: 300), operation: operation)
    }
    static var runConfigured: (_ title: String, _ parent: NSWindow, _ useDialogSettings: Bool, _ operation: @escaping Operation) async -> Bool = { title, parent, useDialogSettings, operation in
        await present(title, parent: parent, useDialogSettings: useDialogSettings, size: NSSize(width: 549, height: 327), minimum: NSSize(width: 500, height: 200), operation: operation)
    }
    fileprivate static func runGated(_ title: String, _ parent: NSWindow, useDialogSettings: Bool, gate: ProcessWindowGate, operation: @escaping Operation) async {
        _ = await present(title, parent: parent, useDialogSettings: useDialogSettings, size: NSSize(width: 549, height: 327), minimum: NSSize(width: 500, height: 200), gate: gate, operation: operation)
    }
    private static func present(_ title: String, parent: NSWindow, useDialogSettings: Bool, size: NSSize, minimum: NSSize, gate: ProcessWindowGate? = nil, operation: @escaping Operation) async -> Bool {
        let controller = HostingProcessViewController(useDialogSettings: useDialogSettings, gate: gate, operation: operation)
        let panel = FormPanel(contentViewController: controller)
        panel.title = title; panel.styleMask = [.titled, .closable, .resizable]
        panel.setContentSize(size); panel.minSize = minimum
        panel.delegate = controller
        return await withCheckedContinuation { continuation in
            controller.onClose = { succeeded in
                controller.onClose = nil
                gate?.onOpen = nil
                if panel.sheetParent != nil { parent.endSheet(panel) }
                continuation.resume(returning: succeeded)
            }
            if let gate { gate.onOpen = { parent.beginSheet(panel) } } else { parent.beginSheet(panel) }
            controller.start()
        }
    }
    static func readInWindow<Value: Sendable>(_ title: String, owner: NSWindow?, closesWhenFinished: Bool = false,
                                             succeeded: @escaping @Sendable (Value) -> Bool,
                                             operation: @escaping @Sendable (@escaping GitOutputHandler) async throws -> Value) async throws -> Value {
        let result = ProcessDialogResult<Value>()
        let controller = HostingProcessViewController(useDialogSettings: !closesWhenFinished, closesWhenFinished: closesWhenFinished) { output in
            let value = try await operation(output)
            await result.store(value)
            return succeeded(value)
        }
        let window = FormWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 700, height: 430))
        window.minSize = NSSize(width: 520, height: 300)
        window.delegate = controller
        OwnedModalWindow.center(window, over: owner)
        owner?.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                controller.onClose = { _ in
                    controller.onClose = nil
                    window.parent?.removeChildWindow(window)
                    window.close()
                    continuation.resume()
                }
                controller.start()
            }
        } onCancel: {
            Task { @MainActor in window.close() }
        }
        guard let value = await result.value else { throw CancellationError() }
        return value
    }
    static func read<Value: Sendable>(_ title: String, parent: NSWindow, useDialogSettings: Bool = true,
                                     succeeded: @escaping @Sendable (Value) -> Bool = { _ in true },
                                     operation: @escaping @Sendable (@escaping GitOutputHandler) async throws -> Value) async -> Value? {
        let result = ProcessDialogResult<Value>()
        _ = await runConfigured(title, parent, useDialogSettings) { output in
            let value = try await operation(output)
            await result.store(value)
            return succeeded(value)
        }
        return await result.value
    }

    static func command(_ command: GitCommand, title: String, source: any RepositoryHostingDataSource, parent: NSWindow) async -> Bool {
        await run(title, parent) { output in
            let result = try await source.runHostingCommand(command, output: output)
            guard result.succeeded else {
                throw GitError.commandFailed(arguments: result.arguments, status: result.exitStatus, stderr: "")
            }
            return true
        }
    }
}

private final class ProcessWindowGate: Sendable {
    private let opened = OSAllocatedUnfairLock(initialState: false)
    @MainActor var onOpen: (() -> Void)?
    var isOpen: Bool { opened.withLock { $0 } }

    @MainActor func open() {
        guard !isOpen else { return }
        opened.withLock { $0 = true }
        onOpen?()
        onOpen = nil
    }
}

struct ShownProcessError: LocalizedError {
    let underlying: Error
    var errorDescription: String? { underlying is CancellationError ? "Aborted" : underlying.localizedDescription }
}

@MainActor
enum MutationProcessDialog {
    static func perform<Value: Sendable>(
        source: Any, window: NSWindow, useDialogSettings: Bool = true,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await perform(source: source, window: window, useDialogSettings: useDialogSettings, beforeExecution: nil) { _ in try await operation() }
    }

    static func perform<Value: Sendable>(
        source: Any, window: NSWindow, useDialogSettings: Bool = true, showsEarlierCommands: Bool = false,
        beforeExecution: (@Sendable () async throws -> Void)?,
        operation: @escaping @Sendable (@escaping @Sendable () async throws -> Void) async throws -> Value
    ) async throws -> Value {
        let gate = ProcessWindowGate()
        let title = GitUICommands.commands(for: source as AnyObject)?.processTitle ?? "Process"
        let outcome = ProcessDialogResult<Result<Value, Error>>()
        await HostingProcessDialog.runGated(title, window, useDialogSettings: useDialogSettings, gate: gate) { output in
            if beforeExecution == nil { await gate.open() }
            do {
                let value = try await ProcessOutputHistory.presentedOutput.withValue({ event in
                    if showsEarlierCommands || gate.isOpen { output(event) }
                }) {
                    try await operation {
                        guard let beforeExecution else { return }
                        try await ProcessOutputHistory.presentedOutput.withValue(nil) { try await beforeExecution() }
                        await gate.open()
                    }
                }
                await outcome.store(.success(value))
                return succeeded(value)
            } catch {
                await outcome.store(.failure(error))
                if case GitError.commandFailed = error { return false }
                throw error
            }
        }
        switch await outcome.value {
        case .success(let value): return value
        case .failure(let error): throw gate.isOpen ? ShownProcessError(underlying: error) : error
        case nil: throw ShownProcessError(underlying: CancellationError())
        }
    }

    nonisolated private static func succeeded(_ value: Any) -> Bool {
        switch value {
        case let result as RepositoryMutationResult:
            if case .conflicts = result.outcome { return false }
            return true
        case let result as RepositoryWorktreeResult: return result.succeeded
        case let result as RepositoryResetResult:
            if case .completedWithSubmoduleUpdateFailure = result.outcome { return false }
            return true
        default: return true
        }
    }

    static func run(source: Any, window: NSWindow,
                    operation: @escaping @Sendable () async throws -> RepositoryMutationResult) async -> Result<RepositoryMutationResult, Error> {
        let title = GitUICommands.commands(for: source as AnyObject)?.processTitle ?? "Process"
        let outcome = ProcessDialogResult<Result<RepositoryMutationResult, Error>>()
        _ = await HostingProcessDialog.runConfigured(title, window, true) { output in
            do {
                let result = try await ProcessOutputHistory.presentedOutput.withValue(output) { try await operation() }
                await outcome.store(.success(result))
                if case .conflicts = result.outcome { return false }
                return true
            } catch {
                await outcome.store(.failure(error))
                if case GitError.commandFailed = error { return false }
                throw error
            }
        }
        return await outcome.value ?? .failure(CancellationError())
    }
}

@MainActor
private final class HostingProcessViewController: NSViewController, NSWindowDelegate {
    var onClose: ((Bool) -> Void)?
    private let operation: HostingProcessDialog.Operation
    private let useDialogSettings: Bool
    private let progress = NSProgressIndicator()
    private let status = NSTextField(labelWithString: "Running…")
    private let outputView = NSTextView()
    private lazy var output = ProcessOutputWriter(textView: outputView)
    private let keepOpen = NSButton(checkboxWithTitle: "Keep dialog open", target: nil, action: nil)
    private let abortButton = NSButton(title: "Abort", target: nil, action: nil)
    private let closeButton = NSButton(title: "OK", target: nil, action: nil)
    let processInput = ProcessInputController()
    private var task: Task<Void, Never>?
    private var succeeded = false
    private var didClose = false
    private let closesWhenFinished: Bool
    private let gate: ProcessWindowGate?
    init(useDialogSettings: Bool, closesWhenFinished: Bool = false, gate: ProcessWindowGate? = nil, operation: @escaping HostingProcessDialog.Operation) { self.gate = gate; self.useDialogSettings = useDialogSettings; self.closesWhenFinished = closesWhenFinished; self.operation = operation; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        let root = NSView()
        progress.style = .bar; progress.isIndeterminate = true; progress.controlSize = .small
        progress.widthAnchor.constraint(equalToConstant: 92).isActive = true
        status.font = AppSettingsStore.shared.applicationFont(size: 12, weight: .bold)
        outputView.isEditable = false; outputView.isVerticallyResizable = true; outputView.autoresizingMask = [.width, .height]
        outputView.font = AppSettingsStore.shared.fontPreferences.font(.monospace, fallback: .monospacedSystemFont(ofSize: 11, weight: .regular))
        let scroll = NSScrollView(); scroll.documentView = outputView; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.autohidesScrollers = true
        keepOpen.state = AppSettingsStore.shared.pullPreferences.closeProcessOnSuccess ? .off : .on
        keepOpen.isHidden = !useDialogSettings
        keepOpen.target = self; keepOpen.action = #selector(keepOpenChanged)
        abortButton.target = self; abortButton.action = #selector(abort)
        closeButton.target = self; closeButton.action = #selector(closeDialog); closeButton.keyEquivalent = "\r"; closeButton.isEnabled = false
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [progress, status])
        let footer = NSStackView(views: [processInput.toggle, keepOpen, spacer, closeButton, abortButton])
        let bottom = processInput.bottomStack(footer: footer)
        for item in [header, scroll, bottom] { item.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(item) }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 9), scroll.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -9),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        view = root
    }
    func start() {
        progress.startAnimation(nil)
        processInput.window = view.window
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let processInput = processInput
                let operation = operation
                succeeded = try await OutputHistoryRecording.perform {
                    try await processInput.perform {
                        try await operation { [weak self] event in
                            Task { @MainActor in
                                self?.processInput.observeOutput(event.text)
                                self?.append(event.text, error: false)
                            }
                        }
                    }
                }
                status.stringValue = succeeded ? "Completed successfully" : "Failed"
            } catch is CancellationError { status.stringValue = "Aborted"; append("\nAborted\n", error: true) }
            catch { status.stringValue = "Failed"; append("\n\(error.localizedDescription)\n", error: true) }
            processInput.finish()
            progress.stopAnimation(nil); progress.isHidden = true; abortButton.isEnabled = false; closeButton.isEnabled = true; task = nil
            view.window?.makeFirstResponder(closeButton)
            if closesWhenFinished || gate?.isOpen == false || (succeeded && useDialogSettings && keepOpen.state == .off) { finish() }
        }
    }
    private func append(_ text: String, error: Bool) { output.write(text, color: error ? .systemRed : .textColor) }
    @objc private func keepOpenChanged() {
        var preferences = AppSettingsStore.shared.pullPreferences
        preferences.closeProcessOnSuccess = keepOpen.state == .off
        AppSettingsStore.shared.savePullPreferences(preferences)
        if keepOpen.state == .off, succeeded, task == nil { finish() }
    }
    @objc private func abort() { status.stringValue = "Aborting…"; task?.cancel() }
    @objc private func closeDialog() { finish() }
    override func cancelOperation(_ sender: Any?) { task != nil ? abort() : finish() }
    func windowWillClose(_ notification: Notification) { task?.cancel(); finish() }
    private func finish() { guard !didClose else { return }; didClose = true; processInput.finish(); onClose?(succeeded) }
}

private func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
private func scrolled(_ view: NSView) -> NSScrollView {
    let scroll = NSScrollView(); scroll.documentView = view; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.borderType = .bezelBorder; return scroll
}
private func textView() -> NSTextView {
    let view = NSTextView(); view.isRichText = false; view.isVerticallyResizable = true; view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]; view.textContainer?.widthTracksTextView = true; return view
}
private func configure(_ table: NSTableView, _ columns: [(String, String, CGFloat)], owner: NSTableViewDataSource & NSTableViewDelegate) {
    for (id, title, width) in columns {
        let column = NSTableColumn(identifier: .init(id)); column.title = title; column.width = width; table.addTableColumn(column)
    }
    table.dataSource = owner; table.delegate = owner; table.usesAlternatingRowBackgroundColors = true
}
private func place(_ views: [NSView], in root: NSView, _ constraints: () -> [NSLayoutConstraint]) {
    for view in views { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
    NSLayoutConstraint.activate(constraints())
}
private func trailingRow(_ views: [NSView]) -> NSStackView {
    let filler = NSView(); filler.setContentHuggingPriority(.init(1), for: .horizontal)
    let row = NSStackView(views: [filler] + views); row.setContentHuggingPriority(.required, for: .vertical); return row
}
private func constrain(_ root: NSView, in window: NSWindow, inset: CGFloat = 12) {
    window.contentView!.addSubview(root); root.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: inset),
        root.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -inset),
        root.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: inset),
        root.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -inset)])
}

@MainActor
final class PullRequestsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let context: GitHubHostingContext
    private let choose = NSPopUpButton()
    private let list = NSTableView()
    private let files = ChangedFilesViewController(mode: .diff)
    private let diff = DiffContentViewController()
    private let tabs = NSTabView()
    private let discussion = NSTextView()
    private let comment = textView()
    private let fetchButton = NSButton(title: "Fetch to pr/ branch", target: nil, action: nil)
    private let addAndFetchButton = NSButton(title: "Add remote and fetch", target: nil, action: nil)
    private let closeButton = NSButton(title: "Close pull request", target: nil, action: nil)
    private let refreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private let postButton = NSButton(title: "Post comment", target: nil, action: nil)
    private var repositories: [Int: HostedRepositoryDetails] = [:]
    private var pullRequests: [HostedPullRequest] = []
    private var loading = false
    private var isFirstLoad = true
    private var cloneHTTPS = false
    private var current: HostedPullRequest?
    private var patch: PatchPreview?
    private var listTask: Task<Void, Never>?
    private var detailTasks: [Task<Void, Never>] = []
    private(set) var busy = false { didSet { updateButtons() } }

    init(context: GitHubHostingContext) {
        self.context = context
        let window = FormWindow(contentRect: NSRect(x: 0, y: 0, width: 754, height: 511),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "View Pull Requests"; window.minSize = NSSize(width: 640, height: 420); window.isReleasedWhenClosed = false
        super.init(window: window); window.delegate = self; window.setFrameAutosaveName("RepositoryHosting.PullRequests")
        configure(list, [("id", "#", 44), ("heading", "Heading", 340), ("by", "By", 110), ("created", "Created", 150),
                         ("branch", "Will be fetched to branch", 190)], owner: self)
        list.columnAutoresizingStyle = .noColumnAutoresizing
        files.supportsFindInCommitFilesGitGrep = false
        files.canAutoRefresh = false
        files.repositoryURL = context.repositoryURL
        files.isBareRepository = context.isBareRepository
        files.canShowInFileTree = false; files.canFilterInGrid = false
        if let perform = context.fileCommand {
            files.canFileHistory = true
            files.blameOpensHistory = true
            files.onCommand = { [weak self] in perform($0, self?.window) }
            files.onDoubleClick = { [weak self] item in
                perform(FileStatusListCommand(identifier: "file.history", items: [item], folder: nil, tool: nil, focused: item, remembered: nil), self?.window)
            }
        }
        files.onSelectionChanged = { [weak self] items, _ in self?.showSelectedFile(items.first) }
        diff.onScrollBoundary = { [weak self] forward in
            guard let self, files.selectAdjacentVisibleFile(forward: forward), !forward else { return }
            diff.scrollToBottom()
        }
        choose.target = self; choose.action = #selector(selectedOwnerChanged)
        let top = NSStackView(views: [label("Choose repository:"), choose])
        list.target = self; list.doubleAction = nil
        for (button, action) in [(fetchButton, #selector(fetchToBranch)), (addAndFetchButton, #selector(addRemoteAndFetch)),
                                 (closeButton, #selector(closePullRequest)), (refreshButton, #selector(refreshDiscussion)), (postButton, #selector(postComment))] {
            button.target = self; button.action = action
        }
        let buttons = [fetchButton, addAndFetchButton, closeButton]
        let actions = NSStackView(views: buttons)
        actions.orientation = .vertical; actions.alignment = .width; actions.spacing = 6
        let buttonWidth = AppKitFactory.buttonColumnWidth(minimum: 155, buttons)
        for button in buttons { button.widthAnchor.constraint(equalToConstant: buttonWidth).isActive = true }
        choose.widthAnchor.constraint(greaterThanOrEqualToConstant: 258).isActive = true
        let listScroll = scrolled(list); listScroll.hasHorizontalScroller = true
        let upperPane = NSView()
        place([top, listScroll, actions], in: upperPane) {[
            top.topAnchor.constraint(equalTo: upperPane.topAnchor), top.leadingAnchor.constraint(equalTo: upperPane.leadingAnchor),
            listScroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6), listScroll.leadingAnchor.constraint(equalTo: upperPane.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -8),
            listScroll.bottomAnchor.constraint(equalTo: upperPane.bottomAnchor, constant: -4),
            actions.topAnchor.constraint(equalTo: listScroll.topAnchor), actions.trailingAnchor.constraint(equalTo: upperPane.trailingAnchor),
            actions.bottomAnchor.constraint(lessThanOrEqualTo: upperPane.bottomAnchor, constant: -4)
        ]}

        let fileSplit = NSSplitView(); fileSplit.isVertical = false; fileSplit.dividerStyle = .thin
        fileSplit.addArrangedSubview(files.view); fileSplit.addArrangedSubview(diff.view)
        diff.supportedFileCommands = []
        let diffs = NSTabViewItem(identifier: "diffs"); diffs.label = "Diffs"; diffs.view = fileSplit
        discussion.isEditable = false; discussion.isVerticallyResizable = true; discussion.autoresizingMask = [.width]
        discussion.textContainer?.widthTracksTextView = true
        let commentScroll = scrolled(comment)
        commentScroll.heightAnchor.constraint(equalToConstant: 76).isActive = true
        let commentButtons = trailingRow([postButton, refreshButton])
        let discussionScroll = scrolled(discussion)
        let comments = NSView()
        place([discussionScroll, commentScroll, commentButtons], in: comments) {[
            discussionScroll.topAnchor.constraint(equalTo: comments.topAnchor, constant: 4),
            commentScroll.topAnchor.constraint(equalTo: discussionScroll.bottomAnchor, constant: 6),
            commentButtons.topAnchor.constraint(equalTo: commentScroll.bottomAnchor, constant: 6),
            commentButtons.bottomAnchor.constraint(equalTo: comments.bottomAnchor, constant: -4)
        ] + [discussionScroll, commentScroll, commentButtons].flatMap {
            [$0.leadingAnchor.constraint(equalTo: comments.leadingAnchor, constant: 4), $0.trailingAnchor.constraint(equalTo: comments.trailingAnchor, constant: -4)]
        }}
        let commentsItem = NSTabViewItem(identifier: "comments"); commentsItem.label = "Comments"; commentsItem.view = comments
        tabs.addTabViewItem(diffs); tabs.addTabViewItem(commentsItem)

        let split = NSSplitView(); split.isVertical = false; split.dividerStyle = .thin
        split.addArrangedSubview(upperPane); split.addArrangedSubview(tabs)
        constrain(split, in: window)
        window.layoutIfNeeded()
        split.setPosition(146, ofDividerAt: 0)
        window.layoutIfNeeded()
        fileSplit.setPosition(116, ofDividerAt: 0)
        updateButtons()
        load()
    }
    required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) { listTask?.cancel(); detailTasks.forEach { $0.cancel() } }
    func windowDidResize(_ notification: Notification) { fitHeadingColumn() }

    private func fitColumns() {
        AppKitFactory.autosizeColumns(list, ["id", "heading", "by", "created", "branch"], includeHeader: true)
        let content = list.tableColumns.first { $0.identifier.rawValue == "heading" }?.width ?? 0
        fitHeadingColumn(minimum: content)
    }
    private func fitHeadingColumn(minimum: CGFloat = 80) {
        guard let scroll = list.enclosingScrollView, let heading = list.tableColumns.first(where: { $0.identifier.rawValue == "heading" }) else { return }
        window?.layoutIfNeeded()
        let others = list.rect(ofColumn: list.numberOfColumns - 1).maxX - heading.width
        heading.width = max(minimum, floor(scroll.contentView.bounds.width - others))
    }

    private var selectedRemoteIndex: Int? { context.remotes.indices.contains(choose.indexOfSelectedItem) ? choose.indexOfSelectedItem : nil }
    private func client(_ index: Int) throws -> RepositoryHostClient { try context.client(context.remotes[index].identity) }

    private func load() {
        busy = true
        listTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for (index, remote) in context.remotes.enumerated() {
                do { repositories[index] = try await client(index).repository() }
                catch is CancellationError { return }
                catch { HostingMessages.error(String(format: "%@\n\nRemote: %@", error.localizedDescription, remote.displayData), "Remote ignored") }
            }
            choose.removeAllItems()
            choose.addItems(withTitles: context.remotes.map(\.displayData))
            cloneHTTPS = HostedRemote.isHTTP(context.protocolRemoteURL ?? "")
            if let index = context.remotes.firstIndex(where: { $0.name.caseInsensitiveCompare(self.context.currentRemote ?? "") == .orderedSame }) {
                choose.selectItem(at: index)
            } else if !context.remotes.isEmpty { choose.selectItem(at: 0) }
            busy = false
            selectedOwnerChanged()
        }
    }

    @objc private func selectedOwnerChanged() {
        pullRequests = []; list.reloadData()
        guard let index = selectedRemoteIndex else { return }
        listTask?.cancel()
        busy = true
        listTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if repositories[index] == nil {
                do { repositories[index] = try await client(index).repository() }
                catch is CancellationError { return }
                catch { busy = false; if isFirstLoad { selectNext() }; return }
            }
            choose.isEnabled = false
            resetAndShowLoading()
            do {
                let result = try await client(index).pullRequests()
                try Task.checkCancellation()
                choose.isEnabled = true
                setPullRequests(result)
            } catch is CancellationError { return }
            catch {
                choose.isEnabled = true; loading = false; list.reloadData()
                HostingMessages.error("Failed to fetch pull data!\n" + error.localizedDescription)
            }
            busy = false
        }
    }

    private func selectNext() {
        let next = choose.indexOfSelectedItem + 1
        guard context.remotes.indices.contains(next) else { isFirstLoad = false; loading = false; list.reloadData(); return }
        choose.selectItem(at: next)
        selectedOwnerChanged()
    }

    private func resetAndShowLoading() {
        discussion.string = ""; diff.view.isHidden = true; patch = nil; clearFiles()
        list.deselectAll(nil)
        current = nil; loading = true; list.reloadData(); updateButtons()
    }

    private func setPullRequests(_ result: [HostedPullRequest]) {
        if isFirstLoad {
            if result.isEmpty, !context.remotes.isEmpty, context.remotes.indices.contains(choose.indexOfSelectedItem + 1) {
                selectNext(); return
            }
            isFirstLoad = false
        }
        loading = false
        pullRequests = result
        list.reloadData()
        fitColumns()
        if !pullRequests.isEmpty { list.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    private func clearFiles() { files.apply(groups: [], revisions: []) }

    func numberOfRows(in tableView: NSTableView) -> Int { loading ? 1 : pullRequests.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let column = tableColumn?.identifier.rawValue
        if loading { return TableLabel(labelWithString: column == "heading" ? " : LOADING : " : "") }
        let entry = pullRequests[row]
        let text: String
        switch column {
        case "id": text = String(entry.number)
        case "by": text = entry.user.login
        case "created": text = DateFormatter.localizedString(from: entry.created_at, dateStyle: .short, timeStyle: .medium)
        case "branch": text = entry.fetchBranch
        default: text = entry.title
        }
        let field = TableLabel(labelWithString: text); field.lineBreakMode = .byTruncatingTail; return field
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        let previous = current
        guard !loading, pullRequests.indices.contains(list.selectedRow), list.numberOfSelectedRows == 1 else {
            current = nil; discussion.string = ""; diff.view.isHidden = true; updateButtons(); return
        }
        current = pullRequests[list.selectedRow]
        updateButtons()
        guard previous?.number != current?.number else { return }
        discussion.string = ""; patch = nil; clearFiles(); diff.view.isHidden = true
        loadDiff(); loadDiscussion()
    }
    private func updateButtons() {
        let enabled = current != nil && !busy
        [fetchButton, addAndFetchButton, closeButton, refreshButton, postButton].forEach { $0.isEnabled = enabled }
    }

    private func loadDiff() {
        guard let pullRequest = current, let index = selectedRemoteIndex else { return }
        detailTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await client(index).pullRequestDiff(pullRequest.number)
                guard current?.number == pullRequest.number else { return }
                guard let parsed = try? PatchPreviewParser.parse(data), !(parsed.files.isEmpty && !data.isEmpty) else {
                    HostingMessages.error("Error: Unable to understand patch"); return
                }
                patch = parsed
                let base = pullRequest.base.objectID, head = RevisionID.object(pullRequest.head.objectID)
                let changed = parsed.files.map { ChangedFile(id: $0.id, path: $0.path, oldPath: nil, changeType: .modified, additions: 0, deletions: 0) }
                files.apply(groups: [FileStatusGroup(first: .object(base), second: head, summary: FileStatusDiffCalculator.diffWithParent + base.shortString, files: changed)],
                            revisions: [head])
            } catch is CancellationError { }
            catch { HostingMessages.error("Failed to load diff data!\n" + error.localizedDescription) }
        })
    }
    private func showSelectedFile(_ item: FileStatusListItem?) {
        guard let patch, let item, let file = patch.files.first(where: { $0.id == item.file.id }) else { return }
        diff.view.isHidden = false
        diff.apply(file: file, diff: patch.diffs[file.id])
    }

    static func discussionText(_ entries: [HostedDiscussionEntry]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let size = NSFont.systemFontSize
        for entry in entries {
            let table = NSTextTable(); table.numberOfColumns = 2; table.collapsesBorders = true
            table.setContentWidth(100, type: .percentageValueType)
            func cell(_ text: NSAttributedString, column: Int, width: CGFloat, alignment: NSTextAlignment) {
                let block = NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setContentWidth(width, type: .percentageValueType)
                block.backgroundColor = .quaternaryLabelColor
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(.labelColor, for: .maxY)
                let style = NSMutableParagraphStyle(); style.textBlocks = [block]; style.alignment = alignment
                let content = NSMutableAttributedString(attributedString: text)
                content.append(NSAttributedString(string: "\n"))
                content.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: content.length))
                result.append(content)
            }
            let heading = NSMutableAttributedString(string: entry.author, attributes: [
                .font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: entry.commit == nil ? NSColor.systemBlue : NSColor.systemRed])
            if let commit = entry.commit {
                heading.append(NSAttributedString(string: "\nCommit:  " + commit, attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.labelColor]))
            }
            let created = DateFormatter.localizedString(from: entry.created, dateStyle: .short, timeStyle: .medium)
            cell(heading, column: 0, width: 70, alignment: .left)
            cell(NSAttributedString(string: created, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor]),
                 column: 1, width: 30, alignment: .right)
            result.append(NSAttributedString(string: entry.body + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor]))
        }
        return result
    }
    private func loadDiscussion() {
        guard let pullRequest = current, let index = selectedRemoteIndex else { return }
        detailTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entries = try await client(index).discussion(pullRequest)
                guard current?.number == pullRequest.number else { return }
                discussion.textStorage?.setAttributedString(Self.discussionText(entries))
                discussion.scrollToEndOfDocument(nil)
            } catch is CancellationError { }
            catch {
                HostingMessages.error("Could not load discussion!\n" + error.localizedDescription)
                discussion.string = ""
            }
        })
    }
    @objc private func refreshDiscussion() { loadDiscussion() }
    @objc private func postComment() {
        let text = comment.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pullRequest = current, let index = selectedRemoteIndex, !text.isEmpty else { return }
        detailTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do { _ = try await client(index).postComment(pullRequest.number, body: text); comment.string = ""; loadDiscussion() }
            catch is CancellationError { }
            catch { HostingMessages.error("Failed to post discussion item!\n" + error.localizedDescription) }
        })
    }

    @objc private func closePullRequest() {
        guard let pullRequest = current, let index = selectedRemoteIndex else { return }
        detailTasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do { _ = try await client(index).closePullRequest(pullRequest.number); selectedOwnerChanged() }
            catch is CancellationError { }
            catch { HostingMessages.error("Failed to close pull request!\n" + error.localizedDescription) }
        })
    }

    @objc private func fetchToBranch() {
        guard let pullRequest = current, let window, let source = context.source else { return }
        guard let head = pullRequest.head.repo else { HostingMessages.error("The pull request's source repository is no longer available."); return }
        let command = RepositoryHostingCommands.fetchPullRequest(url: head.cloneURL(https: cloneHTTPS), headRef: pullRequest.head.ref, localBranch: pullRequest.fetchBranch)
        busy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { busy = false }
            guard await HostingProcessDialog.command(command, title: "Fetch", source: source, parent: window) else { return }
            context.changed()
            close()
        }
    }

    @objc private func addRemoteAndFetch() {
        guard let pullRequest = current, let window, let source = context.source else { return }
        guard let head = pullRequest.head.repo else { HostingMessages.error("The pull request's source repository is no longer available."); return }
        let remoteName = pullRequest.user.login, remoteURL = head.cloneURL(https: cloneHTTPS), remoteRef = pullRequest.head.ref
        busy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            context.lockNotifier()
            defer { context.unlockNotifier(); busy = false }
            if let existing = context.remotes.firstIndex(where: { $0.name == remoteName }) {
                let details: HostedRepositoryDetails
                do {
                    if let cached = repositories[existing] { details = cached }
                    else { details = try await client(existing).repository(); repositories[existing] = details }
                } catch { HostingMessages.error(error.localizedDescription); return }
                if details.cloneURL(https: cloneHTTPS) != remoteURL {
                    HostingMessages.error(String(format: "ERROR: Remote with name %@ already exists but it points to a different repository!\nDetails: Is %@ expected %@",
                                                 remoteName, details.cloneURL(https: cloneHTTPS), remoteURL))
                    return
                }
            } else {
                do {
                    guard let saveRemote = context.saveRemote else { throw RepositoryHostError.unsupported }
                    try await saveRemote(.init(originalName: nil, name: remoteName, fetchURL: remoteURL, pushURL: nil,
                                                       puttyKeyFile: nil, color: nil, prefix: nil))
                } catch {
                    HostingMessages.error(error.localizedDescription, String(format: "Could not add remote with name %@ and URL %@", remoteName, remoteURL))
                    return
                }
                context.changed()
            }
            guard await HostingProcessDialog.command(RepositoryHostingCommands.fetchRemoteBranch(remote: remoteName, ref: remoteRef),
                                                     title: "Fetch", source: source, parent: window) else { return }
            context.changed()
            if await HostingProcessDialog.command(RepositoryHostingCommands.checkout(remote: remoteName, ref: remoteRef),
                                                  title: "Checkout", source: source, parent: window) {
                context.changed()
            }
            close()
        }
    }
}

@MainActor
final class CreateHostedPullRequestWindowController: NSWindowController, NSWindowDelegate, NSComboBoxDelegate {
    private let context: GitHubHostingContext
    private let chooseRemote: String?
    private let targetRepository = NSPopUpButton()
    private let yourBranch = NSComboBox()
    private let targetBranch = NSComboBox()
    private let titleField = NSTextField(string: "")
    private let body = textView()
    private let createButton = NSButton(title: "Create", target: nil, action: nil)
    private var foreign: [HostedRemote] = []
    private var mine: HostedRemote?
    private var login = ""
    private var previousTitle = ""
    private var ignoreRemoteSelection = true
    private var tasks: [Task<Void, Never>] = []
    private var subjectTask: Task<Void, Never>?

    init(context: GitHubHostingContext, chooseRemote: String? = nil) {
        self.context = context; self.chooseRemote = chooseRemote
        let window = FormWindow(contentRect: NSRect(x: 0, y: 0, width: 546, height: 323),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Create Pull Request"; window.minSize = NSSize(width: 546, height: 345); window.isReleasedWhenClosed = false
        super.init(window: window); window.delegate = self; window.setFrameAutosaveName("RepositoryHosting.CreatePullRequest")
        targetRepository.identifier = .init("pullRequest.targetRepository")
        yourBranch.identifier = .init("pullRequest.sourceBranch")
        targetBranch.identifier = .init("pullRequest.targetBranch")
        titleField.identifier = .init("pullRequest.title")
        body.identifier = .init("pullRequest.body")
        let grid = NSGridView(views: [[label("Target repository:"), targetRepository], [label("Your branch:"), yourBranch], [label("Target branch:"), targetBranch]])
        grid.rowAlignment = .firstBaseline; grid.rowSpacing = 5
        grid.column(at: 0).xPlacement = .leading; grid.column(at: 1).xPlacement = .fill
        for control in [targetRepository, yourBranch, targetBranch] { control.setContentHuggingPriority(.init(1), for: .horizontal) }
        grid.setContentHuggingPriority(.required, for: .vertical)
        let data = NSView()
        let titleLabel = label("Title:"), bodyLabel = label("Body:"), bodyScroll = scrolled(body)
        place([titleLabel, titleField, bodyLabel, bodyScroll], in: data) {[
            titleField.topAnchor.constraint(equalTo: data.topAnchor), titleField.leadingAnchor.constraint(equalTo: data.leadingAnchor, constant: 46),
            titleField.trailingAnchor.constraint(equalTo: data.trailingAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: data.leadingAnchor), titleLabel.centerYAnchor.constraint(equalTo: titleField.centerYAnchor),
            bodyScroll.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 6), bodyScroll.leadingAnchor.constraint(equalTo: titleField.leadingAnchor),
            bodyScroll.trailingAnchor.constraint(equalTo: data.trailingAnchor), bodyScroll.bottomAnchor.constraint(equalTo: data.bottomAnchor),
            bodyScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            bodyLabel.leadingAnchor.constraint(equalTo: data.leadingAnchor), bodyLabel.topAnchor.constraint(equalTo: bodyScroll.topAnchor, constant: 3)
        ]}
        let group = AppKitFactory.titledBox("Pull request data", data)
        createButton.target = self; createButton.action = #selector(create); createButton.keyEquivalent = "\r"; createButton.isEnabled = false
        createButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true
        let root = NSView()
        place([grid, group, createButton], in: root) {[
            grid.topAnchor.constraint(equalTo: root.topAnchor), grid.leadingAnchor.constraint(equalTo: root.leadingAnchor), grid.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            group.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 8), group.leadingAnchor.constraint(equalTo: root.leadingAnchor), group.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            createButton.topAnchor.constraint(equalTo: group.bottomAnchor, constant: 8), createButton.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            createButton.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ]}
        constrain(root, in: window)
        targetRepository.target = self; targetRepository.action = #selector(targetChanged)
        yourBranch.delegate = self; targetBranch.delegate = self
        yourBranch.stringValue = "Loading..."
        tasks.append(Task { @MainActor [weak self] in self?.load() })
    }
    required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) { tasks.forEach { $0.cancel() }; subjectTask?.cancel() }

    private func load() {
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let first = context.remotes.first { login = try await context.client(first.identity).currentUser() }
            } catch is CancellationError { return }
            catch { login = "" }
            foreign = context.remotes.filter { $0.identity.owner != self.login }
            mine = context.remotes.first { $0.identity.owner == self.login }
            guard !foreign.isEmpty else {
                HostingMessages.error("Failed to create pull request.\nPlease clone GitHub repository before pull request.", "")
                close(); return
            }
            targetRepository.addItems(withTitles: foreign.map(\.displayData))
            if let chooseRemote { if let index = foreign.firstIndex(where: { $0.name == chooseRemote }) { targetRepository.selectItem(at: index) } }
            else { targetRepository.selectItem(at: 0) }
            ignoreRemoteSelection = false
            targetChanged()
            yourBranch.removeAllItems()
            if let mine { populate(yourBranch, from: mine) } else { yourBranch.stringValue = "" }
            if let template = try? await context.source?.pullRequestTemplate(), !template.isEmpty { body.string = template }
        })
    }

    @objc private func targetChanged() {
        guard !ignoreRemoteSelection, foreign.indices.contains(targetRepository.indexOfSelectedItem) else { return }
        targetBranch.removeAllItems(); targetBranch.stringValue = "Loading..."
        populate(targetBranch, from: foreign[targetRepository.indexOfSelectedItem])
    }

    private func populate(_ combo: NSComboBox, from remote: HostedRemote) {
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let client = try context.client(remote.identity)
                let branches = try await client.branches()
                let defaultBranch = try await client.repository().default_branch
                try Task.checkCancellation()
                combo.removeAllItems()
                combo.addItems(withObjectValues: branches.map(\.name))
                if !branches.isEmpty {
                    combo.selectItem(at: branches.lastIndex(where: { $0.name == defaultBranch }) ?? 0)
                    combo.stringValue = branches[combo.indexOfSelectedItem].name
                    branchChanged()
                }
                createButton.isEnabled = true
            } catch is CancellationError { }
            catch {
                HostingMessages.error(String(format: "%@\n\nRemote: %@", error.localizedDescription, remote.displayData), "Fail to load target branches")
            }
        })
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let combo = notification.object as? NSComboBox, combo.indexOfSelectedItem >= 0 else { return }
        combo.stringValue = combo.itemObjectValue(at: combo.indexOfSelectedItem) as? String ?? ""
        branchChanged()
    }

    private func branchChanged() {
        guard titleField.stringValue == previousTitle, let mine,
              !yourBranch.stringValue.trimmingCharacters(in: .whitespaces).isEmpty, yourBranch.stringValue != "Loading..." else { return }
        let branch = yourBranch.stringValue
        subjectTask?.cancel()
        subjectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let subject = (try? await context.source?.pullRequestSubject(remote: mine.name, branch: branch)) ?? ""
            guard !Task.isCancelled, titleField.stringValue == previousTitle else { return }
            titleField.stringValue = subject; previousTitle = subject
        }
    }

    @objc private func create() {
        guard foreign.indices.contains(targetRepository.indexOfSelectedItem) else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { HostingMessages.error("You must specify a title."); return }
        let target = foreign[targetRepository.indexOfSelectedItem]
        let head = login + ":" + yourBranch.stringValue, base = targetBranch.stringValue
        let description = body.string.trimmingCharacters(in: .whitespacesAndNewlines)
        createButton.isEnabled = false
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await context.client(target.identity).createPullRequest(head: head, base: base, title: title, body: description)
                HostingMessages.information("Done", "Pull request")
                close()
            } catch is CancellationError { }
            catch {
                createButton.isEnabled = true
                HostingMessages.error("Failed to create pull request.\n" + error.localizedDescription)
            }
        })
    }
}

@MainActor
final class ForkAndCloneWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTabViewDelegate, NSTextFieldDelegate, NSComboBoxDelegate {
    struct Environment {
        let creator: any RepositoryCreating
        let addRemote: (URL, String, String) async throws -> Void
        let opened: (URL) -> Void
        var client: @MainActor () throws -> RepositoryHostClient = {
            RepositoryHostClient(identity: HostedRepositoryIdentity.parse("https://github.com/api/api")!, token: GitHubRepositoryPlugin.token)
        }
        var initialDestination: String = ""
    }
    private enum CloneProtocol: String, CaseIterable { case ssh = "Ssh", https = "Https" }
    private let environment: Environment
    private let tabs = NSTabView()
    private let myRepositoriesTable = NSTableView()
    private let searchTable = NSTableView()
    private let helpText = NSTextField(wrappingLabelWithString: "If you want to fork a repository owned by somebody else, go to the Search for repositories tab.")
    private let search = NSTextField(string: "")
    private let searchButton = NSButton(title: "Search", target: nil, action: nil)
    private let userButton = NSButton(title: "Get from user", target: nil, action: nil)
    private let forkButton = NSButton(title: "Fork!", target: nil, action: nil)
    private let descriptionText = NSTextField(wrappingLabelWithString: "")
    private let destination = NSTextField(string: "")
    private let createDirectory = NSTextField(string: "")
    private let depth = NSTextField(string: "0")
    private let depthStepper = NSStepper()
    private let protocolChoice = NSPopUpButton()
    private let protocolLabel = label("Protocol:")
    private let upstreamRemote = NSComboBox()
    private let cloneInfo = NSTextField(wrappingLabelWithString: "")
    private let cloneButton = NSButton(title: "Clone", target: nil, action: nil)
    private var myRepositories: [HostedRepositoryDetails] = []
    private var searchResults: [HostedRepositoryDetails] = []
    private var myLoading = false, searching = false
    private var parentOwners: [String: String?] = [:]
    private var parentURLs: [String: (https: String, ssh: String)] = [:]
    private var tasks: [Task<Void, Never>] = []

    init(environment: Environment, hostName: String = "GitHub") {
        self.environment = environment
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 744, height: 552),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "\(hostName): Remote repository fork and clone"; window.minSize = NSSize(width: 640, height: 520); window.isReleasedWhenClosed = false
        super.init(window: window); window.delegate = self; window.setFrameAutosaveName("RepositoryHosting.ForkClone")
        configure(myRepositoriesTable, [("name", "Name", 180), ("fork", "Is fork", 55), ("forks", "# Forks", 60), ("private", "Private", 60)], owner: self)
        configure(searchTable, [("name", "Name", 150), ("owner", "Owner", 100), ("fork", "Is fork", 55), ("forks", "# Forks", 60)], owner: self)
        for table in [myRepositoriesTable, searchTable] { table.columnAutoresizingStyle = .noColumnAutoresizing }
        let myPage = NSView(), myScroll = scrolled(myRepositoriesTable)
        helpText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        place([myScroll, helpText], in: myPage) {[
            myScroll.topAnchor.constraint(equalTo: myPage.topAnchor, constant: 4), myScroll.leadingAnchor.constraint(equalTo: myPage.leadingAnchor, constant: 4),
            myScroll.bottomAnchor.constraint(equalTo: myPage.bottomAnchor, constant: -4), myScroll.widthAnchor.constraint(equalTo: myPage.widthAnchor, multiplier: 0.7, constant: -8),
            helpText.topAnchor.constraint(equalTo: myScroll.topAnchor), helpText.leadingAnchor.constraint(equalTo: myScroll.trailingAnchor, constant: 8),
            helpText.trailingAnchor.constraint(equalTo: myPage.trailingAnchor, constant: -4), helpText.bottomAnchor.constraint(lessThanOrEqualTo: myPage.bottomAnchor, constant: -4)
        ]}
        let myItem = NSTabViewItem(identifier: "mine"); myItem.label = "My repositories"; myItem.view = myPage
        for (button, action) in [(searchButton, #selector(find)), (userButton, #selector(user)), (forkButton, #selector(fork))] {
            button.target = self; button.action = action
        }
        search.delegate = self
        let queries = NSStackView(views: [search, searchButton, label("or"), userButton])
        search.widthAnchor.constraint(equalToConstant: 198).isActive = true
        forkButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        let open = NSButton(title: "Open github page", target: self, action: #selector(openHomepage))
        let descriptionLabel = label("Description:"), searchScroll = scrolled(searchTable), searchPage = NSView()
        descriptionText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descriptionText.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        place([queries, searchScroll, descriptionLabel, descriptionText, open, forkButton], in: searchPage) {[
            queries.topAnchor.constraint(equalTo: searchPage.topAnchor, constant: 4), queries.leadingAnchor.constraint(equalTo: searchPage.leadingAnchor, constant: 4),
            searchScroll.topAnchor.constraint(equalTo: queries.bottomAnchor, constant: 8), searchScroll.leadingAnchor.constraint(equalTo: queries.leadingAnchor),
            searchScroll.widthAnchor.constraint(equalTo: searchPage.widthAnchor, multiplier: 0.6, constant: -8),
            searchScroll.bottomAnchor.constraint(equalTo: forkButton.topAnchor, constant: -6),
            forkButton.leadingAnchor.constraint(equalTo: queries.leadingAnchor), forkButton.bottomAnchor.constraint(equalTo: searchPage.bottomAnchor, constant: -4),
            descriptionLabel.topAnchor.constraint(equalTo: searchScroll.topAnchor), descriptionLabel.leadingAnchor.constraint(equalTo: searchScroll.trailingAnchor, constant: 8),
            descriptionText.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 3), descriptionText.leadingAnchor.constraint(equalTo: descriptionLabel.leadingAnchor),
            descriptionText.trailingAnchor.constraint(equalTo: searchPage.trailingAnchor, constant: -4),
            descriptionText.bottomAnchor.constraint(lessThanOrEqualTo: open.topAnchor, constant: -4),
            open.leadingAnchor.constraint(equalTo: descriptionLabel.leadingAnchor), open.bottomAnchor.constraint(equalTo: searchScroll.bottomAnchor)
        ]}
        let searchItem = NSTabViewItem(identifier: "search"); searchItem.label = "Search for repositories"; searchItem.view = searchPage
        tabs.addTabViewItem(myItem); tabs.addTabViewItem(searchItem); tabs.delegate = self

        let browse = AppKitFactory.folderBrowseButton(target: self, action: #selector(browseDestination))
        protocolChoice.addItems(withTitles: CloneProtocol.allCases.map(\.rawValue))
        protocolChoice.target = self; protocolChoice.action = #selector(protocolChanged)
        for field in [destination, createDirectory, depth] { field.delegate = self }
        upstreamRemote.delegate = self
        let setup = NSView()
        let destinationLabel = label("Destination folder:"), directoryLabel = label("Create directory:")
        let upstreamLabel = label("Add upstream remote as:"), depthLabel = label("Limit Depth:")
        depthStepper.minValue = 0; depthStepper.maxValue = 999; depthStepper.valueWraps = false
        depthStepper.target = self; depthStepper.action = #selector(depthStepped)
        cloneInfo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        place([destinationLabel, destination, browse, protocolLabel, protocolChoice, directoryLabel, createDirectory, upstreamLabel, upstreamRemote, cloneInfo,
               depthLabel, depth, depthStepper], in: setup) {[
            destinationLabel.topAnchor.constraint(equalTo: setup.topAnchor), destinationLabel.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            destination.topAnchor.constraint(equalTo: destinationLabel.bottomAnchor, constant: 2), destination.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            destination.widthAnchor.constraint(equalToConstant: 294),
            browse.leadingAnchor.constraint(equalTo: destination.trailingAnchor, constant: 6), browse.centerYAnchor.constraint(equalTo: destination.centerYAnchor),
            protocolLabel.leadingAnchor.constraint(equalTo: browse.trailingAnchor, constant: 8), protocolLabel.centerYAnchor.constraint(equalTo: destination.centerYAnchor),
            protocolChoice.leadingAnchor.constraint(equalTo: protocolLabel.trailingAnchor, constant: 6), protocolChoice.centerYAnchor.constraint(equalTo: destination.centerYAnchor),
            protocolChoice.widthAnchor.constraint(equalToConstant: 121), protocolChoice.trailingAnchor.constraint(lessThanOrEqualTo: setup.trailingAnchor),
            directoryLabel.topAnchor.constraint(equalTo: destination.bottomAnchor, constant: 5), directoryLabel.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            createDirectory.topAnchor.constraint(equalTo: directoryLabel.bottomAnchor, constant: 2), createDirectory.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            createDirectory.widthAnchor.constraint(equalToConstant: 183),
            upstreamLabel.leadingAnchor.constraint(equalTo: setup.leadingAnchor, constant: 202), upstreamLabel.topAnchor.constraint(equalTo: directoryLabel.topAnchor),
            upstreamRemote.leadingAnchor.constraint(equalTo: upstreamLabel.leadingAnchor), upstreamRemote.centerYAnchor.constraint(equalTo: createDirectory.centerYAnchor),
            upstreamRemote.widthAnchor.constraint(equalToConstant: 200),
            cloneInfo.topAnchor.constraint(equalTo: createDirectory.bottomAnchor, constant: 6), cloneInfo.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            cloneInfo.trailingAnchor.constraint(equalTo: setup.trailingAnchor), cloneInfo.heightAnchor.constraint(equalToConstant: 35),
            depthLabel.topAnchor.constraint(equalTo: cloneInfo.bottomAnchor, constant: 4), depthLabel.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            depth.topAnchor.constraint(equalTo: depthLabel.bottomAnchor, constant: 2), depth.leadingAnchor.constraint(equalTo: setup.leadingAnchor),
            depth.widthAnchor.constraint(equalToConstant: 84), depth.bottomAnchor.constraint(equalTo: setup.bottomAnchor),
            depthStepper.leadingAnchor.constraint(equalTo: depth.trailingAnchor, constant: 3), depthStepper.centerYAnchor.constraint(equalTo: depth.centerYAnchor)
        ]}
        let group = AppKitFactory.titledBox("Clone", setup)
        cloneButton.target = self; cloneButton.action = #selector(startClone)
        let closeButton = NSButton(title: "Close", target: self, action: #selector(closeWindow)); closeButton.keyEquivalent = "\u{1b}"
        for button in [cloneButton, closeButton] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true }
        let buttons = trailingRow([cloneButton, closeButton])
        let root = NSView()
        place([tabs, group, buttons], in: root) {[
            tabs.topAnchor.constraint(equalTo: root.topAnchor), tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            group.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6), buttons.topAnchor.constraint(equalTo: group.bottomAnchor, constant: 8),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ] + [tabs, group, buttons].flatMap { [$0.leadingAnchor.constraint(equalTo: root.leadingAnchor), $0.trailingAnchor.constraint(equalTo: root.trailingAnchor)] }}
        constrain(root, in: window)
        destination.stringValue = environment.initialDestination
        forkButton.isEnabled = false
        updateCloneInfo()
        updateMyRepositories()
    }
    required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) { tasks.forEach { $0.cancel() } }
    @objc private func closeWindow() { close() }
    @objc private func depthStepped() { depth.integerValue = depthStepper.integerValue }

    private var isSearchPage: Bool { tabs.selectedTabViewItem?.identifier as? String == "search" }
    private var selected: HostedRepositoryDetails? {
        let (table, rows) = isSearchPage ? (searchTable, searchResults) : (myRepositoriesTable, myRepositories)
        return table.numberOfSelectedRows == 1 && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }
    private var https: Bool { protocolChoice.titleOfSelectedItem == CloneProtocol.https.rawValue }

    private static func sortedByName(_ repositories: [HostedRepositoryDetails]) -> [HostedRepositoryDetails] {
        repositories.enumerated().sorted {
            let order = $0.element.name.localizedCompare($1.element.name)
            return order == .orderedSame ? $0.offset < $1.offset : order == .orderedAscending
        }.map(\.element)
    }

    private func updateMyRepositories() {
        myRepositories = []; myLoading = true
        myRepositoriesTable.deselectAll(nil); myRepositoriesTable.reloadData()
        updateCloneInfo()
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let repositories = try await environment.client().myRepositories()
                myRepositories = Self.sortedByName(repositories)
            } catch is CancellationError { return }
            catch {
                helpText.stringValue = "Failed to get repositories. This most likely means you didn't configure GitHub, please do so via the menu \"Plugins/GitHub\"."
                    + "\n\nException: " + error.localizedDescription + "\n\n" + helpText.stringValue
            }
            myLoading = false; myRepositoriesTable.reloadData()
            AppKitFactory.autosizeColumns(myRepositoriesTable, ["name"], includeHeader: true)
        })
    }

    private func runSearch(_ query: @escaping (RepositoryHostClient) async throws -> [HostedRepositoryDetails], failure: @escaping (Error) -> String) {
        searchResults = []; searching = true; searchTable.deselectAll(nil); searchTable.reloadData(); searchButton.isEnabled = false; updateSelection()
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let found = try await query(environment.client())
                searchResults = Self.sortedByName(found)
            } catch is CancellationError { return }
            catch { HostingMessages.error(failure(error)) }
            searching = false; searchTable.reloadData(); searchButton.isEnabled = true
            AppKitFactory.autosizeColumns(searchTable, ["name", "owner"], includeHeader: true)
        })
    }
    @objc private func find() {
        let text = search.stringValue
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        runSearch({ try await $0.searchRepositories(text) }) { "Search failed!\n" + $0.localizedDescription }
    }
    @objc private func user() {
        let text = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        runSearch({ try await $0.repositories(user: text) }) { error in
            error as? RepositoryHostError == .notFound ? "User not found!" : "Could not fetch repositories of user!\n" + error.localizedDescription
        }
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === search,
           (notification.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.return.rawValue { find() }
    }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === depth { depthStepper.integerValue = depth.integerValue }
        if notification.object as? NSTextField !== search { updateCloneInfo(updateCreateDirectory: false) }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        if upstreamRemote.indexOfSelectedItem >= 0 { upstreamRemote.stringValue = upstreamRemote.itemObjectValue(at: upstreamRemote.indexOfSelectedItem) as? String ?? "" }
        updateCloneInfo(updateCreateDirectory: false)
    }

    @objc private func fork() {
        guard searchTable.numberOfSelectedRows == 1, searchResults.indices.contains(searchTable.selectedRow) else {
            HostingMessages.error("You must select exactly one item"); return
        }
        let repository = searchResults[searchTable.selectedRow]
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let identity = HostedRepositoryIdentity.parse(repository.clone_url.absoluteString) else { throw RepositoryHostError.unsupported }
                _ = try await environment.client().with(identity).fork()
            } catch is CancellationError { return }
            catch { HostingMessages.error("Failed to fork:\n" + error.localizedDescription) }
            tabs.selectTabViewItem(at: 0)
            updateMyRepositories()
        })
    }

    @objc private func openHomepage() {
        guard let repository = selected else { return }
        guard let homepage = repository.homepage, homepage.hasPrefix("http://") || homepage.hasPrefix("https://"), let url = URL(string: homepage) else {
            HostingMessages.error("No homepage defined"); return
        }
        NSWorkspace.shared.open(url)
    }
    @objc private func browseDestination() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if !destination.stringValue.isEmpty { panel.directoryURL = URL(fileURLWithPath: destination.stringValue, isDirectory: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination.stringValue = url.path
        updateCloneInfo(updateCreateDirectory: false)
    }
    @objc private func protocolChanged() { updateCloneInfo(updateCreateDirectory: false) }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        updateCloneInfo()
        if isSearchPage { window?.makeFirstResponder(search) }
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }
    private func updateSelection() {
        updateCloneInfo()
        forkButton.isEnabled = searchTable.numberOfSelectedRows == 1 && searchResults.indices.contains(searchTable.selectedRow)
        descriptionText.stringValue = forkButton.isEnabled ? searchResults[searchTable.selectedRow].description ?? "" : descriptionText.stringValue
    }

    private func loadParent(_ repository: HostedRepositoryDetails) {
        guard repository.fork, parentOwners[repository.full_name] == nil else { return }
        if let parent = repository.parent {
            parentOwners[repository.full_name] = parent.owner.login
            parentURLs[repository.full_name] = (parent.clone_url.absoluteString, parent.ssh_url)
            return
        }
        tasks.append(Task { @MainActor [weak self] in
            guard let self, let identity = HostedRepositoryIdentity.parse(repository.clone_url.absoluteString),
                  let details = try? await environment.client().with(identity).repository() else { return }
            parentOwners[repository.full_name] = details.parent?.owner.login
            if let parent = details.parent { parentURLs[repository.full_name] = (parent.clone_url.absoluteString, parent.ssh_url) }
            if selected?.full_name == repository.full_name { updateCloneInfo() }
        })
    }

    private func updateCloneInfo(updateCreateDirectory: Bool = true) {
        guard let repository = selected else {
            protocolLabel.isHidden = true; protocolChoice.isHidden = true
            cloneButton.isEnabled = false; cloneInfo.stringValue = ""; createDirectory.stringValue = ""
            return
        }
        protocolLabel.isHidden = false; protocolChoice.isHidden = false
        if updateCreateDirectory {
            createDirectory.stringValue = repository.name
            upstreamRemote.stringValue = ""; upstreamRemote.removeAllItems()
            loadParent(repository)
            if let owner = parentOwners[repository.full_name] ?? nil {
                upstreamRemote.addItems(withObjectValues: [owner, "upstream"])
                upstreamRemote.stringValue = owner
            }
            upstreamRemote.isEnabled = (parentOwners[repository.full_name] ?? nil) != nil
        }
        cloneButton.isEnabled = true
        let remote = upstreamRemote.stringValue.trimmingCharacters(in: .whitespaces)
        let moreInfo = remote.isEmpty ? "" : "\"\(remote)\" will be added as a remote."
        let target = targetDirectory?.path ?? ""
        cloneInfo.stringValue = isSearchPage
            ? "Will clone \(repository.cloneURL(https: https)) into \(target).\nYou can not push unless you are a collaborator. \(moreInfo)"
            : "Will clone \(repository.cloneURL(https: https)) into \(target).\nYou will have push access. \(moreInfo)"
    }

    private var targetDirectory: URL? {
        let base = destination.stringValue.trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty else { return nil }
        let root = URL(fileURLWithPath: (base as NSString).expandingTildeInPath, isDirectory: true)
        let directory = createDirectory.stringValue
        return directory.isEmpty ? root : root.appendingPathComponent(directory, isDirectory: true)
    }

    @objc private func startClone() {
        guard let repository = selected, let window else { return }
        guard let target = targetDirectory else { HostingMessages.error("Clone folder can not be empty"); return }
        let depthValue = Int(depth.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0
        guard (0...999).contains(depthValue) else { HostingMessages.error("Limit Depth: enter a number from 0 to 999."); return }
        let request = RepositoryCloneRequest(source: repository.cloneURL(https: https), destinationParent: target.deletingLastPathComponent(),
                                             subdirectory: target.lastPathComponent, initializesSubmodules: false,
                                             depth: depthValue == 0 ? nil : depthValue)
        let remote = upstreamRemote.stringValue.trimmingCharacters(in: .whitespaces)
        let parent = parentURLs[repository.full_name].map { https ? $0.https : $0.ssh }
        let creator = environment.creator
        tasks.append(Task { @MainActor [weak self] in
            guard let self else { return }
            let succeeded = await HostingProcessDialog.run("Clone", window) { output in
                _ = try await creator.clone(request, output: output); return true
            }
            guard succeeded else { return }
            if !remote.isEmpty, let parent, !parent.isEmpty {
                do { try await environment.addRemote(request.destinationURL, remote, parent) }
                catch { HostingMessages.error(error.localizedDescription, "Could not add remote") }
            }
            environment.opened(request.destinationURL)
            close()
        })
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === myRepositoriesTable { return myLoading ? 1 : myRepositories.count }
        return searching ? 1 : searchResults.count
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let column = tableColumn?.identifier.rawValue
        let isMine = tableView === myRepositoriesTable
        if (isMine && myLoading) || (!isMine && searching) {
            return TableLabel(labelWithString: column == "name" ? (isMine ? " : LOADING : " : " : SEARCHING : ") : "")
        }
        let repository = isMine ? myRepositories[row] : searchResults[row]
        switch column {
        case "name": return TableLabel(labelWithString: repository.name)
        case "owner": return TableLabel(labelWithString: repository.owner.login)
        case "fork": return TableLabel(labelWithString: repository.fork ? "Yes" : "No")
        case "forks": return TableLabel(labelWithString: String(repository.forks_count ?? 0))
        default: return TableLabel(labelWithString: repository.private ? "Yes" : "No")
        }
    }
}
