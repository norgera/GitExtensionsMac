import GitExtensionsCore
import GitCommands
import AppKit

@MainActor
final class CheckoutBranchWorkflowCoordinator {
    var scriptHooks: ApplicationScriptHooks?
    var pluginEvent: ((String, Bool?) -> Bool)?
    private let source: any RepositoryCheckoutBranchDataSource
    private let stashSource: (any RepositoryStashDataSource)?
    private let pullSource: (any RepositoryPullingDataSource)?
    private weak var owner: NSWindow?
    private var context: RepositoryBranchContext
    private let revisions: [Commit]
    private let onRepositoryChanged: (RevisionID?) -> Void
    private let onStatus: (String) -> Void
    private let onConflicts: () -> Void
    private let onMerge: (String) -> Void
    private let onRebase: (Commit) -> Void
    private let onCheckoutCompleted: (() -> Void)?
    private var task: Task<Void, Never>?
    private var hasStashFromFailedCheckout = false
    private var hasOfferedStashConflicts = false

    init(
        source: any RepositoryCheckoutBranchDataSource,
        stashSource: (any RepositoryStashDataSource)?,
        pullSource: (any RepositoryPullingDataSource)?,
        context: RepositoryBranchContext,
        revisions: [Commit],
        owner: NSWindow,
        onRepositoryChanged: @escaping (RevisionID?) -> Void,
        onStatus: @escaping (String) -> Void,
        onConflicts: @escaping () -> Void,
        onMerge: @escaping (String) -> Void,
        onRebase: @escaping (Commit) -> Void,
        onCheckoutCompleted: (() -> Void)? = nil
    ) {
        self.source = source
        self.stashSource = stashSource
        self.pullSource = pullSource
        self.context = context
        self.revisions = revisions
        self.owner = owner
        self.onRepositoryChanged = onRepositoryChanged
        self.onStatus = onStatus
        self.onConflicts = onConflicts
        self.onMerge = onMerge
        self.onRebase = onRebase
        self.onCheckoutCompleted = onCheckoutCompleted
    }

    deinit { task?.cancel() }

    static func perform(
        source: any RepositoryCommitWorkflowDataSource,
        owner: NSWindow,
        scriptHooks: ApplicationScriptHooks?,
        onRepositoryChanged: @escaping (RevisionID?) -> Void,
        onStatus: @escaping (String) -> Void,
        operation: (CheckoutBranchWorkflowCoordinator, Commit?, @escaping (Bool) -> Void) -> Void
    ) async -> Bool {
        let context: RepositoryBranchContext
        do { context = try await source.loadRepositoryState().branchContext }
        catch {
            await MutationDialogs.showError(error, title: "Error", window: owner)
            return false
        }
        let head = try? await (source as? any RepositoryRevisionComparingDataSource)?.comparisonTarget("HEAD")
        var hasConflicts = false
        let coordinator = CheckoutBranchWorkflowCoordinator(
            source: source, stashSource: source, pullSource: source as? any RepositoryPullingDataSource, context: context,
            revisions: head.map { [$0] } ?? [], owner: owner, onRepositoryChanged: onRepositoryChanged, onStatus: onStatus,
            onConflicts: { hasConflicts = true }, onMerge: { _ in }, onRebase: { _ in })
        coordinator.scriptHooks = scriptHooks
        let succeeded = await withCheckedContinuation { continuation in
            operation(coordinator, head) { continuation.resume(returning: $0) }
        }
        if hasConflicts, await WorkflowManagementDialogs.handleMergeConflicts(source: source, window: owner, offerCommit: false, scriptHooks: scriptHooks) {
            onRepositoryChanged(nil)
        }
        return succeeded
    }

    func checkout(_ target: CheckoutDialogTarget, confirmDirectCheckout: Bool = false) {
        switch target {
        case .revision(let commit): checkoutRevision(commit)
        case .local, .remote: checkoutBranch(initialTarget: target, confirmDirectCheckout: confirmDirectCheckout)
        }
    }

    func checkoutBranch(initialTarget: CheckoutDialogTarget?, confirmDirectCheckout: Bool = false, onFinished: ((Bool) -> Void)? = nil) {
        guard !context.repository.isBare, let owner else { onFinished?(false); return }
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { onFinished?(false); return }
            guard pluginEvent?("PreCheckoutBranch", nil) != false else { onFinished?(false); return }
            var actionDone = false
            defer { _ = pluginEvent?("PostCheckoutBranch", actionDone); onFinished?(actionDone) }
            do {
                onStatus("Checking repository state…")
                let state = try await source.loadMutationState()
                guard !Task.isCancelled else { return }
                if confirmDirectCheckout,
                   AppSettingsStore.shared.checkoutBranchPreferences.confirmDirectCheckout,
                   let initialTarget {
                    let targetName: String = switch initialTarget {
                    case .local(let branch): branch.name
                    case .remote(let branch): branch.remoteName.map { "\($0)/\(branch.name)" } ?? branch.name
                    case .revision(let commit): commit.shortID
                    }
                    guard await MutationDialogs.confirmBranchCheckout(targetName, window: owner) else {
                        onStatus("Checkout cancelled")
                        return
                    }
                }

                let preferences = AppSettingsStore.shared.checkoutBranchPreferences
                let effectiveDirty = state.isDirty || !preferences.checkForUncommittedChanges
                hasStashFromFailedCheckout = false
                hasOfferedStashConflicts = false
                var completed: RepositoryMutationResult?
                func attempt(_ draft: CheckoutBranchDialogResult, window: NSWindow) async -> BranchFormOutcome {
                    let (outcome, result) = await performCheckout(
                        draft, previousContext: startingContext, previousSelection: previousSelection, window: window)
                    completed = result
                    return outcome
                }
                if case .local(let branch) = initialTarget,
                   !preferences.alwaysShowDialog,
                   (!effectiveDirty || preferences.useDefaultLocalChangesAction) {
                    let draft = CheckoutBranchDialogResult(
                        request: RepositoryCheckoutRequest(
                            target: .localBranch(branch.name),
                            localChanges: effectiveDirty
                                ? checkoutAction(preferences.localChangesAction, preferences: preferences)
                                : .keep
                        ),
                        needsAutoPopPrompt: effectiveDirty
                            && preferences.localChangesAction == .stash
                            && preferences.autoPopStash == .ask
                    )
                    _ = await attempt(draft, window: owner)
                } else {
                    let draft = await CheckoutBranchDialogs.checkoutBranch(
                        source: source,
                        context: startingContext,
                        revisions: revisions,
                        state: state,
                        initialTarget: initialTarget,
                        updateSubmodules: false,
                        owner: owner,
                        perform: attempt
                    )
                    if draft == nil { onStatus("Checkout cancelled") }
                }
                guard let completed else { return }
                actionDone = true
                if case .conflicts = completed.outcome, !hasOfferedStashConflicts { onConflicts() }
                if case .completed = completed.outcome { onCheckoutCompleted?() }
            } catch is CancellationError {
                await refreshAfterFailure(previousSelection: previousSelection)
                return
            } catch {
                await refreshAfterFailure(previousSelection: previousSelection)
                onStatus(error.localizedDescription)
                await showError(error, title: "Checkout failed", owner: owner)
            }
        }
    }

    private func performCheckout(
        _ draft: CheckoutBranchDialogResult,
        previousContext: RepositoryBranchContext,
        previousSelection: RevisionID?,
        window: NSWindow
    ) async -> (BranchFormOutcome, RepositoryMutationResult?) {
        guard await confirmRemoteResetIfNeeded(draft.request, context: previousContext, owner: window) else { return (.stayOpen, nil) }
        let stashesChanges = if case .stash = draft.request.localChanges { true } else { false }
        let before = stashesChanges ? try? await source.loadMutationState() : nil
        var checkoutRequest = draft.request
        if stashSource != nil, case .stash(let includeUntracked, _) = draft.request.localChanges {
            checkoutRequest = RepositoryCheckoutRequest(
                target: draft.request.target,
                localChanges: .stash(includeUntracked: includeUntracked, reapply: false),
                updateSubmodulesAfterCheckout: draft.request.updateSubmodulesAfterCheckout
            )
        }
        onStatus("Checking out…")
        scriptHooks?.begin()
        defer { scriptHooks?.end() }
        do {
            var result: RepositoryMutationResult
            do {
                result = try await runCheckout(checkoutRequest, window: window)
            } catch {
                if let before, let after = try? await source.loadMutationState() {
                    let hadTrackedChanges = before.hasStagedChanges || before.hasUnstagedChanges
                    let hasTrackedChanges = after.hasStagedChanges || after.hasUnstagedChanges
                    if (hadTrackedChanges && !hasTrackedChanges) || (before.isDirty && !after.isDirty) { hasStashFromFailedCheckout = true }
                }
                throw error
            }
            await publish(selected: result.selectedCommitID)

            if stashesChanges, let stashSource {
                let hasStash = result.createdStash || hasStashFromFailedCheckout
                var popsStash = hasStash && AppSettingsStore.shared.checkoutBranchPreferences.autoPopStash == .always
                if draft.needsAutoPopPrompt, hasStash {
                    popsStash = await shouldPopAutomaticStash(owner: window)
                }
                if popsStash {
                    onStatus("Reapplying stashed changes…")
                    do {
                        result = try await MutationProcessDialog.perform(source: source, window: window) { try await stashSource.popStash(nil) }
                        await publish(selected: result.selectedCommitID)
                    } catch {
                        await refreshAfterFailure(previousSelection: previousSelection)
                        if !(error is CancellationError) { await showError(error, title: "Auto stash", owner: window) }
                    }
                }
                if case .conflicts = result.outcome, let conflictSource = source as? any RepositoryConflictResolutionDataSource {
                    hasOfferedStashConflicts = true
                    if await WorkflowManagementDialogs.handleMergeConflicts(source: conflictSource, window: window, offerCommit: false, scriptHooks: scriptHooks) {
                        await publish(selected: result.selectedCommitID)
                    }
                }
            }
            result = await updateSubmodulesIfRequested(result, previousContext: previousContext, owner: window)
            present(result)
            _ = await scriptHooks?.run(.afterCheckout)
            return (.succeeded, result)
        } catch is CancellationError {
            await refreshAfterFailure(previousSelection: previousSelection)
            return (.cancelled, nil)
        } catch {
            await refreshAfterFailure(previousSelection: previousSelection)
            onStatus(error.localizedDescription)
            await showError(error, title: "Checkout failed", owner: window)
            return (.stayOpen, nil)
        }
    }

    private func runCheckout(_ request: RepositoryCheckoutRequest, window: NSWindow) async throws -> RepositoryMutationResult {
        let hooks = scriptHooks
        let source = source
        return try await MutationProcessDialog.perform(source: source, window: window, showsEarlierCommands: true, beforeExecution: {
            guard await hooks?.run(.beforeCheckout) != false else { throw CancellationError() }
        }) { before in try await source.checkout(request, beforeExecution: before) }
    }

    func checkoutRevision(_ commit: Commit?, onFinished: ((Bool) -> Void)? = nil) {
        guard !context.repository.isBare, commit?.isArtificial != true, let owner else { onFinished?(false); return }
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { onFinished?(false); return }
            guard pluginEvent?("PreCheckoutRevision", nil) != false else { onFinished?(false); return }
            var actionDone = false
            defer { _ = pluginEvent?("PostCheckoutRevision", actionDone); onFinished?(actionDone) }
            var completed: RepositoryMutationResult?
            let request = await CheckoutBranchDialogs.checkoutRevision(
                commit: commit,
                revisions: revisions,
                source: source,
                updateSubmodules: false,
                owner: owner
            ) { [weak self] request, window in
                guard let self else { return .cancelled }
                onStatus("Checking out \(commit?.shortID ?? "revision")…")
                scriptHooks?.begin()
                defer { scriptHooks?.end() }
                do {
                    var result = try await runCheckout(request, window: window)
                    await publish(selected: result.selectedCommitID)
                    result = await updateSubmodulesIfRequested(result, previousContext: startingContext, owner: window)
                    present(result)
                    completed = result
                } catch is CancellationError {
                    onStatus("Checkout cancelled")
                    return .stayOpen
                } catch {
                    await refreshAfterFailure(previousSelection: previousSelection)
                    onStatus(error.localizedDescription)
                    await showError(error, title: "Checkout failed", owner: window)
                }
                _ = await scriptHooks?.run(.afterCheckout)
                return .succeeded
            }
            guard request != nil else { onStatus("Checkout cancelled"); return }
            actionDone = true
            if case .conflicts = completed?.outcome { onConflicts() }
        }
    }

    func createBranch(
        sourceRevision: Commit?,
        suggestedPrefix: String? = nil,
        checkoutAfterCreation: Bool? = nil,
        userCanChangeRevision: Bool = true,
        couldBeOrphan: Bool = true,
        allowsBareRepository: Bool = false,
        onFinished: ((Bool) -> Void)? = nil
    ) {

        guard !context.repository.isBare || allowsBareRepository, sourceRevision?.isArtificial != true, let owner else {
            onFinished?(false)
            return
        }
        let checkoutAfterCreation = context.repository.isBare ? false : checkoutAfterCreation
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { onFinished?(false); return }
            do {
                let state = try await source.loadMutationState()
                let request = await CheckoutBranchDialogs.createBranch(
                    source: source,
                    context: startingContext,
                    revisions: revisions,
                    sourceRevision: sourceRevision,
                    suggestedPrefix: suggestedPrefix,
                    isUnbornRepository: state.headID == nil,
                    updateSubmodules: false,
                    checkoutAfterCreation: checkoutAfterCreation,
                    userCanChangeRevision: userCanChangeRevision,
                    couldBeOrphan: couldBeOrphan,
                    owner: owner
                ) { [weak self] request, window in
                    guard let self else { return .cancelled }
                    return await performCreation(request, previousContext: startingContext, previousSelection: previousSelection, window: window)
                }
                if request == nil { onStatus("Create branch cancelled") }
                onFinished?(request != nil)
            } catch is CancellationError {
                onFinished?(false)
                return
            } catch {
                await refreshAfterFailure(previousSelection: previousSelection)
                onStatus(error.localizedDescription)
                await showError(error, title: "Create branch failed", owner: owner)
                onFinished?(false)
            }
        }
    }

    private func performCreation(
        _ request: RepositoryCreateBranchRequest,
        previousContext: RepositoryBranchContext,
        previousSelection: RevisionID?,
        window: NSWindow
    ) async -> BranchFormOutcome {
        do {
            onStatus("Creating branch…")
            let source = source
            var result = try await MutationProcessDialog.perform(source: source, window: window) { try await source.createBranch(request) }
            await publish(selected: result.selectedCommitID ?? previousSelection)
            if request.checkoutAfterCreation {
                result = await updateSubmodulesIfRequested(result, previousContext: previousContext, owner: window)
            }
            onStatus(result.message)
            return .succeeded
        } catch {
            await refreshAfterFailure(previousSelection: previousSelection)
            onStatus(error.localizedDescription)
            if !(error is CancellationError) { await showError(error, title: "Create branch failed", owner: window) }
            return .stayOpen
        }
    }

    func deleteBranches(initiallySelected: [String], onFinished: ((Bool) -> Void)? = nil) {
        guard !context.repository.isBare, let owner else { onFinished?(false); return }
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { onFinished?(false); return }
            let deleted = await CheckoutBranchDialogs.deleteBranches(
                availableBranches: startingContext.branches,
                initiallySelected: initiallySelected,
                owner: owner
            ) { [weak self] names, window in
                await self?.delete(names, previousSelection: previousSelection, owner: window) ?? false
            }
            if !deleted { onStatus("Delete branch cancelled") }
            onFinished?(deleted)
        }
    }

    private func delete(_ names: [String], previousSelection: RevisionID?, owner: NSWindow) async -> Bool {
        do {
            var candidates = try await source.branchDeletionCandidates(names: names)
            if let current = candidates.first(where: \.isCurrent) {
                await showInformation("Cannot delete the branch “\(current.name)” which you are currently on.", title: "Delete Branches", owner: owner)
                return false
            }
            if let main = candidates.first(where: { $0.worktreePath != nil && $0.isMainWorktree }),
               let path = main.worktreePath {
                await showInformation(
                    "The branch “\(main.name)” cannot be deleted because it is checked out in the main worktree at:\n\(path)",
                    title: "Delete Branches",
                    owner: owner
                )
                candidates.removeAll { $0.worktreePath != nil && $0.isMainWorktree }
            }
            let linked = candidates.filter { $0.worktreePath != nil && !$0.isMainWorktree }
            let removeLinkedWorktrees = linked.isEmpty
                ? false
                : await MutationDialogs.confirmDeleteLinkedWorktrees(linked, window: owner)
            if !linked.isEmpty, !removeLinkedWorktrees {
                let linkedNames = Set(linked.map(\.name))
                candidates.removeAll { linkedNames.contains($0.name) }
            }
            guard !candidates.isEmpty else { return false }
            let unmerged = candidates.filter { !$0.isMergedIntoHEAD }.map(\.name)
            let allowUnmerged: Bool
            if unmerged.isEmpty {
                allowUnmerged = true
            } else {
                allowUnmerged = await MutationDialogs.confirmDeleteUnmergedBranches(window: owner)
            }
            guard allowUnmerged else { return false }
            onStatus("Deleting branch…")
            let request = RepositoryDeleteBranchesRequest(
                names: candidates.map(\.name),
                allowUnmerged: allowUnmerged,
                removeLinkedWorktrees: removeLinkedWorktrees
            )
            let source = source
            let result = try await MutationProcessDialog.perform(source: source, window: owner) { try await source.deleteBranches(request) }
            await publish(selected: previousSelection)
            onStatus(result.message)
            return true
        } catch is CancellationError {
            return false
        } catch {
            await refreshAfterFailure(previousSelection: previousSelection)
            onStatus(error.localizedDescription)
            await showError(error, title: "Delete branch failed", owner: owner)
            return false
        }
    }

    func renameBranch(_ name: String) {
        guard let owner else { return }
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { return }
            let request = await CheckoutBranchDialogs.renameBranch(
                name: name,
                source: source,
                owner: owner
            ) { [weak self] request, window in
                guard let self else { return .cancelled }
                do {
                    onStatus("Renaming branch…")
                    let source = source
                    let result = try await MutationProcessDialog.perform(source: source, window: window) { try await source.renameBranch(request) }
                    await publish(selected: previousSelection)
                    onStatus(result.message)
                    return .succeeded
                } catch {
                    await refreshAfterFailure(previousSelection: previousSelection)
                    onStatus(error.localizedDescription)
                    if !(error is CancellationError) { await showError(error, title: "Rename branch failed", owner: window) }
                    return .stayOpen
                }
            }
            if request == nil { onStatus("Rename branch cancelled") }
        }
    }

    func fetchRemoteBranch(_ branch: Branch, then followUp: CheckoutBranchFetchFollowUp) {
        guard let pullSource, let remote = branch.remoteName, let owner else { return }
        let previousSelection = context.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { return }
            do {
                onStatus("Fetching \(remote)/\(branch.name)…")
                guard let outcome = await PullProcessDialog.run(
                    request: RepositoryPullRequest(source: .remote(remote), mode: .fetch, remoteBranch: branch.name),
                    source: pullSource, parent: owner, scriptHooks: scriptHooks) else { return }
                let result: RepositoryPullResult
                do { result = try outcome.get() } catch is CancellationError { return } catch { throw ShownProcessError(underlying: error) }
                guard !Task.isCancelled else { return }
                await publish(selected: previousSelection)
                guard result.outcome == .completed else {
                    onStatus(result.message)
                    return
                }
                onStatus(result.message)
                let refreshedContext = try await source.loadRepositoryState().branchContext
                context = refreshedContext
                let refreshed = refreshedContext.remotes
                    .first(where: { $0.name == remote })?
                    .branches.first(where: { $0.name == branch.name }) ?? branch
                switch followUp {
                case .none: break
                case .checkout: checkout(.remote(refreshed), confirmDirectCheckout: true)
                case .create:
                    createBranch(
                        sourceRevision: revisions.first { $0.id == .object(refreshed.commitID) }
                            ?? RevisionCommitBuilder.placeholderRevision(id: refreshed.commitID)
                    )
                case .merge:
                    onMerge("\(remote)/\(refreshed.name)")
                case .rebase:
                    onRebase(
                        revisions.first { $0.id == .object(refreshed.commitID) }
                            ?? RevisionCommitBuilder.placeholderRevision(id: refreshed.commitID)
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                onStatus(error.localizedDescription)
                await showError(error, title: "Fetch failed", owner: owner)
            }
        }
    }

    private func replaceTask(_ operation: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { @MainActor in await operation() }
    }

    private func publish(selected: RevisionID?) async {
        if let refreshed = try? await source.loadRepositoryState().branchContext, !Task.isCancelled {
            context = refreshed
        }
        onRepositoryChanged(selected)
    }

    private func refreshAfterFailure(previousSelection: RevisionID?) async {
        guard let refreshed = try? await source.loadRepositoryState().branchContext, !Task.isCancelled else { return }
        context = refreshed
        onRepositoryChanged(previousSelection)
    }

    private func checkoutAction(
        _ preference: CheckoutLocalChangesPreference,
        preferences: CheckoutBranchPreferences
    ) -> CheckoutLocalChangesAction {
        switch preference {
        case .keep: .keep
        case .merge: .merge
        case .force: .force
        case .stash:
            .stash(
                includeUntracked: AppSettingsStore.shared.pullPreferences.includeUntrackedInAutoStash,
                reapply: preferences.autoPopStash == .always
            )
        }
    }

    private func present(_ result: RepositoryMutationResult) {
        switch result.outcome {
        case .completed: onStatus(result.message)
        case .conflicts(let paths):
            onStatus("Checkout completed with conflicts in \(paths.count) path(s)")
        case .paused(let reason): onStatus(reason)
        }
    }

    private func confirmRemoteResetIfNeeded(
        _ request: RepositoryCheckoutRequest,
        context: RepositoryBranchContext,
        owner: NSWindow
    ) async -> Bool {
        guard case .remoteBranch(let remote, let branch, let mode) = request.target,
              case .resetTracking(let localName) = mode,
              let local = context.branches.first(where: { !$0.isRemote && $0.name == localName }),
              let remoteBranch = context.remotes
                  .first(where: { $0.name == remote })?
                  .branches.first(where: { $0.name == branch }) else { return true }
        let mergeBase = try? await source.mergeBase(local.commitID, remoteBranch.commitID)
        guard mergeBase != local.commitID else { return true }
        return await MutationDialogs.confirmNonFastForwardReset(branch: localName, mergeBase: mergeBase, window: owner)
    }

    private func updateSubmodulesIfRequested(
        _ result: RepositoryMutationResult,
        previousContext: RepositoryBranchContext,
        owner: NSWindow
    ) async -> RepositoryMutationResult {
        let previousHEAD = previousContext.headID
        guard let refreshedContext = try? await source.loadRepositoryState().branchContext else { return result }
        context = refreshedContext
        let currentHEAD = refreshedContext.headID
        guard previousHEAD != currentHEAD,
              await shouldUpdateSubmodules(context: refreshedContext, owner: owner) else { return result }
        let source = source
        let updated: RepositoryMutationResult
        do {
            updated = try await MutationProcessDialog.perform(source: source, window: owner) { try await source.updateSubmodulesAfterCheckout() }
        } catch {
            await publish(selected: result.selectedCommitID)
            if !(error is CancellationError) { await showError(error, title: "Update submodules", owner: owner) }
            return result
        }
        await publish(selected: updated.selectedCommitID ?? result.selectedCommitID)
        return RepositoryMutationResult(
            selectedCommitID: updated.selectedCommitID ?? result.selectedCommitID,
            outcome: result.outcome == .completed ? updated.outcome : result.outcome,
            message: result.message + " Updated submodules."
        )
    }

    private func shouldPopAutomaticStash(owner: NSWindow) async -> Bool {
        let (answer, remembered) = await MutationDialogs.askToReapplyStash(window: owner)
        if let remembered {
            var preferences = AppSettingsStore.shared.checkoutBranchPreferences
            preferences.autoPopStash = remembered ? .always : .never
            AppSettingsStore.shared.saveCheckoutBranchPreferences(preferences)
        }
        return answer.shouldApply
    }

    private func shouldUpdateSubmodules(context: RepositoryBranchContext, owner: NSWindow) async -> Bool {
        guard !context.submodules.isEmpty else { return false }
        if let value = AppSettingsStore.shared.effectiveUpdateSubmodulesOnCheckout { return value }
        return await MutationDialogs.confirmUpdateSubmodules(window: owner)
    }

    private func showError(_ error: Error, title: String, owner: NSWindow) async {
        guard !(error is ShownProcessError) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        _ = await response(alert, owner: owner)
    }

    private func showInformation(_ message: String, title: String, owner: NSWindow) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        _ = await response(alert, owner: owner)
    }

    private func response(_ alert: NSAlert, owner: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: owner) { continuation.resume(returning: $0) }
        }
    }
}

enum CheckoutBranchFetchFollowUp {
    case none
    case checkout
    case create
    case merge
    case rebase
}
