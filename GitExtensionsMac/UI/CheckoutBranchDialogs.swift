import GitExtensionsCore
import GitCommands
import AppKit

struct CheckoutBranchDialogResult {
    let request: RepositoryCheckoutRequest
    let needsAutoPopPrompt: Bool
}

enum BranchFormOutcome {
    case succeeded
    case stayOpen
    case cancelled
}

typealias BranchFormAction<Result> = @MainActor (Result, NSWindow) async -> BranchFormOutcome

@MainActor
enum CheckoutBranchDialogs {
    static func checkoutBranch(
        source: any RepositoryCheckoutBranchDataSource,
        context: RepositoryBranchContext,
        revisions: [Commit],
        state: RepositoryMutationState,
        initialTarget: CheckoutDialogTarget?,
        updateSubmodules: Bool,
        owner: NSWindow,
        perform: BranchFormAction<CheckoutBranchDialogResult>? = nil
    ) async -> CheckoutBranchDialogResult? {
        let controller = CheckoutBranchViewController(
            context: context,
            state: state,
            source: source,
            initialTarget: initialTarget,
            updateSubmodules: updateSubmodules
        )
        return await present(
            controller,
            title: "Checkout branch",
            size: NSSize(width: AppSettingsStore.shared.checkoutBranchPreferences.checkoutWindowWidth, height: 260),
            minimumSize: NSSize(width: 626, height: 120),
            owner: owner,
            perform: perform
        )
    }

    static func checkoutRevision(
        commit: Commit?,
        revisions: [Commit],
        source: any RepositoryCheckoutBranchDataSource,
        updateSubmodules: Bool,
        owner: NSWindow,
        perform: BranchFormAction<RepositoryCheckoutRequest>? = nil
    ) async -> RepositoryCheckoutRequest? {
        let controller = CheckoutRevisionViewController(
            commit: commit,
            revisions: revisions,
            source: source,
            updateSubmodules: updateSubmodules
        )
        return await present(
            controller,
            title: "Checkout revision",
            size: NSSize(width: 481, height: 131),
            minimumSize: NSSize(width: 460, height: 125),
            owner: owner,
            perform: perform
        )
    }

    static func createBranch(
        source: any RepositoryCheckoutBranchDataSource,
        context: RepositoryBranchContext,
        revisions: [Commit],
        sourceRevision: Commit?,
        suggestedPrefix: String? = nil,
        isUnbornRepository: Bool,
        updateSubmodules: Bool,
        checkoutAfterCreation: Bool? = nil,
        userCanChangeRevision: Bool = true,
        couldBeOrphan: Bool = true,
        owner: NSWindow,
        perform: BranchFormAction<RepositoryCreateBranchRequest>? = nil
    ) async -> RepositoryCreateBranchRequest? {
        let controller = CreateBranchViewController(
            context: context,
            revisions: revisions,
            source: source,
            sourceRevision: sourceRevision,
            suggestedPrefix: suggestedPrefix,
            isUnbornRepository: isUnbornRepository,
            updateSubmodules: updateSubmodules,
            checkoutAfterCreation: checkoutAfterCreation,
            userCanChangeRevision: userCanChangeRevision,
            couldBeOrphan: couldBeOrphan
        )
        return await present(
            controller,
            title: "Create branch",
            size: NSSize(width: AppSettingsStore.shared.checkoutBranchPreferences.createWindowWidth, height: 386),
            minimumSize: NSSize(width: 580, height: 425),
            owner: owner,
            perform: perform
        )
    }

    static func deleteBranches(
        availableBranches: [Branch],
        initiallySelected: [String],
        owner: NSWindow,
        delete: @escaping @MainActor ([String], NSWindow) async -> Bool
    ) async -> Bool {
        let controller = DeleteBranchViewController(
            branches: availableBranches.filter { !$0.isRemote },
            initiallySelected: initiallySelected,
            delete: delete
        )
        return await present(
            controller,
            title: "Delete branch",
            size: NSSize(width: AppSettingsStore.shared.checkoutBranchPreferences.deleteWindowWidth, height: 91),
            minimumSize: NSSize(width: 420, height: 130),
            owner: owner
        ) != nil
    }

    static func renameBranch(
        name: String,
        existingNames: Set<String>,
        source: any RepositoryCheckoutBranchDataSource,
        owner: NSWindow,
        perform: BranchFormAction<RepositoryRenameBranchRequest>? = nil
    ) async -> RepositoryRenameBranchRequest? {
        let controller = RenameBranchViewController(name: name, existingNames: existingNames, source: source)
        return await present(
            controller,
            title: "Rename branch",
            size: NSSize(width: AppSettingsStore.shared.checkoutBranchPreferences.renameWindowWidth, height: 42),
            minimumSize: NSSize(width: 400, height: 80),
            owner: owner,
            perform: perform
        )
    }

    private static func present<Result>(
        _ controller: BranchFormViewController<Result>,
        title: String,
        size: NSSize,
        minimumSize: NSSize,
        owner: NSWindow,
        perform: BranchFormAction<Result>? = nil
    ) async -> Result? {
        controller.perform = perform
        let panel = NSPanel(contentViewController: controller)
        panel.title = title
        panel.styleMask = [.titled, .closable, .resizable]
        panel.setContentSize(size)
        panel.minSize = minimumSize
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        controller.panel = panel
        return await withCheckedContinuation { continuation in
            controller.onClose = { result in
                controller.onClose = nil
                owner.endSheet(panel)
                continuation.resume(returning: result)
            }
            owner.beginSheet(panel)
        }
    }
}

@MainActor
private class BranchFormViewController<Result>: NSViewController, NSWindowDelegate {
    weak var panel: NSPanel?
    var onClose: ((Result?) -> Void)?
    var perform: BranchFormAction<Result>?
    private var isPerforming = false
    private var didClose = false
    private var fixedFrameHeight: CGFloat?

    func submit(_ result: Result, restoring button: NSButton) {
        guard let perform, let panel else { finish(result); return }
        guard !isPerforming else { return }
        isPerforming = true
        button.isEnabled = false
        Task { @MainActor in
            let outcome = await perform(result, panel)
            isPerforming = false
            button.isEnabled = true
            switch outcome {
            case .succeeded: finish(result)
            case .stayOpen: break
            case .cancelled: finish(nil)
            }
        }
    }

    func finish(_ result: Result?) {
        guard !didClose, !isPerforming else { return }
        didClose = true
        persistWindowWidth()
        onClose?(result)
        onClose = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(nil)
        return false
    }

    override func cancelOperation(_ sender: Any?) { finish(nil) }

    func makeCancelButton() -> NSButton {
        NSButton(title: "Cancel", target: self, action: #selector(NSResponder.cancelOperation(_:)))
    }

    func reject(_ message: String, restoring button: NSButton) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await MutationDialogs.showValidationError(message, caption: panel?.title ?? "Error", window: panel)
            button.isEnabled = true
        }
    }

    func configurePanel() {
        panel?.delegate = self
    }

    func windowDidEndLiveResize(_ notification: Notification) { persistWindowWidth() }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let fixedFrameHeight else { return frameSize }
        return NSSize(width: frameSize.width, height: fixedFrameHeight)
    }

    func setFixedContentHeight(_ height: CGFloat) {
        guard let panel else { return }
        panel.setContentSize(NSSize(width: panel.contentView?.bounds.width ?? panel.frame.width, height: height))
        fixedFrameHeight = panel.frame.height
    }

    private func persistWindowWidth() {
        guard let panel else { return }
        var preferences = AppSettingsStore.shared.checkoutBranchPreferences
        switch panel.title {
        case "Checkout branch": preferences.checkoutWindowWidth = panel.frame.width
        case "Create branch": preferences.createWindowWidth = panel.frame.width
        case "Delete branch": preferences.deleteWindowWidth = panel.frame.width
        case "Rename branch": preferences.renameWindowWidth = panel.frame.width
        default: return
        }
        AppSettingsStore.shared.saveCheckoutBranchPreferences(preferences)
    }
}

@MainActor
private final class CheckoutBranchViewController: BranchFormViewController<CheckoutBranchDialogResult>, NSComboBoxDelegate {
    private let context: RepositoryBranchContext
    private let state: RepositoryMutationState
    private let source: any RepositoryCheckoutBranchDataSource
    private let updateSubmodules: Bool
    private let localBranches: [Branch]
    private let remoteBranches: [Branch]
    private let localRadio = NSButton(radioButtonWithTitle: "Local branch", target: nil, action: nil)
    private let remoteRadio = NSButton(radioButtonWithTitle: "Remote branch", target: nil, action: nil)
    private let branches = NSComboBox()
    private let resetRemote = NSButton(radioButtonWithTitle: "Reset local branch with the name", target: nil, action: nil)
    private let customRemote = NSButton(radioButtonWithTitle: "Create local branch with custom name", target: nil, action: nil)
    private let detachedRemote = NSButton(radioButtonWithTitle: "Checkout the commit (in detached head)", target: nil, action: nil)
    private let customName = NSTextField(string: "")
    private let remoteOptions = NSStackView()
    private let changesGroup = NSBox()
    private let keepChanges = NSButton(radioButtonWithTitle: "Don’t change", target: nil, action: nil)
    private let mergeChanges = NSButton(radioButtonWithTitle: "Merge", target: nil, action: nil)
    private let stashChanges = NSButton(radioButtonWithTitle: "Stash", target: nil, action: nil)
    private let forceChanges = NSButton(radioButtonWithTitle: "Reset", target: nil, action: nil)
    private let setDefault = NSButton(checkboxWithTitle: "Set as default", target: nil, action: nil)
    private let checkoutButton = NSButton(title: "Checkout", target: nil, action: nil)
    private let aheadBehind = NSTextField(labelWithString: "")
    private let contentStack = NSStackView()
    private var divergenceTask: Task<Void, Never>?

    init(
        context: RepositoryBranchContext,
        state: RepositoryMutationState,
        source: any RepositoryCheckoutBranchDataSource,
        initialTarget: CheckoutDialogTarget?,
        updateSubmodules: Bool
    ) {
        self.context = context
        self.state = state
        self.source = source
        self.updateSubmodules = updateSubmodules
        localBranches = context.branches.filter { !$0.isRemote }
        remoteBranches = context.remotes.flatMap(\.branches)
        super.init(nibName: nil, bundle: nil)

        switch initialTarget {
        case .remote(let branch):
            remoteRadio.state = .on
            branches.stringValue = Self.fullName(branch)
        case .local(let branch):
            localRadio.state = .on
            branches.stringValue = branch.name
        default:
            localRadio.state = .on
        }
    }

    required init?(coder: NSCoder) { nil }

    deinit { divergenceTask?.cancel() }

    override func loadView() {
        let root = NSView()
        localRadio.target = self; localRadio.action = #selector(branchKindChanged)
        remoteRadio.target = self; remoteRadio.action = #selector(branchKindChanged)
        let branchTypeSpacer = NSView()
        branchTypeSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let branchTypeRow = NSStackView(views: [localRadio, remoteRadio, branchTypeSpacer])
        branchTypeRow.orientation = .horizontal; branchTypeRow.alignment = .centerY; branchTypeRow.spacing = 12
        branches.completes = true
        branches.delegate = self
        branches.target = self; branches.action = #selector(branchSelectionChanged)
        branches.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        aheadBehind.textColor = .secondaryLabelColor
        aheadBehind.alignment = .left
        aheadBehind.setContentHuggingPriority(.required, for: .horizontal)
        let selectorRow = NSStackView(views: [NSTextField(labelWithString: "Select branch"), branches, aheadBehind])
        selectorRow.orientation = .horizontal; selectorRow.alignment = .centerY; selectorRow.spacing = 8
        let separator = NSBox()
        separator.boxType = .separator

        [resetRemote, customRemote, detachedRemote].forEach {
            $0.target = self; $0.action = #selector(remoteModeChanged(_:))
        }
        resetRemote.state = AppSettingsStore.shared.checkoutBranchPreferences.createLocalBranchForRemote ? .off : .on
        customRemote.state = AppSettingsStore.shared.checkoutBranchPreferences.createLocalBranchForRemote ? .on : .off
        remoteOptions.orientation = .vertical; remoteOptions.alignment = .leading; remoteOptions.spacing = 5
        remoteOptions.addArrangedSubview(resetRemote)
        let customRow = NSStackView(views: [customRemote, customName])
        customRow.orientation = .horizontal; customRow.spacing = 6; customRow.alignment = .centerY
        customName.widthAnchor.constraint(equalToConstant: 210).isActive = true
        customName.target = self; customName.action = #selector(validateForm)
        remoteOptions.addArrangedSubview(customRow)
        remoteOptions.addArrangedSubview(detachedRemote)

        [keepChanges, mergeChanges, stashChanges, forceChanges].forEach {
            $0.target = self; $0.action = #selector(changesModeChanged)
        }
        switch AppSettingsStore.shared.checkoutBranchPreferences.localChangesAction {
        case .keep: keepChanges.state = .on
        case .merge: mergeChanges.state = .on
        case .stash: stashChanges.state = .on
        case .force: forceChanges.state = .on
        }
        let changeRow = NSStackView(views: [keepChanges, mergeChanges, stashChanges, forceChanges, setDefault])
        changeRow.orientation = .horizontal; changeRow.spacing = 12; changeRow.alignment = .centerY
        changesGroup.title = "Local changes"
        changesGroup.contentView = padded(changeRow, x: 10, y: 8)
        changesGroup.isHidden = !state.isDirty
            && AppSettingsStore.shared.checkoutBranchPreferences.checkForUncommittedChanges

        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        checkoutButton.target = self; checkoutButton.action = #selector(checkout)
        checkoutButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [spacer, makeCancelButton(), checkoutButton])
        buttons.orientation = .horizontal; buttons.alignment = .centerY; buttons.spacing = 8

        [branchTypeRow, selectorRow, separator, remoteOptions, changesGroup, buttons].forEach {
            contentStack.addArrangedSubview($0)
        }
        contentStack.orientation = .vertical; contentStack.alignment = .leading; contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            contentStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -14),
            branchTypeRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            selectorRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            separator.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            changesGroup.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: contentStack.widthAnchor)
        ])
        view = root
        branchKindChanged()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        configurePanel()
        panel?.makeFirstResponder(branches)
        if branches.stringValue.isEmpty { branches.performClick(nil) }
        updatePanelHeight()
    }

    func comboBoxSelectionDidChange(_ notification: Notification) { branchSelectionChanged() }
    func controlTextDidChange(_ obj: Notification) { branchSelectionChanged() }

    @objc private func branchKindChanged() {
        let remote = remoteRadio.state == .on
        localRadio.state = remote ? .off : .on
        let values = remote ? remoteBranches.map(Self.fullName) : localBranches.map(\.name)
        let previous = branches.stringValue
        branches.removeAllItems()
        branches.addItems(withObjectValues: values)
        branches.stringValue = values.contains(previous) ? previous : ""
        remoteOptions.isHidden = !remote
        branchSelectionChanged()
        updatePanelHeight()
    }

    @objc private func branchSelectionChanged() {
        updateDivergence()
        guard remoteRadio.state == .on else { validateForm(); return }
        let selected = selectedRemote
        let tracking = selected.flatMap(trackingLocalBranch)
        let sameName = selected?.name ?? ""
        let resetName = tracking?.name ?? sameName
        let exists = localBranches.contains { $0.name.caseInsensitiveCompare(resetName) == .orderedSame }
        resetRemote.title = exists
            ? "Reset local branch with the name: ‘\(resetName)’"
            : "Create local branch with same name: ‘\(resetName)’"
        customName.stringValue = suggestedCustomName(for: selected)
        remoteModeChanged(nil)
    }

    @objc private func remoteModeChanged(_ sender: NSButton?) {
        if let sender {
            resetRemote.state = sender === resetRemote ? .on : .off
            customRemote.state = sender === customRemote ? .on : .off
            detachedRemote.state = sender === detachedRemote ? .on : .off
        }
        customName.isEnabled = customRemote.state == .on
        validateForm()
    }

    @objc private func changesModeChanged() {
        setDefault.isEnabled = forceChanges.state != .on
        if !setDefault.isEnabled { setDefault.state = .off }
    }

    @objc private func validateForm() {
        checkoutButton.isEnabled = true
    }

    @objc private func checkout() {
        if remoteRadio.state == .on {
            guard selectedRemote != nil else {
                reject("An existing branch must be selected.", restoring: checkoutButton)
                return
            }
            if customRemote.state == .on,
               customName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                reject("Custom branch name is empty.\nEnter valid branch name or select predefined value.", restoring: checkoutButton)
                return
            }
        } else if !localBranches.contains(where: { $0.name == branches.stringValue }) {
            reject("An existing branch must be selected.", restoring: checkoutButton)
            return
        }
        if remoteRadio.state == .on,
           let selected = selectedRemote,
           detachedRemote.state != .on {
            let localName = customRemote.state == .on
                ? normalizedBranchName(customName.stringValue)
                : trackingLocalBranch(selected)?.name ?? selected.name
            if customRemote.state == .on { customName.stringValue = localName }
            checkoutButton.isEnabled = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    guard try await source.isValidBranchName(localName) else {
                        reject("“\(localName)” is not valid branch name.\nEnter valid branch name or select predefined value.", restoring: checkoutButton)
                        return
                    }
                    completeCheckout()
                } catch {
                    reject(error.localizedDescription, restoring: checkoutButton)
                }
            }
            return
        }
        completeCheckout()
    }

    private func completeCheckout() {
        let target: RepositoryCheckoutTarget
        if remoteRadio.state == .on {
            guard let selected = selectedRemote, let remote = selected.remoteName else { validateForm(); return }
            let mode: RemoteCheckoutMode
            if detachedRemote.state == .on {
                mode = .detached
            } else if customRemote.state == .on {
                mode = .createTracking(localBranch: normalizedBranchName(customName.stringValue))
            } else {
                mode = .resetTracking(localBranch: trackingLocalBranch(selected)?.name ?? selected.name)
            }
            target = .remoteBranch(remote: remote, branch: selected.name, mode: mode)
        } else {
            guard localBranches.contains(where: { $0.name == branches.stringValue }) else { validateForm(); return }
            target = .localBranch(branches.stringValue)
        }

        let action: CheckoutLocalChangesAction
        let preference: CheckoutLocalChangesPreference
        let autoPop = AppSettingsStore.shared.checkoutBranchPreferences.autoPopStash
        if mergeChanges.state == .on {
            action = .merge; preference = .merge
        } else if stashChanges.state == .on {
            action = .stash(
                includeUntracked: AppSettingsStore.shared.pullPreferences.includeUntrackedInAutoStash,
                reapply: autoPop == .always
            )
            preference = .stash
        } else if forceChanges.state == .on {
            action = .force; preference = .force
        } else {
            action = .keep; preference = .keep
        }
        if setDefault.state == .on {
            var preferences = AppSettingsStore.shared.checkoutBranchPreferences
            preferences.localChangesAction = preference
            AppSettingsStore.shared.saveCheckoutBranchPreferences(preferences)
        }
        submit(CheckoutBranchDialogResult(
            request: RepositoryCheckoutRequest(
                target: target,
                localChanges: action,
                updateSubmodulesAfterCheckout: updateSubmodules
            ),
            needsAutoPopPrompt: preference == .stash && autoPop == .ask
        ), restoring: checkoutButton)
    }

    private var selectedRemote: Branch? {
        remoteBranches.first { Self.fullName($0) == branches.stringValue }
    }

    private func normalizedBranchName(_ value: String) -> String {
        let preferences = AppSettingsStore.shared.checkoutBranchPreferences
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preferences.autoNormaliseBranchName else { return trimmed }
        return RepositoryBranchNameNormalizer.normalize(
            trimmed,
            replacementToken: preferences.branchNameReplacement
        )
    }

    private func trackingLocalBranch(_ remote: Branch) -> Branch? {
        guard let remoteName = remote.remoteName else { return nil }
        return localBranches.first { local in
            context.referencesByCommit[local.commitID]?.contains { reference in
                (reference.kind == .currentBranch || reference.kind == .localBranch)
                    && reference.name == local.name
                    && reference.trackingRemote == remoteName
                    && reference.mergeWith == remote.name
            } == true
        }
    }

    private func suggestedCustomName(for remote: Branch?) -> String {
        guard let remote, let remoteName = remote.remoteName else { return "" }
        let base = "\(remoteName)_\(remote.name)"
        if !localBranches.contains(where: { $0.name.caseInsensitiveCompare(base) == .orderedSame }) { return base }
        var suffix = 2
        while localBranches.contains(where: { $0.name.caseInsensitiveCompare("\(base)_\(suffix)") == .orderedSame }) { suffix += 1 }
        return "\(base)_\(suffix)"
    }

    private func updatePanelHeight() {
        view.layoutSubtreeIfNeeded()
        setFixedContentHeight(ceil(contentStack.fittingSize.height) + 28)
    }

    private func updateDivergence() {
        divergenceTask?.cancel()
        aheadBehind.stringValue = ""
        guard let headID = context.headID else { return }
        let target: ObjectID?
        if remoteRadio.state == .on {
            target = selectedRemote?.commitID
        } else {
            target = localBranches.first(where: { $0.name == branches.stringValue })?.commitID
        }
        guard let target else { return }
        let selectedValue = branches.stringValue
        divergenceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let value = try await source.divergence(from: headID, to: target)
                guard !Task.isCancelled, branches.stringValue == selectedValue else { return }
                aheadBehind.stringValue = value.displayText
            } catch {
                guard !Task.isCancelled, branches.stringValue == selectedValue else { return }
                aheadBehind.stringValue = ""
            }
        }
    }

    private static func fullName(_ branch: Branch) -> String {
        branch.remoteName.map { "\($0)/\(branch.name)" } ?? branch.name
    }
}

@MainActor
private final class CheckoutRevisionViewController: BranchFormViewController<RepositoryCheckoutRequest> {
    private let revisions: [Commit]
    private let source: any RepositoryCheckoutBranchDataSource
    private let updateSubmodules: Bool
    private let revision: CommitPickerSmallControl
    private let force = NSButton(checkboxWithTitle: "Force (reset local changes)", target: nil, action: nil)
    private let checkout = LeadingImageButton(title: "Checkout", target: nil, action: nil)

    init(
        commit: Commit?,
        revisions: [Commit],
        source: any RepositoryCheckoutBranchDataSource,
        updateSubmodules: Bool
    ) {
        self.revisions = revisions
        self.source = source
        self.updateSubmodules = updateSubmodules
        revision = CommitPickerSmallControl(source: source as? any RepositoryRevisionComparingDataSource, revisions: revisions, selected: commit)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        revision.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        checkout.target = self
        checkout.action = #selector(accept)
        checkout.keyEquivalent = "\r"
        checkout.image = AppKitFactory.resourceImage("Checkout", accessibilityDescription: "Checkout")
        checkout.imagePosition = .imageLeft
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, makeCancelButton(), checkout])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        let content = NSStackView(views: [
            labeled("Checkout this revision", revision),
            force,
            buttons
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        pin(content, in: root, inset: 14)
        buttons.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        configurePanel()
        panel?.makeFirstResponder(revision.field)
        revision.field.selectText(nil)
    }

    @objc private func accept() {
        guard checkout.isEnabled else { return }
        checkout.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            await revision.validateInput()
            guard let selected = revision.selectedCommit?.objectID?.string else {
                await MutationDialogs.showValidationError("Select 1 revision to checkout.", caption: "Checkout", window: panel)
                checkout.isEnabled = true
                return
            }
            do {
                guard try await source.isValidRevision(selected) else {
                    reject("Select 1 revision to checkout.", restoring: checkout)
                    return
                }
                submit(RepositoryCheckoutRequest(
                    target: .revision(selected),
                    localChanges: force.state == .on ? .force : .keep,
                    updateSubmodulesAfterCheckout: updateSubmodules
                ), restoring: checkout)
            } catch {
                reject(error.localizedDescription, restoring: checkout)
            }
        }
    }

}

@MainActor
private final class CreateBranchViewController: BranchFormViewController<RepositoryCreateBranchRequest>, NSTextFieldDelegate {
    private let context: RepositoryBranchContext
    private let revisions: [Commit]
    private let sourceCapability: any RepositoryCheckoutBranchDataSource
    private let initialRevision: Commit?
    private let updateSubmodules: Bool
    private let isUnbornRepository: Bool
    private let initialCheckoutAfterCreation: Bool?
    private let userCanChangeRevision: Bool
    private let couldBeOrphan: Bool
    private let name: NSTextField
    private let source: CommitPickerSmallControl
    private let sourceCaption = NSTextField(labelWithString: "Create branch at this revision")
    private let checkout = NSButton(checkboxWithTitle: "Checkout after create", target: nil, action: nil)
    private let orphan = NSButton(checkboxWithTitle: "Create orphan", target: nil, action: nil)
    private let clear = NSButton(checkboxWithTitle: "Clear working directory and index", target: nil, action: nil)
    private let create = LeadingImageButton(title: "Create branch", target: nil, action: nil)
    private let summary = CommitSummaryView()

    init(context: RepositoryBranchContext, revisions: [Commit], source: any RepositoryCheckoutBranchDataSource, sourceRevision: Commit?, suggestedPrefix: String?, isUnbornRepository: Bool, updateSubmodules: Bool, checkoutAfterCreation: Bool?, userCanChangeRevision: Bool, couldBeOrphan: Bool) {
        self.context = context; self.revisions = revisions; self.sourceCapability = source; initialRevision = sourceRevision; self.isUnbornRepository = isUnbornRepository; self.updateSubmodules = updateSubmodules
        initialCheckoutAfterCreation = checkoutAfterCreation
        self.userCanChangeRevision = userCanChangeRevision
        self.couldBeOrphan = couldBeOrphan
        let initial = sourceRevision?.isArtificial == false ? sourceRevision : revisions.first { $0.objectID == context.headID }
        self.source = CommitPickerSmallControl(source: source as? any RepositoryRevisionComparingDataSource, revisions: revisions, selected: initial)
        name = NSTextField(string: suggestedPrefix ?? Self.suggestedName(from: initial))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        source.onSelectionChanged = { [weak self] commit in self?.summary.apply(commit) }
        source.isEnabled = userCanChangeRevision
        source.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        checkout.state = (initialCheckoutAfterCreation ?? true) ? .on : .off
        orphan.toolTip = "New branch will have NO parents"
        clear.toolTip = "Remove files from the working directory and from the index"
        orphan.target = self; orphan.action = #selector(orphanChanged)
        clear.state = .on; clear.isEnabled = false
        orphan.isEnabled = couldBeOrphan
        if isUnbornRepository {
            source.isHidden = true
            sourceCaption.stringValue = "Creating orphan branch (repository has no commits)"
            orphan.state = .on
            orphan.isEnabled = false
            clear.state = .off
            clear.isEnabled = false
            checkout.state = .on
            checkout.isEnabled = false
        }
        create.target = self; create.action = #selector(accept); create.keyEquivalent = "\r"
        create.image = AppKitFactory.resourceImage("BranchCreate", accessibilityDescription: "Create branch"); create.imagePosition = .imageLeft
        name.delegate = self
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, makeCancelButton(), create]); buttons.orientation = .horizontal; buttons.spacing = 8
        let orphanBox = NSBox(); orphanBox.title = "Orphan"
        let orphanStack = NSStackView(views: [orphan, clear]); orphanStack.orientation = .horizontal; orphanStack.alignment = .centerY; orphanStack.spacing = 6
        orphanBox.contentView = padded(orphanStack, x: 10, y: 8)
        let fields = NSGridView(views: [
            [NSTextField(labelWithString: "Branch name"), name],
            [sourceCaption, source],
            [NSGridCell.emptyContentView, checkout]
        ])
        fields.rowAlignment = .none
        fields.rowSpacing = 0
        fields.columnSpacing = 8
        for row in 0..<fields.numberOfRows {
            fields.row(at: row).yPlacement = .center
            fields.row(at: row).height = 28
        }
        fields.column(at: 0).xPlacement = .leading
        fields.column(at: 1).xPlacement = .fill
        fields.cell(for: checkout)?.xPlacement = .leading
        if isUnbornRepository { fields.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: 1, length: 1)) }
        let content = NSStackView(views: [
            fields,
            summary,
            orphanBox,
            buttons
        ])
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 12
        pin(content, in: root, inset: 14)
        fields.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        summary.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        summary.heightAnchor.constraint(greaterThanOrEqualToConstant: 122).isActive = true
        orphanBox.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        buttons.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        view = root
        updateSummary()
        if source.selectedCommit == nil, let head = context.headID, !isUnbornRepository {
            Task { [weak self] in
                await self?.source.setSelectedCommitHash(head.string)
                guard let self, name.stringValue.isEmpty else { return }
                name.stringValue = Self.suggestedName(from: source.selectedCommit)
                if name.currentEditor() != nil { name.selectText(nil) }
            }
        }
    }
    override func viewDidAppear() { super.viewDidAppear(); configurePanel(); panel?.makeFirstResponder(name); name.selectText(nil) }
    @objc private func orphanChanged() {
        clear.isEnabled = orphan.state == .on
        source.isEnabled = userCanChangeRevision && orphan.state != .on
        if orphan.state == .on {
            checkout.state = .on
            checkout.isEnabled = false
        } else {
            checkout.isEnabled = true
        }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === name, !name.stringValue.isEmpty else { return }
        name.stringValue = normalized(name.stringValue)
    }
    private func normalized(_ value: String) -> String {
        let preferences = AppSettingsStore.shared.checkoutBranchPreferences
        guard preferences.autoNormaliseBranchName else { return value }
        return RepositoryBranchNameNormalizer.normalize(value, replacementToken: preferences.branchNameReplacement)
    }
    private func reject(_ message: String) async {
        await MutationDialogs.showValidationError(message, caption: "Create branch", window: panel)
        create.isEnabled = true
    }
    @objc private func accept() {
        name.stringValue = normalized(name.stringValue)
        let branchName = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        create.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if orphan.state != .on { await source.validateInput() }
                if orphan.state != .on && source.selectedCommit?.objectID == nil {
                    await reject("Select 1 revision to create the branch on.")
                    return
                }
                guard !branchName.isEmpty else {
                    await reject("Enter branch name.")
                    return
                }
                guard try await sourceCapability.isValidBranchName(branchName) else {
                    await reject("“\(branchName)” is not valid branch name.")
                    return
                }
                if context.branches.contains(where: { !$0.isRemote && $0.name == branchName }) {
                    await reject("A branch named '\(branchName)' already exists.")
                    return
                }
                if let revision = selectedRevision,
                   !(try await sourceCapability.isValidRevision(revision)) {
                    await reject("Select an existing revision.")
                    return
                }
                submit(RepositoryCreateBranchRequest(
                    name: branchName,
                    sourceRevision: selectedRevision,
                    checkoutAfterCreation: orphan.state == .on || checkout.state == .on,
                    mode: orphan.state == .on ? .orphan(clearWorkingDirectoryAndIndex: clear.state == .on) : .normal,
                    updateSubmodulesAfterCheckout: updateSubmodules
                ), restoring: create)
            } catch {
                await reject(error.localizedDescription)
            }
        }
    }
    private var selectedRevision: String? { orphan.state == .on ? nil : source.selectedCommit?.objectID?.string }
    private func updateSummary() { summary.apply(source.selectedCommit) }
    private static func suggestedName(from commit: Commit?) -> String {
        let references = commit?.references ?? []
        let branch = references.first { $0.kind == .currentBranch || $0.kind == .localBranch || $0.kind == .remoteBranch }
        return (branch ?? references.first { $0.kind == .tag })?.localName ?? ""
    }
}

@MainActor
private final class DeleteBranchViewController: BranchFormViewController<Void> {
    private let branches: [Branch]
    private let selector = NSComboBox()
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private let delete: @MainActor ([String], NSWindow) async -> Bool
    private var deleteTask: Task<Void, Never>?
    private var multipleSelectionPanel: NSPanel?
    private var multipleSelectionController: MultipleBranchSelectionViewController?

    init(branches: [Branch], initiallySelected: [String], delete: @escaping @MainActor ([String], NSWindow) async -> Bool) {
        self.delete = delete
        self.branches = branches.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        super.init(nibName: nil, bundle: nil)
        selector.stringValue = initiallySelected.joined(separator: " ")
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        selector.addItems(withObjectValues: branches.map(\.name))
        selector.completes = true
        selector.widthAnchor.constraint(greaterThanOrEqualToConstant: 250).isActive = true

        let chooseMultiple = NSButton(
            image: AppKitFactory.resourceImage("SelectBranch", accessibilityDescription: "Select multiple branches") ?? NSImage(),
            target: self,
            action: #selector(selectMultiple)
        )
        chooseMultiple.bezelStyle = .rounded
        chooseMultiple.toolTip = "Select multiple branches"
        let selectorControls = NSStackView(views: [selector, chooseMultiple])
        selectorControls.orientation = .horizontal
        selectorControls.alignment = .centerY
        selectorControls.spacing = 4

        deleteButton.target = self
        deleteButton.action = #selector(accept)
        deleteButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, makeCancelButton(), deleteButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        let content = NSStackView(views: [
            labeled("Select branches", selectorControls),
            buttons
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        pin(content, in: root, inset: 10)
        buttons.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        configurePanel()
        panel?.makeFirstResponder(selector)
    }

    override func finish(_ result: Void?) {
        guard result != nil || deleteTask == nil else { return }
        super.finish(result)
    }

    @objc private func accept() {
        guard let panel, deleteTask == nil else { return }
        deleteButton.isEnabled = false
        deleteTask = Task { @MainActor [self] in
            let available = Set(branches.map(\.name))
            var names: [String] = []
            for name in selectedNames {
                if available.contains(name) {
                    names.append(name)
                } else {
                    await MutationDialogs.showValidationError(
                        "Branch '\(name)' is not selectable, this branch has been removed from the selection.", caption: "Error", window: panel)
                }
            }
            let deleted = names.isEmpty ? false : await delete(names, panel)
            deleteTask = nil
            deleteButton.isEnabled = true
            if deleted { finish(()) }
        }
    }

    @objc private func selectMultiple() {
        guard let panel, multipleSelectionPanel == nil else { return }
        let controller = MultipleBranchSelectionViewController(
            branches: branches,
            selected: Set(selectedNames)
        )
        let child = NSPanel(contentViewController: controller)
        child.title = "Select multiple branches"
        child.styleMask = [.titled, .closable, .resizable]
        child.setContentSize(NSSize(width: 263, height: 252))
        child.minSize = NSSize(width: 200, height: 200)
        child.isReleasedWhenClosed = false
        controller.panel = child
        controller.onClose = { [weak self, weak panel, weak child] selected in
            guard let self, let panel, let child else { return }
            panel.endSheet(child)
            if let selected {
                self.selector.stringValue = selected.joined(separator: " ")
            }
            self.multipleSelectionPanel = nil
            self.multipleSelectionController = nil
        }
        multipleSelectionController = controller
        multipleSelectionPanel = child
        panel.beginSheet(child)
    }

    private var selectedNames: [String] {
        var seen = Set<String>()
        return selector.stringValue
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { seen.insert($0).inserted }
    }
}

@MainActor
final class MultipleBranchSelectionViewController:
    NSViewController,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSWindowDelegate
{
    let branches: [Branch]
    var selected: Set<String>
    weak var panel: NSPanel?
    var onClose: (([String]?) -> Void)?
    private let table = NSTableView()
    private var didClose = false

    init(branches: [Branch], selected: Set<String>) {
        self.branches = branches
        self.selected = selected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("branch"))
        table.addTableColumn(column)
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let ok = NSButton(title: "OK", target: self, action: #selector(accept))
        ok.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, ok])
        buttons.orientation = .horizontal
        let content = NSStackView(views: [
            NSTextField(labelWithString: "Select branches"),
            scroll,
            buttons
        ])
        content.orientation = .vertical
        content.spacing = 8
        pin(content, in: root, inset: 12)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        buttons.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        panel?.delegate = self
        panel?.makeFirstResponder(table)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { branches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let button = NSButton(
            checkboxWithTitle: branches[row].name + (branches[row].isCurrent ? " (current)" : ""),
            target: self,
            action: #selector(toggle(_:))
        )
        button.tag = row
        button.state = selected.contains(branches[row].name) ? .on : .off
        return button
    }

    @objc private func toggle(_ sender: NSButton) {
        let name = branches[sender.tag].name
        if sender.state == .on {
            selected.insert(name)
        } else {
            selected.remove(name)
        }
    }

    @objc private func accept() {
        close(branches.map(\.name).filter(selected.contains))
    }

    override func cancelOperation(_ sender: Any?) { close(nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        close(nil)
        return false
    }

    private func close(_ value: [String]?) {
        guard !didClose else { return }
        didClose = true
        onClose?(value)
        onClose = nil
    }
}
@MainActor
private final class RenameBranchViewController: BranchFormViewController<RepositoryRenameBranchRequest> {
    private let oldName: String
    private let existingNames: Set<String>
    private let source: any RepositoryCheckoutBranchDataSource
    private let name: NSTextField
    private let renameButton = NSButton(title: "Rename", target: nil, action: nil)
    init(name: String, existingNames: Set<String>, source: any RepositoryCheckoutBranchDataSource) {
        oldName = name; self.existingNames = existingNames; self.source = source
        self.name = NSTextField(string: name); super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        let root = NSView()
        renameButton.target = self; renameButton.action = #selector(accept); renameButton.keyEquivalent = "\r"
        let row = NSStackView(views: [NSTextField(labelWithString: "New name:"), name, makeCancelButton(), renameButton]); row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
        pin(row, in: root, inset: 10); name.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        view = root
    }
    override func viewDidAppear() { super.viewDidAppear(); configurePanel(); panel?.makeFirstResponder(name); name.selectText(nil) }
    @objc private func accept() {
        var value = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferences = AppSettingsStore.shared.checkoutBranchPreferences
        if preferences.autoNormaliseBranchName {
            value = RepositoryBranchNameNormalizer.normalize(
                value,
                replacementToken: preferences.branchNameReplacement
            )
        }
        name.stringValue = value
        guard value != oldName else { finish(nil); return }
        guard !existingNames.contains(value) else {
            reject("A branch named '\(value)' already exists.", restoring: renameButton)
            return
        }
        renameButton.isEnabled = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard try await source.isValidBranchName(value) else {
                    reject("“\(value)” is not valid branch name.", restoring: renameButton)
                    return
                }
                submit(RepositoryRenameBranchRequest(oldName: oldName, newName: value), restoring: renameButton)
            } catch {
                reject(error.localizedDescription, restoring: renameButton)
            }
        }
    }
}

@MainActor private func labeled(_ title: String, _ control: NSView) -> NSStackView {
    let label = NSTextField(labelWithString: title); label.setContentHuggingPriority(.required, for: .horizontal)
    let row = NSStackView(views: [label, control]); row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 8
    return row
}

@MainActor private func padded(_ content: NSView, x: CGFloat, y: CGFloat) -> NSView {
    let view = NSView(); content.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(content)
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: x), content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -x),
        content.topAnchor.constraint(equalTo: view.topAnchor, constant: y), content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -y)
    ])
    return view
}

@MainActor private func pin(_ content: NSView, in root: NSView, inset: CGFloat) {
    content.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(content)
    NSLayoutConstraint.activate([
        content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset), content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
        content.topAnchor.constraint(equalTo: root.topAnchor, constant: inset), content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -inset)
    ])
}
