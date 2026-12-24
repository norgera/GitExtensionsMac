import GitExtensionsCore
import GitCommands
import AppKit

enum StashReapplyAnswer: Equatable {
    case apply
    case keep
    case cancel

    init(_ response: NSApplication.ModalResponse) {
        switch response {
        case .alertFirstButtonReturn: self = .apply
        case .alertSecondButtonReturn: self = .keep
        default: self = .cancel
        }
    }

    var shouldApply: Bool { self == .apply }

    func rememberedChoice(remember: Bool) -> Bool? {
        remember && self != .cancel ? self == .apply : nil
    }
}

enum CheckoutDialogTarget {
    case local(Branch)
    case remote(Branch)
    case revision(Commit)
}

struct CommitDialogDraft {
    let request: RepositoryCommitRequest
}

@MainActor
enum MutationDialogs {
    static func showError(_ error: Error, title: String, window: NSWindow? = nil, helpURL: URL? = nil) async {
        guard !(error is ShownProcessError) else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        if helpURL != nil { alert.addButton(withTitle: "Help") }
        else { alert.addButton(withTitle: error is GitError ? "Report issue" : "Report bug") }
        let response = if let window { await begin(alert: alert, for: window) } else { alert.runModal() }
        if response == .alertSecondButtonReturn {
            if let helpURL { NSWorkspace.shared.open(helpURL) }
            else { ApplicationErrorReporter.report(.capture(error), context: .init(isExternalOperation: error is GitError), owner: window) }
        }
    }

    static func showValidationError(_ message: String, caption: String, window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = caption
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        _ = if let window { await begin(alert: alert, for: window) } else { alert.runModal() }
    }

    static func showInformation(_ message: String, title: String, window: NSWindow) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        _ = await begin(alert: alert, for: window)
    }

    static func confirmDropStash(window: NSWindow) async -> Bool {
        let alert = question("This action cannot be undone.",
                             "Are you sure you want to drop the stash? This action cannot be undone.")
        alert.alertStyle = .informational
        let store = AppSettingsStore.shared
        return await confirmSuppressible(alert, window: window, isSuppressed: store.stashPreferences.dontConfirmDrop) {
            var preferences = store.stashPreferences
            preferences.dontConfirmDrop = true
            store.saveStashPreferences(preferences)
        }
    }

    static func confirmDeleteUnmergedBranches(window: NSWindow) async -> Bool {
        let alert = question("Delete Confirmation",
                             "The selected branch(es) have not been merged into HEAD.\nProceed?\n\nDid you know you can use reflog to restore deleted branches?",
                             defaultNo: true)
        let store = AppSettingsStore.shared
        return await confirmSuppressible(alert, window: window, isSuppressed: store.checkoutBranchPreferences.dontConfirmDeleteUnmerged) {
            var preferences = store.checkoutBranchPreferences
            preferences.dontConfirmDeleteUnmerged = true
            store.saveCheckoutBranchPreferences(preferences)
        }
    }

    static func confirmDeleteLinkedWorktrees(_ candidates: [RepositoryBranchDeletionCandidate], window: NSWindow) async -> Bool {
        let branches = candidates.compactMap { candidate in
            candidate.worktreePath.map { "• \(candidate.name)  →  \($0)" }
        }.joined(separator: "\n")
        return await confirm(question(
            "This action cannot be undone.",
            "The following branches are checked out in worktrees and cannot be deleted directly:\n\n\(branches)\n\nDo you want to delete the worktrees and branches together?",
            defaultNo: true
        ), window: window)
    }

    static func confirmBranchCheckout(_ name: String, window: NSWindow) async -> Bool {
        await confirm(question("Confirm checkout", "Are you sure you want to check out branch \"\(name)\"?"), window: window)
    }

    static func confirmNonFastForwardReset(branch: String, mergeBase: ObjectID?, window: NSWindow) async -> Bool {
        await confirm(question(
            "Reset branch",
            "You are going to reset the “\(branch)” branch to a new location discarding ALL the commited changes since the \(mergeBase?.shortString ?? "merge base") revision.\n\nAre you sure?"
        ), window: window)
    }

    static func confirmUpdateSubmodules(window: NSWindow) async -> Bool {
        let alert = question(
            "Update submodules on checkout?",
            "Since this repository has submodules, it's necessary to update them on every checkout.\n\nThis will just checkout on the submodule the commit determined by the superproject."
        )
        alert.alertStyle = .informational
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Remember choice"
        let update = await confirm(alert, window: window)
        if alert.suppressionButton?.state == .on { AppSettingsStore.shared.rememberUpdateSubmodulesOnCheckout(update) }
        return update
    }

    static func offerSubmoduleUpdate(
        source: any RepositoryCheckoutBranchDataSource,
        window: NSWindow,
        asksToInitialize: Bool = false,
        onRepositoryChanged: (RevisionID?) -> Void
    ) async {
        guard let submodules = try? await source.loadRepositoryState().navigation.submodules, !submodules.isEmpty else { return }
        let update: Bool
        if let preference = AppSettingsStore.shared.effectiveUpdateSubmodulesOnCheckout {
            update = preference
        } else if asksToInitialize, submodules.contains(where: { $0.state == .uninitialized }) {
            update = await confirm(question(
                "Submodules",
                "The pulled has submodules configured.\nDo you want to initialize the submodules?\nThis will initialize and update all submodules recursive."
            ), window: window)
        } else {
            update = await confirmUpdateSubmodules(window: window)
        }
        guard update else { return }
        do {
            onRepositoryChanged(try await source.updateSubmodulesAfterCheckout().selectedCommitID)
        } catch is CancellationError {
            return
        } catch {
            await showError(error, title: "Update submodules", window: window)
        }
    }

    static func reapplyPullStash(
        source: any RepositoryPullingDataSource,
        window: NSWindow,
        scriptHooks: ApplicationScriptHooks?,
        onRepositoryChanged: (RevisionID?) -> Void
    ) async {
        let settings = AppSettingsStore.shared
        let shouldPop: Bool
        switch settings.pullPreferences.autoPopStash {
        case .always: shouldPop = true
        case .never: shouldPop = false
        case .ask:
            let (answer, remembered) = await askToReapplyStash(window: window)
            shouldPop = answer.shouldApply
            if let remembered {
                var preferences = settings.pullPreferences
                preferences.autoPopStash = remembered ? .always : .never
                settings.savePullPreferences(preferences)
            }
        }
        guard shouldPop else { return }
        do {
            let result = try await MutationProcessDialog.perform(source: source, window: window) { try await source.popStash(nil) }
            onRepositoryChanged(result.selectedCommitID)
            if case .conflicts = result.outcome,
               await WorkflowManagementDialogs.handleMergeConflicts(source: source, window: window, offerCommit: false, scriptHooks: scriptHooks) {
                onRepositoryChanged(result.selectedCommitID)
            }
        } catch {
            await showError(error, title: "Auto stash", window: window)
        }
    }

    static func askToReapplyStash(window: NSWindow) async -> (answer: StashReapplyAnswer, remembered: Bool?) {
        let alert = question("Auto stash", "Apply stashed items to working directory again?")
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = dontShowAgain
        let answer = StashReapplyAnswer(await begin(alert: alert, for: window))
        return (answer, answer.rememberedChoice(remember: alert.suppressionButton?.state == .on))
    }

    static func question(_ heading: String, _ text: String, defaultNo: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = heading
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        if defaultNo {
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[1].keyEquivalent = "\r"
        }
        return alert
    }

    static func confirm(_ alert: NSAlert, window: NSWindow) async -> Bool {
        await begin(alert: alert, for: window) == .alertFirstButtonReturn
    }

    static func confirmAbortCherryPick(window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Abort cherry-pick?"
        alert.informativeText = "Git will restore the state from before the current cherry-pick. Commits completed earlier in a multi-selection remain applied."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Abort")
        alert.addButton(withTitle: "Cancel")
        return await begin(alert: alert, for: window) == .alertFirstButtonReturn
    }

    static func confirmResolveUnresolvedConflicts(window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Merge conflicts"
        alert.informativeText = "There are unresolved merge conflicts, solve conflicts now?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        return await confirmSuppressible(alert, window: window, suppressedBy: \.dontConfirmResolveConflicts)
    }

    static func confirmRebaseOnSelected(interactive: Bool, window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.messageText = interactive ? "Rebase branch interactively." : "Rebase branch."
        alert.informativeText = "Are you sure you want to rebase? This action will rewrite commit history."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        return await confirmSuppressible(alert, window: window, suppressedBy: \.dontConfirmRebase)
    }

    static func nativeInteractiveRebaseRequest(
        target: Commit?,
        upstream: String,
        todo: String,
        initialActions: [ObjectID: RepositoryRebaseTodoAction],
        autoStash: Bool,
        autoSquash: Bool,
        rebaseMerges: Bool,
        updateRefs: Bool?,
        onto: String?,
        from: String?,
        branch: String?,
        window: NSWindow
    ) async -> RepositoryInteractiveRebaseRequest? {
        let prepared = todo.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = String(raw)
            let fields = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { return line }
            let commitID = String(fields[1])
            guard let action = initialActions.first(where: { key, _ in
                key.string.hasPrefix(commitID) || commitID.hasPrefix(key.string)
            })?.value else { return line }
            let subject = fields.count > 2 ? String(fields[2]) : ""
            let command: String
            let rewrittenSubject: String
            switch action {
            case .pick: command = "pick"; rewrittenSubject = subject
            case .reword(let message): command = "reword"; rewrittenSubject = message
            case .edit: command = "edit"; rewrittenSubject = subject
            case .squash: command = "squash"; rewrittenSubject = subject
            case .fixup: command = "fixup"; rewrittenSubject = subject
            case .drop: command = "drop"; rewrittenSubject = subject
            }
            return "\(command) \(commitID) \(rewrittenSubject.replacingOccurrences(of: "\n", with: " "))"
        }.joined(separator: "\n")
        let (scroll, textView) = nativeRebaseTodoEditor()
        let alert = NSAlert()
        alert.messageText = "Interactive rebase"
        alert.informativeText = "Edit Git’s rebase todo for \(target.map { "\($0.shortID): \($0.subject)" } ?? upstream). Reorder lines or use pick, reword, edit, squash, fixup, and drop. For reword, replace the subject on that line with the new message."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Start rebase")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = scroll
        guard await begin(alert: alert, for: window, onPresented: { showRebaseTodo(prepared, in: textView) }) == .alertFirstButtonReturn else { return nil }
        return RepositoryInteractiveRebaseRequest(
            upstream: upstream,
            items: [],
            autoStash: autoStash,
            autoSquash: autoSquash,
            rebaseMerges: rebaseMerges,
            updateRefs: updateRefs,
            onto: onto,
            from: from,
            branch: branch,
            nativeTodo: textView.string
        )
    }

    static func editNativeRebaseTodoRequest(todo: String, window: NSWindow) async -> String? {
        let (scroll, textView) = nativeRebaseTodoEditor()
        let alert = NSAlert()
        alert.messageText = "Edit rebase todo"
        alert.informativeText = "Edit the remaining native Git todo. Merge labels, resets, merges, and update-ref directives are preserved."
        alert.addButton(withTitle: "Save todo")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = scroll
        guard await begin(alert: alert, for: window, onPresented: { showRebaseTodo(todo, in: textView) }) == .alertFirstButtonReturn else { return nil }
        return textView.string
    }

    static let dontShowAgain = "Don't show me this message again"

    static func confirmSuppressible(_ alert: NSAlert, window: NSWindow?,
                                    suppressedBy key: WritableKeyPath<ConfirmationPreferences, Bool>,
                                    store: AppSettingsStore? = nil) async -> Bool {
        let store = store ?? .shared
        return await confirmSuppressible(alert, window: window, isSuppressed: store.confirmationPreferences[keyPath: key]) {
            var preferences = store.confirmationPreferences
            preferences[keyPath: key] = true
            store.saveConfirmationPreferences(preferences)
        }
    }

    static func confirmSuppressible(_ alert: NSAlert, window: NSWindow?, isSuppressed: Bool, suppress: () -> Void) async -> Bool {
        if isSuppressed { return true }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = dontShowAgain
        let response: NSApplication.ModalResponse
        if let window { response = await begin(alert: alert, for: window) } else { response = alert.runModal() }
        if alert.suppressionButton?.state == .on { suppress() }
        return response == .alertFirstButtonReturn
    }

    private static func begin(alert: NSAlert, for window: NSWindow, onPresented: () -> Void = {}) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            onPresented()
        }
    }

    private static func showRebaseTodo(_ text: String, in textView: NSTextView) {
        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
    }

    private static func nativeRebaseTodoEditor() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 430))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView(frame: scroll.contentView.bounds)
        textView.font = AppSettingsStore.shared.fontPreferences.font(.monospace, fallback: .monospacedSystemFont(ofSize: 12, weight: .regular))
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = false
        scroll.documentView = textView
        return (scroll, textView)
    }

}
