import AppKit
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @MainActor
    @Suite("Branch workflows")
    enum BranchWorkflowTests {
        @MainActor
        private final class Session {
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            let coordinator: CheckoutBranchWorkflowCoordinator
            let context: RepositoryBranchContext
            let head: Commit
            var finished: Bool?

            init(_ repository: URL, hooks: ApplicationScriptHooks? = nil) async throws {
                let module = GitRepositoryModule(repositoryURL: repository)
                context = try await module.loadRepositoryState().branchContext
                head = try await module.comparisonTarget("HEAD")
                owner.isReleasedWhenClosed = false
                owner.orderFront(nil)
                coordinator = CheckoutBranchWorkflowCoordinator(
                    source: module, stashSource: module, pullSource: module, context: context, revisions: [head], owner: owner,
                    onRepositoryChanged: { _ in }, onStatus: { _ in }, onConflicts: {}, onMerge: { _ in }, onRebase: { _ in })
                coordinator.scriptHooks = hooks
            }

            func local(_ name: String) throws -> Branch {
                try #require(context.branches.first { !$0.isRemote && $0.name == name })
            }

            func controls<T: NSView>(_ type: T.Type, in window: NSWindow) -> [T] {
                DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? T }
            }

            func press(_ title: String, in window: NSWindow) throws {
                try #require(controls(NSButton.self, in: window).first { $0.title == title && $0.isEnabled }, "\(title) in \(window.title)").performClick(nil)
            }

            func dialog(_ title: String) async throws -> NSWindow {
                try await BranchWorkflowTests.wait("\(title) opens") { self.owner.attachedSheet?.title == title }
                return try #require(owner.attachedSheet)
            }

            func closeFailedProcess(over dialog: NSWindow, button: String) async throws {
                try await BranchWorkflowTests.wait("git failure is shown over \(dialog.title)") {
                    dialog.attachedSheet.map { self.controls(NSButton.self, in: $0).contains { $0.title == "OK" && $0.isEnabled } } ?? false
                }
                try press("OK", in: #require(dialog.attachedSheet))
                try await BranchWorkflowTests.wait("\(dialog.title) can be used again") {
                    dialog.attachedSheet == nil && self.controls(NSButton.self, in: dialog).contains { $0.title == button && $0.isEnabled }
                }
                #expect(owner.attachedSheet === dialog && finished == nil, "\(dialog.title) stays open after a failure")
            }

            func waitForEnd() async throws {
                try await BranchWorkflowTests.wait("workflow ends") {
                    for sheet in [self.owner.attachedSheet, self.owner.attachedSheet?.attachedSheet].compactMap({ $0 }) {
                        if self.controls(NSButton.self, in: sheet).contains(where: { $0.title == "Keep dialog open" }) {
                            self.controls(NSButton.self, in: sheet).first { $0.title == "OK" && $0.isEnabled }?.performClick(nil)
                        }
                    }
                    return self.finished != nil && self.owner.attachedSheet == nil
                }
            }
        }

        private static func wait(_ message: String, seconds: Double = 15, until condition: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
            while try !condition() {
                try #require(ContinuousClock.now < deadline, Comment(rawValue: message))
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        private static func repository(_ fixture: PullGitFixture) throws -> URL {
            let repository = try fixture.clone(named: "Branches")
            try fixture.git(["checkout", "-q", "-b", "topic"], in: repository)
            try fixture.commit("topic\n", path: "shared.txt", message: "Topic", in: repository)
            try fixture.git(["checkout", "-q", "main"], in: repository)
            return repository
        }

        @Test("A refused checkout keeps the dialog") private static func refusedCheckout() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            try fixture.write("dirty\n", to: repository.appendingPathComponent("shared.txt"))
            let store = AppSettingsStore.shared
            let saved = store.checkoutBranchPreferences
            defer { store.saveCheckoutBranchPreferences(saved) }
            var preferences = saved
            preferences.alwaysShowDialog = true
            preferences.checkForUncommittedChanges = true
            preferences.localChangesAction = .keep
            store.saveCheckoutBranchPreferences(preferences)
            let session = try await Session(repository)
            defer { session.owner.close() }
            session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Checkout branch")
            try session.press("Checkout", in: dialog)
            try await session.closeFailedProcess(over: dialog, button: "Checkout")
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix("main"))
            let reset = try #require(session.controls(NSButton.self, in: dialog).first { $0.title == "Reset" })
            reset.performClick(nil)
            try session.press("Checkout", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == true)
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix("topic"), "the second choice is used")
        }

        @Test("Conflicts from the restored stash are offered before the after script", arguments: [PullAutoPopPreference.always, .ask]) private static func stashConflictsBeforeAfterScript(reapply: PullAutoPopPreference) async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            try fixture.write("dirty\n", to: repository.appendingPathComponent("shared.txt"))
            let store = AppSettingsStore.shared
            let savedCheckout = store.checkoutBranchPreferences
            defer { store.saveCheckoutBranchPreferences(savedCheckout) }
            var preferences = savedCheckout
            preferences.alwaysShowDialog = false
            preferences.useDefaultLocalChangesAction = true
            preferences.checkForUncommittedChanges = true
            preferences.localChangesAction = .stash
            preferences.autoPopStash = reapply
            store.saveCheckoutBranchPreferences(preferences)
            var events: [ScriptEvent] = []
            let session = try await Session(repository, hooks: ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return true }))
            defer { session.owner.close() }
            session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            func asksAboutConflicts() -> Bool {
                session.owner.attachedSheet.map { session.controls(NSTextField.self, in: $0).contains { $0.stringValue.contains("unresolved merge conflicts") } } ?? false
            }
            try await wait("conflict question opens") {
                if let sheet = session.owner.attachedSheet, !asksAboutConflicts() {
                    session.controls(NSButton.self, in: sheet).first { ["OK", "Yes"].contains($0.title) && $0.isEnabled }?.performClick(nil)
                }
                return asksAboutConflicts() || session.finished != nil
            }
            #expect(asksAboutConflicts(), "the conflicts are offered during the checkout")
            #expect(events == [.beforeCheckout], "the after script waits for the answer")
            if asksAboutConflicts() { try session.press("No", in: #require(session.owner.attachedSheet)) }
            try await session.waitForEnd()
            #expect(events == [.beforeCheckout, .afterCheckout] && session.finished == true)
            #expect(try fixture.git(["ls-files", "-u"], in: repository).contains("shared.txt"), "the conflict is left for later")
        }

        @Test("Changes stashed by a failed checkout come back with the next one") private static func stashedByFailedCheckout() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Stash")
            try fixture.git(["checkout", "-q", "-b", "topic"], in: repository)
            try fixture.commit("tracked\n", path: "new.txt", message: "Topic", in: repository)
            try fixture.git(["checkout", "-q", "main"], in: repository)
            try fixture.write("dirty\n", to: repository.appendingPathComponent("shared.txt"))
            let untracked = repository.appendingPathComponent("new.txt")
            try fixture.write("untracked\n", to: untracked)
            let store = AppSettingsStore.shared
            let savedCheckout = store.checkoutBranchPreferences
            let savedPull = store.pullPreferences
            defer { store.saveCheckoutBranchPreferences(savedCheckout); store.savePullPreferences(savedPull) }
            var preferences = savedCheckout
            preferences.alwaysShowDialog = true
            preferences.localChangesAction = .stash
            preferences.autoPopStash = .always
            store.saveCheckoutBranchPreferences(preferences)
            var pull = savedPull
            pull.includeUntrackedInAutoStash = false
            store.savePullPreferences(pull)
            let session = try await Session(repository)
            defer { session.owner.close() }
            session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Checkout branch")
            try session.press("Checkout", in: dialog)
            try await session.closeFailedProcess(over: dialog, button: "Checkout")
            #expect(try !fixture.git(["stash", "list"], in: repository).isEmpty, "the changes were stashed before Git refused")
            try FileManager.default.removeItem(at: untracked)
            try session.press("Checkout", in: dialog)
            try await session.waitForEnd()
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix("topic"))
            #expect(try fixture.git(["stash", "list"], in: repository).isEmpty)
            #expect(try String(contentsOf: repository.appendingPathComponent("shared.txt"), encoding: .utf8) == "dirty\n")
        }

        @Test("Escape closes the branch dialogs", arguments: ["Rename branch", "Checkout branch"], [true, false]) private static func escapeCloses(title: String, inText: Bool) async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let store = AppSettingsStore.shared
            let saved = store.checkoutBranchPreferences
            defer { store.saveCheckoutBranchPreferences(saved) }
            var preferences = saved
            preferences.alwaysShowDialog = true
            store.saveCheckoutBranchPreferences(preferences)
            let session = try await Session(repository(fixture))
            defer { session.owner.close() }
            if title == "Rename branch" {
                session.coordinator.renameBranch("topic")
            } else {
                session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            }
            let dialog = try await session.dialog(title)
            let focus: NSView = inText
                ? try #require(session.controls(NSTextField.self, in: dialog).first { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor })
                : try #require(session.controls(NSButton.self, in: dialog).first { $0.title == "Cancel" }?.superview)
            dialog.makeFirstResponder(inText ? focus : nil)
            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: dialog.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            dialog.sendEvent(escape)
            try await wait("\(title) closes", seconds: 3) { session.owner.attachedSheet == nil }
        }

        @Test("A stash that cannot be restored does not undo the checkout") private static func failedStashRestore() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Stash restore")
            try fixture.git(["checkout", "-q", "-b", "topic"], in: repository)
            try fixture.commit("tracked\n", path: "new.txt", message: "Topic", in: repository)
            try fixture.git(["checkout", "-q", "main"], in: repository)
            try fixture.write("untracked\n", to: repository.appendingPathComponent("new.txt"))
            let store = AppSettingsStore.shared
            let savedCheckout = store.checkoutBranchPreferences
            let savedPull = store.pullPreferences
            defer { store.saveCheckoutBranchPreferences(savedCheckout); store.savePullPreferences(savedPull) }
            var preferences = savedCheckout
            preferences.alwaysShowDialog = true
            preferences.localChangesAction = .stash
            preferences.autoPopStash = .always
            store.saveCheckoutBranchPreferences(preferences)
            var pull = savedPull
            pull.includeUntrackedInAutoStash = true
            store.savePullPreferences(pull)
            var events: [ScriptEvent] = []
            let session = try await Session(repository, hooks: ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return true }))
            defer { session.owner.close() }
            session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Checkout branch")
            try session.press("Checkout", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == true && events == [.beforeCheckout, .afterCheckout], "the checkout counts as done")
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix("topic"))
            #expect(try fixture.git(["stash", "list"], in: repository).split(separator: "\n").count == 1, "the stash is kept")
        }

        @Test("A failed revision checkout closes and runs the after script") private static func failedRevisionCheckout() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            try fixture.write("dirty\n", to: repository.appendingPathComponent("shared.txt"))
            var events: [ScriptEvent] = []
            let hooks = ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return true })
            let session = try await Session(repository, hooks: hooks)
            defer { session.owner.close() }
            let topic = try await GitRepositoryModule(repositoryURL: repository).loadedTarget("topic")
            session.coordinator.checkoutRevision(topic, onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Checkout revision")
            try session.press("Checkout", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == true && events == [.beforeCheckout, .afterCheckout])
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix("main"), "Git refused the checkout")
        }

        @Test("Merge follows Always show advanced options", arguments: [true, false]) private static func mergeAdvancedOptions(_ always: Bool) async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let store = AppSettingsStore.shared
            let saved = store.pushPreferences
            defer { store.savePushPreferences(saved) }
            var preferences = saved
            preferences.showAdvancedOptions = always
            store.savePushPreferences(preferences)
            let module = GitRepositoryModule(repositoryURL: try repository(fixture))
            let state = try await module.loadRepositoryState()
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            owner.isReleasedWhenClosed = false
            defer { owner.close() }
            let merge = MergeDialog.present(
                source: module, context: state.mergeContext, initialTarget: "topic", owner: owner, onRepositoryChanged: { _ in }, onClose: {})
            defer { merge.close() }
            let buttons = DialogBehaviorTests.allSubviews(try #require(merge.window?.contentView)).compactMap { $0 as? NSButton }
            let squash = try #require(buttons.first { $0.title == "Squash commits" })
            #expect(squash.isHiddenOrHasHiddenAncestor == !always)
            #expect((buttons.first { $0.title == "Show advanced options" }?.state == .on) == always)
        }

        @Test("A failed creation keeps the typed name") private static func failedCreation() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            let session = try await Session(repository)
            defer { session.owner.close() }
            session.coordinator.createBranch(sourceRevision: session.head, suggestedPrefix: "topic/child", onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Create branch")
            let name = try #require(session.controls(NSTextField.self, in: dialog).first { $0.isEditable && $0.stringValue == "topic/child" })
            try session.press("Create branch", in: dialog)
            try await session.closeFailedProcess(over: dialog, button: "Create branch")
            #expect(name.stringValue == "topic/child")
            dialog.makeFirstResponder(nil)
            name.stringValue = "other"
            try session.press("Create branch", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == true)
            #expect(try fixture.git(["branch", "--list", "other"], in: repository).contains("other"))
        }

        @Test("A failed submodule update does not undo a finished command", arguments: ["Create branch", "Checkout branch"])
        private static func failedSubmoduleUpdate(_ title: String) async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            let missing = repository.deletingLastPathComponent().appendingPathComponent("missing.git").path
            let head = try fixture.git(["rev-parse", "topic"], in: repository).trimmingCharacters(in: .whitespacesAndNewlines)
            for branch in ["main", "topic"] {
                try fixture.git(["checkout", "-q", branch], in: repository)
                try fixture.git(["config", "-f", ".gitmodules", "submodule.child.path", "child"], in: repository)
                try fixture.git(["config", "-f", ".gitmodules", "submodule.child.url", missing], in: repository)
                try fixture.git(["add", ".gitmodules"], in: repository)
                try fixture.git(["update-index", "--add", "--cacheinfo", "160000,\(head),child"], in: repository)
                try fixture.git(["commit", "-q", "-m", "Submodule on \(branch)"], in: repository)
            }
            try fixture.git(["checkout", "-q", "main"], in: repository)
            let store = AppSettingsStore.shared
            let saved = store.checkoutBranchPreferences
            defer { store.saveCheckoutBranchPreferences(saved) }
            var preferences = saved
            preferences.alwaysShowDialog = true
            preferences.updateSubmodulesOnCheckout = true
            store.saveCheckoutBranchPreferences(preferences)
            let session = try await Session(repository)
            defer { session.owner.close() }
            let creates = title == "Create branch"
            if creates {
                let module = GitRepositoryModule(repositoryURL: repository)
                _ = try await module.loadRepositoryState()
                let topic = try await module.comparisonTarget("topic")
                session.coordinator.createBranch(sourceRevision: topic, suggestedPrefix: "child", onFinished: { session.finished = $0 })
            } else {
                session.coordinator.checkoutBranch(initialTarget: .local(try session.local("topic")), onFinished: { session.finished = $0 })
            }
            let dialog = try await session.dialog(title)
            try session.press(creates ? "Create branch" : "Checkout", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == true, "the finished command counts as done")
            #expect(try fixture.git(["branch", "--show-current"], in: repository).hasPrefix(creates ? "child" : "topic"))
        }

        @Test("A failed rename keeps the typed name") private static func failedRename() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            let session = try await Session(repository)
            defer { session.owner.close() }
            session.coordinator.renameBranch("topic")
            let dialog = try await session.dialog("Rename branch")
            let name = try #require(session.controls(NSTextField.self, in: dialog).first { $0.isEditable })
            name.stringValue = "main/child"
            try session.press("Rename", in: dialog)
            try await session.closeFailedProcess(over: dialog, button: "Rename")
            name.stringValue = "renamed"
            session.finished = true
            try session.press("Rename", in: dialog)
            try await session.waitForEnd()
            #expect(try fixture.git(["branch", "--list", "renamed"], in: repository).contains("renamed"))
        }

        @Test("Refusing the before checkout script") private static func refusedScript() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try repository(fixture)
            var events: [ScriptEvent] = []
            let hooks = ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return false })
            let session = try await Session(repository, hooks: hooks)
            defer { session.owner.close() }
            session.coordinator.checkoutRevision(session.head, onFinished: { session.finished = $0 })
            let dialog = try await session.dialog("Checkout revision")
            try session.press("Checkout", in: dialog)
            try await wait("script runs") { !events.isEmpty }
            try await wait("the dialog can be used again") {
                session.controls(NSButton.self, in: dialog).contains { $0.title == "Checkout" && $0.isEnabled }
            }
            #expect(session.owner.attachedSheet === dialog && session.finished == nil, "Checkout revision stays open")
            try session.press("Cancel", in: dialog)
            try await session.waitForEnd()
            #expect(session.finished == false && events == [.beforeCheckout])
        }

        @Test("Fetching a remote branch runs the fetch scripts") private static func fetchScripts() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            var events: [ScriptEvent] = []
            let hooks = ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return true })
            let session = try await Session(repository(fixture), hooks: hooks)
            defer { session.owner.close() }
            let remote = try #require(session.context.remotes.first { $0.name == "origin" }?.branches.first { $0.name == "main" })
            session.coordinator.fetchRemoteBranch(remote, then: .none)
            session.finished = true
            _ = try await session.dialog("Fetch")
            try await session.waitForEnd()
            try await wait("scripts run", seconds: 3) { events == [.beforeFetch, .afterFetch] }
        }

        @Test("A revert left uncommitted keeps the selected commits") private static func selectionAfterRevert() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            for name in ["one", "two", "three"] {
                try fixture.write("\(name).txt", "\(name)\n")
                try fixture.commitAll(name)
            }
            let browser = RepositoryBrowserViewController(repositoryModule: GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit()))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = browser
            window.makeKeyAndOrderFront(nil)
            defer { browser.viewWillDisappear(); window.close() }
            func controllers(_ root: NSViewController) -> [NSViewController] { [root] + root.children.flatMap(controllers) }
            func buttons() -> [NSButton] {
                window.attachedSheet?.contentView.map { DialogBehaviorTests.allSubviews($0).compactMap { $0 as? NSButton } } ?? []
            }
            let grid = try #require(controllers(browser).compactMap { $0 as? RevisionGridViewController }.first)
            try await wait("history loads") { !grid.isShowingLoading && browser.revisions.contains { $0.subject == "one" } }
            let one = try #require(browser.revisions.first { $0.subject == "one" })
            let two = try #require(browser.revisions.first { $0.subject == "two" })
            grid.selectCommits(ids: [two.id, one.id])
            try await wait("two commits are selected") { Set(grid.selectedRevisionIDsBySelectionOrder) == [one.id, two.id] }

            browser.uiCommands.startRevert([two])
            try await wait("the dialog opens") { buttons().contains { $0.title == "Revert this commit" && $0.isEnabled } }
            let automatic = try #require(buttons().first { $0.title == "Automatically create a commit" })
            if automatic.state == .on { automatic.performClick(nil) }
            try #require(buttons().first { $0.title == "Revert this commit" }).performClick(nil)
            try await wait("the revert is staged and shown") {
                buttons().first { $0.title == "OK" && $0.isEnabled }?.performClick(nil)
                return window.attachedSheet == nil && !grid.isShowingLoading && browser.repositoryStatus?.workingDirectoryChangeCount != nil
                    && ((try? fixture.git(["diff", "--cached", "--name-only"])) ?? "") == "two.txt\n" && !grid.selectedRevisionIDsBySelectionOrder.isEmpty
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            #expect(Set(grid.selectedRevisionIDsBySelectionOrder) == [one.id, two.id], "HEAD did not move, so the selection stays")

            #expect(BrowserCommandAvailability.shared.canDeleteTag, "Delete tag does not depend on there being tags")
            browser.uiCommands.startDeleteTag()
            try await wait("Delete tag opens without tags", seconds: 5) { buttons().contains { $0.title == "Delete" } }
            buttons().first { $0.title == "Cancel" }?.performClick(nil)
            try await wait("Delete tag closes") { window.attachedSheet == nil }
        }

        @Test("Several cherry-picks and reverts go on after Git refuses one") private static func sequenceAfterFailure() async throws {
            let store = AppSettingsStore.shared
            let saved = store.cherryPickPreferences
            defer { store.saveCherryPickPreferences(saved) }
            store.saveCherryPickPreferences(CherryPickPreferences(automaticallyCommit: true, addReference: false))
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            _ = try fixture.git(["config", "core.editor", "true"])
            try fixture.write("shared.txt", "base\n")
            try fixture.commitAll("base")
            _ = try fixture.git(["branch", "-M", "main"])
            _ = try fixture.git(["checkout", "-q", "-b", "topic"])
            try fixture.write("shared.txt", "changed\n")
            try fixture.commitAll("one")
            try fixture.write("two.txt", "two\n")
            try fixture.commitAll("two")
            _ = try fixture.git(["checkout", "-q", "main"])
            try fixture.write("shared.txt", "changed\n")
            try fixture.commitAll("same change")
            let browser = RepositoryBrowserViewController(repositoryModule: GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit()))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = browser
            window.makeKeyAndOrderFront(nil)
            defer { browser.viewWillDisappear(); window.close() }
            func buttons(_ sheet: NSWindow?) -> [NSButton] {
                sheet?.contentView.map { DialogBehaviorTests.allSubviews($0).compactMap { $0 as? NSButton } } ?? []
            }
            func press(_ title: String) throws {
                try #require(buttons(window.attachedSheet).first { $0.title == title && $0.isEnabled }, "\(title)").performClick(nil)
            }
            func dialog(_ button: String, after previous: NSWindow?) async throws -> NSWindow {
                try await wait("\(button) dialog opens") {
                    let sheet = window.attachedSheet
                    if buttons(sheet).contains(where: { $0.title == "Keep dialog open" }) {
                        buttons(sheet).first { $0.title == "OK" && $0.isEnabled }?.performClick(nil)
                    }
                    return sheet !== previous && buttons(sheet).contains { $0.title == button && $0.isEnabled }
                }
                return try #require(window.attachedSheet)
            }
            func subjects() throws -> [String] {
                try fixture.git(["log", "--format=%s"]).split(separator: "\n").map(String.init)
            }
            func commits(_ subjects: [String]) async throws -> [Commit] {
                try await wait("\(subjects) are listed") { subjects.allSatisfy { subject in browser.revisions.contains { $0.subject == subject } } }
                return subjects.compactMap { subject in browser.revisions.first { $0.subject == subject } }
            }
            func settle() async throws {
                try await wait("the workflow ends") {
                    buttons(window.attachedSheet).first { $0.title == "OK" && $0.isEnabled }?.performClick(nil)
                    return window.attachedSheet == nil
                }
            }

            browser.uiCommands.startCherryPick(try await commits(["two", "one"]))
            let firstPick = try await dialog("Cherry pick", after: nil)
            try press("Cherry pick")
            _ = try await dialog("Cherry pick", after: firstPick)
            try press("Cherry pick")
            try await wait("the second commit is picked") { try subjects().first == "two" }
            try await settle()
            #expect(try subjects() == ["two", "same change", "base"], "the commit already applied is left out")

            _ = try fixture.git(["revert", "--no-edit", "HEAD"])
            browser.uiCommands.startRevert(Array(try await commits(["two", "same change"])))
            let firstRevert = try await dialog("Revert this commit", after: nil)
            try press("Automatically create a commit")
            try press("Revert this commit")
            let secondRevert = try await dialog("Revert this commit", after: firstRevert)
            try press("Abort")
            try await wait("the second revert is cancelled") { window.attachedSheet !== secondRevert }
            try await settle()

            browser.uiCommands.startRevert(Array(try await commits(["two", "same change"])))
            let cancelled = try await dialog("Revert this commit", after: nil)
            try press("Abort")
            _ = try await dialog("Revert this commit", after: cancelled)
            try press("Automatically create a commit")
            try press("Revert this commit")
            try await wait("the other commit is reverted") { try subjects().first == "Revert \"same change\"" }
            try await settle()
        }
    }
}

private extension GitRepositoryModule {
    func loadedTarget(_ name: String) async throws -> Commit {
        _ = try await loadRepositoryState()
        return try await comparisonTarget(name)
    }
}
