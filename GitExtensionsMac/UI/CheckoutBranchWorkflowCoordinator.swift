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
                let draft: CheckoutBranchDialogResult?
                if case .local(let branch) = initialTarget,
                   !preferences.alwaysShowDialog,
                   (!effectiveDirty || preferences.useDefaultLocalChangesAction) {
                    draft = CheckoutBranchDialogResult(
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
                } else {
                    draft = await CheckoutBranchDialogs.checkoutBranch(
                        source: source,
                        context: startingContext,
                        revisions: revisions,
                        state: state,
                        initialTarget: initialTarget,
                        updateSubmodules: false,
                        owner: owner
                    )
                }
                guard let draft else { onStatus("Checkout cancelled"); return }
                guard await confirmRemoteResetIfNeeded(draft.request, context: startingContext, owner: owner) else {
                    onStatus("Checkout cancelled")
                    return
                }

                onStatus("Checking out…")
                scriptHooks?.begin()
                defer { scriptHooks?.end() }
                let hooks = scriptHooks
                let source = source
                var result = try await MutationProcessDialog.perform(source: source, window: owner, showsEarlierCommands: true, beforeExecution: {
                    guard await hooks?.run(.beforeCheckout) != false else { throw CancellationError() }
                }) { before in try await source.checkout(draft.request, beforeExecution: before) }
                guard !Task.isCancelled else { return }
                await publish(selected: result.selectedCommitID)

                if draft.needsAutoPopPrompt, result.createdStash,
                   case .stash = draft.request.localChanges,
                   await shouldPopAutomaticStash(owner: owner),
                   let stashSource {
                    onStatus("Reapplying stashed changes…")
                    result = try await MutationProcessDialog.perform(source: source, window: owner) { try await stashSource.popStash(nil) }
                    await publish(selected: result.selectedCommitID)
                }
                result = try await updateSubmodulesIfRequested(result, previousContext: startingContext, owner: owner)
                present(result)
                _ = await scriptHooks?.run(.afterCheckout)
                actionDone = true
                if case .completed = result.outcome {
                    onCheckoutCompleted?()
                }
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

    func checkoutRevision(_ commit: Commit?, onFinished: ((Bool) -> Void)? = nil) {
        guard !context.repository.isBare, commit?.isArtificial != true, let owner else { onFinished?(false); return }
        let startingContext = context
        let previousSelection = startingContext.headID.map(RevisionID.object)
        replaceTask { [weak self, weak owner] in
            guard let self, let owner else { onFinished?(false); return }
            guard pluginEvent?("PreCheckoutRevision", nil) != false else { onFinished?(false); return }
            var actionDone = false
            defer { _ = pluginEvent?("PostCheckoutRevision", actionDone); onFinished?(actionDone) }
            guard let request = await CheckoutBranchDialogs.checkoutRevision(
                commit: commit,
                revisions: revisions,
                source: source,
                updateSubmodules: false,
                owner: owner
            ) else { onStatus("Checkout cancelled"); return }
            do {
                onStatus("Checking out \(commit?.shortID ?? "revision")…")
                scriptHooks?.begin()
                defer { scriptHooks?.end() }
                let hooks = scriptHooks
                let source = source
                var result = try await MutationProcessDialog.perform(source: source, window: owner, showsEarlierCommands: true, beforeExecution: {
                    guard await hooks?.run(.beforeCheckout) != false else { throw CancellationError() }
                }) { before in try await source.checkout(request, beforeExecution: before) }
                guard !Task.isCancelled else { return }
                await publish(selected: result.selectedCommitID)
                result = try await updateSubmodulesIfRequested(result, previousContext: startingContext, owner: owner)
                present(result)
                _ = await scriptHooks?.run(.afterCheckout)
                actionDone = true
            } catch is CancellationError {
                return
            } catch {
                await refreshAfterFailure(previousSelection: previousSelection)
                onStatus(error.localizedDescription)
                await showError(error, title: "Checkout failed", owner: owner)
            }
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
                guard let request = await CheckoutBranchDialogs.createBranch(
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
                ) else { onStatus("Create branch cancelled"); onFinished?(false); return }
                onStatus("Creating branch…")
                let source = source
                var result = try await MutationProcessDialog.perform(source: source, window: owner) { try await source.createBranch(request) }
                guard !Task.isCancelled else { onFinished?(false); return }
                await publish(selected: result.selectedCommitID ?? previousSelection)
                if request.checkoutAfterCreation {
                    result = try await updateSubmodulesIfRequested(result, previousContext: startingContext, owner: owner)
                }
                onStatus(result.message)
                onFinished?(true)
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
            let names = Set(startingContext.branches.filter { !$0.isRemote }.map(\.name))
            guard let request = await CheckoutBranchDialogs.renameBranch(
                name: name,
                existingNames: names,
                source: source,
                owner: owner
            ) else { onStatus("Rename branch cancelled"); return }
            do {
                onStatus("Renaming branch…")
                let source = source
                let result = try await MutationProcessDialog.perform(source: source, window: owner) { try await source.renameBranch(request) }
                guard !Task.isCancelled else { return }
                await publish(selected: previousSelection)
                onStatus(result.message)
            } catch is CancellationError {
                return
            } catch {
                await refreshAfterFailure(previousSelection: previousSelection)
                onStatus(error.localizedDescription)
                await showError(error, title: "Rename branch failed", owner: owner)
            }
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
                    source: pullSource, parent: owner) else { return }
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
            onConflicts()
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
    ) async throws -> RepositoryMutationResult {
        let previousHEAD = previousContext.headID
        let refreshedContext = try await source.loadRepositoryState().branchContext
        context = refreshedContext
        let currentHEAD = refreshedContext.headID
        guard previousHEAD != currentHEAD,
              await shouldUpdateSubmodules(context: refreshedContext, owner: owner) else { return result }
        let source = source
        let updated = try await MutationProcessDialog.perform(source: source, window: owner) { try await source.updateSubmodulesAfterCheckout() }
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
