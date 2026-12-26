import AppKit
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @MainActor
    @Suite("Pull and Push windows")
    enum PullWindowTests {
        @MainActor
        private final class Session {
            let window: NSWindow
            var completed: Bool?

            init(
                _ module: GitRepositoryModule, action: NetworkDialogInitialAction, immediately: Bool = false,
                remoteBranch: String? = nil, hooks: ApplicationScriptHooks? = nil
            ) async throws {
                let context = try await module.loadRepositoryState().networkContext
                var report: ((Bool) -> Void)?
                let controller = ApplicationShellDialogs.presentPullWindow(
                    initialAction: action, executeImmediately: immediately, initialRemoteBranch: remoteBranch, context: context, source: module,
                    onManageRemotes: { _, _ in }, scriptHooks: hooks, onRepositoryChanged: { _ in }, onClose: {}, onCompletion: { report?($0) })
                window = try #require(controller.window)
                report = { [weak self] in self?.completed = $0 }
            }

            func views<T: NSView>(_ type: T.Type) -> [T] {
                DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? T }
            }

            func combo(_ name: String) throws -> NSComboBox {
                try #require(views(NSComboBox.self).first { $0.accessibilityIdentifier() == "Pull.\(name)" })
            }

            func press(_ title: String) {
                views(NSButton.self).first { ($0.accessibilityLabel() ?? $0.title) == title || $0.title == title }?.performClick(nil)
            }

            func answer(_ title: String) throws {
                let sheet = try #require(window.attachedSheet)
                try #require(DialogBehaviorTests.allSubviews(sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == title }).performClick(nil)
            }

            func sheetText() -> String {
                guard let content = window.attachedSheet?.contentView else { return "" }
                return DialogBehaviorTests.allSubviews(content).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n")
            }
        }

        @Test("A long output line does not widen the process window") private static func longOutputKeepsProcessWidth() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            _ = try fixture.git(["commit", "--allow-empty", "-q", "-m", "base"])
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
            owner.isReleasedWhenClosed = false
            owner.orderFront(nil)
            defer { owner.close() }
            let name = String(repeating: "missing-remote-", count: 16)
            let run = Task { await PullProcessDialog.runPrune(remote: name, source: module, parent: owner) }
            func button() -> NSButton? {
                owner.attachedSheet.flatMap { sheet in
                    DialogBehaviorTests.allSubviews(sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "OK" && $0.isEnabled }
                }
            }
            try await RepositoryWorkflowTests.waitUntil("prune fails") { button() != nil }
            let sheet = try #require(owner.attachedSheet)
            sheet.contentView?.layoutSubtreeIfNeeded()
            #expect(sheet.frame.width < 720, "\(sheet.frame.width)")
            button()?.performClick(nil)
            _ = await run.value
        }

        @Test("The help picture follows the chosen action") private static func helpPictureFollowsTheChosenAction() {
            let first = NSImage(size: NSSize(width: 4, height: 4)), second = NSImage(size: NSSize(width: 4, height: 4))
            let hover = NSImage(size: NSSize(width: 4, height: 4))
            let view = PullHelpImageView()
            view.setImages(primary: first, alternate: nil)
            #expect(view.image === first)
            view.setImages(primary: second, alternate: hover)
            #expect(view.image === second)
            view.setImages(primary: first, alternate: nil)
            #expect(view.image === first)
        }

        private static func wait(_ message: String, seconds: Double = 30, until condition: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
            while try !condition() {
                try #require(ContinuousClock.now < deadline, Comment(rawValue: message))
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        private static func module(_ repository: URL) async throws -> GitRepositoryModule {
            let module = GitRepositoryModule(repositoryURL: repository)
            _ = try await module.loadRepositoryState()
            return module
        }

        @Test("Typed input survives a reload") private static func typedInputSurvivesReload() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let session = try await Session(module(fixture.clone(named: "Typed input")), action: .fetch)
            defer { session.window.close() }
            let branch = try session.combo("RemoteBranch")
            try await wait("known branches load") { branch.objectValues.contains { $0 as? String == "origin-only" } }
            #expect(!CommandLog.shared.snapshot().contains { $0.directory.contains("Typed input") && $0.arguments.contains("ls-remote") }, "opening the window does not contact the remote")
            branch.stringValue = "refs/notes/typed"
            let delegate = try #require(session.window.delegate)
            let notification = Notification(name: NSWindow.didBecomeKeyNotification, object: session.window)
            delegate.windowDidBecomeKey?(notification)
            delegate.windowDidBecomeKey?(notification)
            try await Task.sleep(for: .seconds(1.5))
            #expect(branch.stringValue == "refs/notes/typed", "returning to the window keeps the typed remote branch")

            session.press("URL")
            let url = try session.combo("URL")
            url.stringValue = "/somewhere/else.git"
            branch.stringValue = "topic"
            delegate.windowDidBecomeKey?(notification)
            try await Task.sleep(for: .seconds(1.5))
            #expect(url.stringValue == "/somewhere/else.git", "returning to the window keeps the typed URL")
            #expect(branch.stringValue == "topic", "returning to the window keeps the branch for the URL")
        }

        @Test("Refusing a before script keeps the window") private static func refusedScriptKeepsWindow() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Refused script")
            try fixture.write("dirty\n", to: repository.appendingPathComponent("shared.txt"))
            let settings = AppSettingsStore.shared
            let saved = settings.pullPreferences
            var preferences = saved
            preferences.autoStash = true
            settings.savePullPreferences(preferences)
            defer { settings.savePullPreferences(saved) }
            var events: [ScriptEvent] = []
            let hooks = ApplicationScriptHooks(begin: {}, end: {}, run: { events.append($0); return false })
            let session = try await Session(module(repository), action: .merge, immediately: true, hooks: hooks)
            defer { session.window.close() }
            try await wait("script runs") { !events.isEmpty }
            try await Task.sleep(for: .seconds(1.5))
            #expect(events == [.beforePull], "nothing runs after the refused script")
            #expect(session.window.isVisible && session.completed == nil && session.window.attachedSheet == nil, "the Pull window stays open for changes")
            #expect(try fixture.git(["stash", "list"], in: repository).isEmpty, "nothing is stashed before the scripts agree")
            #expect(try fixture.git(["status", "--porcelain"], in: repository).contains("shared.txt"), "the changes stay in place")
        }

        @Test("Cancelling a question closes the window") private static func cancelledQuestionClosesWindow() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let detached = try fixture.clone(named: "Detached")
            try fixture.git(["checkout", "-q", "--detach"], in: detached)
            let session = try await Session(module(detached), action: .merge, immediately: true)
            defer { session.window.close() }
            try await wait("detached question") { session.sheetText().contains("You are not working on a branch") }
            try session.answer("Cancel")
            try await wait("window closes after Cancel", seconds: 5) { session.completed == false }

            let prune = try await Session(module(fixture.clone(named: "Prune")), action: .fetchPruneAll, immediately: true)
            defer { prune.window.close() }
            try await wait("prune question") { prune.sheetText().contains("Prune remote branches from [ All ]") }
            try prune.answer("No")
            try await wait("window closes after No", seconds: 5) { prune.completed == false }
        }

        @Test("A URL source asks for the remote branch") private static func urlAsksForRemoteBranch() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let session = try await Session(module(fixture.clone(named: "URL source")), action: .merge)
            defer { session.window.close() }
            try await Task.sleep(for: .seconds(1))
            session.press("URL")
            try session.combo("URL").stringValue = fixture.upstreamURL.path
            session.press("Pull")
            try await wait("remote branch question", seconds: 5) { session.sheetText().contains("You didn't specify a remote branch") }
            #expect(session.sheetText().contains(fixture.upstreamURL.path))
            try session.answer("Cancel")
            try await Task.sleep(for: .milliseconds(300))
            #expect(session.window.isVisible, "cancelling this question returns to the window")
        }

        @Test("Fetch and prune names the remote") private static func fetchAndPruneNamesRemote() async throws {
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            owner.isReleasedWhenClosed = false
            owner.orderFront(nil)
            defer { owner.close() }
            let confirmation = Task { await PullProcessDialog.confirmFetchAndPrune(from: "origin", window: owner) }
            try await wait("question opens") { owner.attachedSheet != nil }
            let controls = DialogBehaviorTests.allSubviews(try #require(owner.attachedSheet?.contentView))
            #expect(controls.contains { ($0 as? NSTextField)?.stringValue == "Prune remote branches from origin" })
            controls.compactMap { $0 as? NSButton }.first { $0.title == "No" }?.performClick(nil)
            #expect(await confirmation.value == false)
        }

        @Test("Push choices survive a reload") private static func pushChoicesSurviveReload() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Push choices")
            try fixture.git(["branch", "topic"], in: repository)
            let module = try await module(repository)
            let context = try await module.loadRepositoryState().networkContext
            let controller = PushDialog.present(
                source: module, context: context, initialBranch: "main", initialForceWithLease: true,
                onManageRemotes: { _, _ in }, onRepositoryChanged: { _ in }, onClose: {})
            let window = try #require(controller.window)
            defer { window.close() }
            func find<T: NSView>(_ type: T.Type, _ name: String) throws -> T {
                try #require(DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == "Push.\(name)" })
            }
            func reload() async throws {
                let notification = Notification(name: NSWindow.didBecomeKeyNotification, object: window)
                window.delegate?.windowDidBecomeKey?(notification)
                window.delegate?.windowDidBecomeKey?(notification)
                try await Task.sleep(for: .seconds(1.5))
            }
            let tabs = try #require(DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? NSTabView }.first)
            let local = try find(NSComboBox.self, "LocalBranch")
            let remote = try find(NSComboBox.self, "RemoteBranch")
            try await wait("branches load") { local.stringValue == "main" && !remote.stringValue.isEmpty }
            let lease = try find(NSButton.self, "ForceWithLease")
            #expect(lease.state == .on)
            lease.performClick(nil)
            local.stringValue = "topic"
            remote.stringValue = "review/topic"
            try await reload()
            #expect(local.stringValue == "topic" && remote.stringValue == "review/topic", "the chosen branches stay: \(local.stringValue) to \(remote.stringValue)")
            #expect(lease.state == .off, "force with lease stays off")
            func leave(_ combo: NSComboBox) {
                window.delegate?.perform(#selector(NSControlTextEditingDelegate.controlTextDidEndEditing(_:)),
                                         with: Notification(name: NSControl.textDidEndEditingNotification, object: combo))
                if let action = combo.action { NSApp.sendAction(action, to: combo.target, from: combo) }
            }
            let remoteName = try find(NSComboBox.self, "Remote")
            leave(local)
            leave(remoteName)
            #expect(remote.stringValue == "review/topic", "leaving unchanged fields keeps the typed branch: \(remote.stringValue)")
            local.stringValue = "main"
            leave(local)
            #expect(remote.stringValue == "main", "another local branch suggests its own destination")
            local.stringValue = "topic"
            leave(local)

            tabs.selectTabViewItem(withIdentifier: "tags")
            let tag = try find(NSComboBox.self, "Tag")
            let forceTag = try find(NSButton.self, "ForceTag")
            #expect(forceTag.state == .off, "the tag force option follows force with lease")
            tag.stringValue = "fixture-v1"
            try await reload()
            #expect(tag.stringValue == "fixture-v1", "the chosen tag stays")

            tabs.selectTabViewItem(withIdentifier: "multiple")
            let table = try #require(DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? NSTableView }.first { $0.numberOfColumns == 6 })
            try await wait("rows load") { table.numberOfRows > 1 }
            func pushCheck(_ name: String) throws -> NSButton {
                let row = try #require((0..<table.numberOfRows).first { (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue == name })
                return try #require(table.view(atColumn: 3, row: row, makeIfNecessary: true) as? NSButton)
            }
            let mainRow = try #require((0..<table.numberOfRows).first { (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue == "main" })
            #expect((table.view(atColumn: 2, row: mainRow, makeIfNecessary: true) as? NSTextField)?.stringValue == "0↑↓", "a branch in sync with its remote")
            try pushCheck("topic").performClick(nil)
            try await reload()
            #expect(try pushCheck("topic").state == .on && pushCheck("main").state == .off, "the ticked branch stays ticked")

            tabs.selectTabViewItem(withIdentifier: "branches")
            local.stringValue = "main"
            DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "Url" }?.performClick(nil)
            let url = try find(NSComboBox.self, "URL")
            url.stringValue = "/somewhere/else.git"
            try await reload()
            #expect(url.stringValue == "/somewhere/else.git" && local.stringValue == "main", "the typed URL stays")
        }

        @Test("Choosing another push remote shows its URL") private static func pushRemoteChoice() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Remote choice client")
            try fixture.git(["remote", "add", "other", "../elsewhere.git"], in: repository)
            let module = try await module(repository)
            let context = try await module.loadRepositoryState().networkContext
            let controller = PushDialog.present(
                source: module, context: context, onManageRemotes: { _, _ in }, onRepositoryChanged: { _ in }, onClose: {})
            let window = try #require(controller.window)
            defer { window.close() }
            let views = DialogBehaviorTests.allSubviews(window.contentView!)
            let push = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == "Push" })
            try await wait("push is ready") { push.isEnabled }
            let combos = views.compactMap { $0 as? NSComboBox }
            let remote = try #require(combos.first { !$0.isEditable && $0.stringValue == "origin" })
            let original = try fixture.git(["remote", "get-url", "origin"], in: repository).trimmingCharacters(in: .whitespacesAndNewlines)
            let url = try #require(combos.first { $0.stringValue == original })
            remote.selectItem(at: remote.indexOfItem(withObjectValue: "other"))
            try await Task.sleep(for: .milliseconds(50))
            #expect(remote.stringValue == "other" && url.stringValue == "../elsewhere.git", "the chosen remote's URL is shown")
        }

        @Test("A conflicting pull after a rejected push offers to solve it") private static func rejectedPushPullOffersConflicts() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Rejected client")
            let peer = try fixture.clone(named: "Rejected peer")
            try fixture.commit("local\n", path: "shared.txt", message: "Local", in: repository)
            try fixture.commit("remote\n", path: "shared.txt", message: "Remote", in: peer)
            try fixture.git(["push", "origin", "main"], in: peer)
            let settings = AppSettingsStore.shared
            let saved = settings.pushPreferences
            var preferences = saved
            preferences.rejectedAction = .merge
            settings.savePushPreferences(preferences)
            defer { settings.savePushPreferences(saved) }
            let module = try await module(repository)
            let context = try await module.loadRepositoryState().networkContext
            var completed: Bool?
            let controller = PushDialog.present(
                source: module, context: context,
                onManageRemotes: { _, _ in }, onRepositoryChanged: { _ in }, onCompletion: { completed = $0 }, onClose: {})
            let window = try #require(controller.window)
            defer { window.close() }
            let push = try #require(DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "Push" })
            try await wait("push is ready") { push.isEnabled }
            push.performClick(nil)
            func sheets() -> [NSWindow] {
                var found: [NSWindow] = []
                var next = window.attachedSheet
                while let sheet = next { found.append(sheet); next = sheet.attachedSheet }
                return found
            }
            func button(_ title: String, in sheet: NSWindow) -> NSButton? {
                DialogBehaviorTests.allSubviews(sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == title }
            }
            func asksAboutConflicts(_ sheet: NSWindow) -> Bool {
                DialogBehaviorTests.allSubviews(sheet.contentView!).contains { ($0 as? NSTextField)?.stringValue.contains("unresolved merge conflicts") == true }
            }
            try await wait("conflict question opens") {
                if let last = sheets().last, sheets().count > 1, !asksAboutConflicts(last), let ok = button("OK", in: last), ok.isEnabled { ok.performClick(nil) }
                return sheets().contains(where: asksAboutConflicts)
            }
            let question = try #require(sheets().first(where: asksAboutConflicts))
            button("No", in: question)?.performClick(nil)
            try await wait("question closes") { !sheets().contains(where: asksAboutConflicts) }
            #expect(completed == nil, "the push is not retried")
            #expect(try fixture.git(["ls-files", "-u"], in: repository).contains("shared.txt"), "the conflict is left for later")
        }

        @Test("A pull after a rejected push restores the stash before its after scripts") private static func rejectedPushPullRunsScriptsLast() async throws {
            let fixture = try PullGitFixture.make()
            defer { fixture.remove() }
            let repository = try fixture.clone(named: "Script client")
            let peer = try fixture.clone(named: "Script peer")
            try fixture.commit("other\n", path: "other.txt", message: "Local", in: repository)
            try fixture.commit("remote\n", path: "remote.txt", message: "Remote", in: peer)
            try fixture.git(["push", "origin", "main"], in: peer)
            try fixture.write("dirty\n", to: repository.appendingPathComponent("other.txt"))
            let settings = AppSettingsStore.shared
            let savedPush = settings.pushPreferences
            let savedPull = settings.pullPreferences
            var pushPreferences = savedPush
            pushPreferences.rejectedAction = .merge
            settings.savePushPreferences(pushPreferences)
            var pullPreferences = savedPull
            pullPreferences.autoStash = true
            pullPreferences.autoPopStash = .always
            settings.savePullPreferences(pullPreferences)
            defer { settings.savePushPreferences(savedPush); settings.savePullPreferences(savedPull) }
            var events: [ScriptEvent] = []
            var stashesAfterPull: [String] = []
            let hooks = ApplicationScriptHooks(begin: {}, end: {}, run: { event in
                events.append(event)
                if event == .afterFetch || event == .afterPull {
                    stashesAfterPull.append((try? fixture.git(["stash", "list"], in: repository)) ?? "failed")
                }
                return true
            })
            let module = try await module(repository)
            let context = try await module.loadRepositoryState().networkContext
            var completed: Bool?
            let controller = PushDialog.present(
                source: module, context: context,
                onManageRemotes: { _, _ in }, scriptHooks: hooks, onRepositoryChanged: { _ in }, onCompletion: { completed = $0 }, onClose: {})
            let window = try #require(controller.window)
            defer { window.close() }
            let push = try #require(DialogBehaviorTests.allSubviews(window.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "Push" })
            try await wait("push is ready") { push.isEnabled }
            push.performClick(nil)
            try await wait("push completes") {
                var last = window.attachedSheet
                while let next = last?.attachedSheet { last = next }
                if let last, let ok = DialogBehaviorTests.allSubviews(last.contentView!).compactMap({ $0 as? NSButton }).first(where: { $0.title == "OK" }), ok.isEnabled {
                    ok.performClick(nil)
                }
                return completed != nil
            }
            let pullEvents = events.filter { [.beforePull, .beforeFetch, .afterFetch, .afterPull].contains($0) }
            #expect(pullEvents == [.beforePull, .beforeFetch, .afterFetch, .afterPull], "each pull script event runs once, in order")
            #expect(stashesAfterPull.count == 2 && stashesAfterPull.allSatisfy(\.isEmpty), "the changes are back before the after scripts run")
            #expect(try fixture.git(["status", "--porcelain"], in: repository).contains("other.txt"), "the local changes are restored")
        }
    }
}
