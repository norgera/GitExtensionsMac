import AppKit
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @MainActor
    @Suite("Pull window")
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
            try await wait("advertised branches load") { branch.objectValues.contains { $0 as? String == "origin-only" } }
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
    }
}
