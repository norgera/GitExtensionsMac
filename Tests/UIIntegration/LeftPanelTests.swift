import AppKit
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @MainActor
    @Suite("Left panel")
    enum LeftPanelTests {
        @Test("Tab and remote icons are bundled") static func bundledIcons() throws {
            let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("GitExtensionsMac/Resources")
            for name in ["CommitSummary", "Diff", "FileTree", "Key", "Console", "GitCommandLog", "GitHub", "BitBucket", "VisualStudioTeamServices", "Remotes",
                         "Bisect", "BisectBad", "BisectGood", "BisectSkip"] {
                let image = try #require(NSImage(contentsOf: resources.appendingPathComponent(name + ".png")), "\(name) icon exists")
                #expect(image.size.width > 0, "\(name) icon loads")
            }
        }

        @Test("Scenarios") static func run() async throws {
            try await testSelectionRestoration()
            try await testSearch()
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("a.txt", "a\n")
            try fixture.commitAll("base")
            try fixture.git(["branch", "feature"])
            try fixture.git(["branch", "group/one"])
            try fixture.git(["branch", "group/two"])
            try fixture.git(["tag", "v1"])
            try fixture.git(["remote", "add", "origin", fixture.repo.path])
            try fixture.git(["fetch", "-q", "origin"])
            try fixture.write("a.txt", "changed\n")
            try fixture.git(["stash", "-q"])

            let savedTree = AppSettingsStore.shared.repositoryTreePreferences
            AppSettingsStore.shared.saveRepositoryTreePreferences(RepositoryTreePreferences())
            defer { AppSettingsStore.shared.saveRepositoryTreePreferences(savedTree) }

            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            let browser = RepositoryBrowserViewController(repositoryModule: module)
            let window = NSWindow(contentViewController: browser)
            window.setContentSize(NSSize(width: 1200, height: 800))
            defer { window.close() }
            window.makeKeyAndOrderFront(nil)
            func controllers(_ root: NSViewController) -> [NSViewController] { [root] + root.children.flatMap(controllers) }
            let tree = controllers(browser).compactMap { $0 as? RepositoryOutlineViewController }.first!
            try await wait("tree and grid loaded") {
                browser.revisions.contains { !$0.isArtificial } && (0..<tree.rowCount).contains { tree.node(atRow: $0)?.title == "Branches" }
            }
            let grid = controllers(browser).compactMap { $0 as? RevisionGridViewController }.first!
            try await wait("revision read finished") { !grid.isShowingLoading }
            tree.expandAll()
            let treeScroll = try #require(tree.view.subviews.compactMap { $0 as? NSScrollView }.first, "tree scroll view")
            treeScroll.scrollerStyle = .legacy
            treeScroll.tile()
            tree.view.layoutSubtreeIfNeeded()
            #expect(
                treeScroll.autohidesScrollers && treeScroll.verticalScroller?.isHidden != false
                    && abs(treeScroll.contentView.frame.width - treeScroll.frame.width) <= 1,
                "with always-visible scroll bars the left panel reserves no scroller track when the tree fits")

            func row(_ predicate: (RepositoryTreeNode) -> Bool) -> Int? {
                (0..<tree.rowCount).first { tree.node(atRow: $0).map(predicate) == true }
            }
            func leaves(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { item in item.submenu.map(leaves) ?? [item] } }

            var seen = Set<String>()
            for index in 0..<tree.rowCount {
                let menu = tree.contextMenu(forRow: index)
                for item in leaves(menu) where item.isEnabled {
                    guard let id = item.identifier?.rawValue else { continue }
                    seen.insert(id)
                    #expect(
                        item.action != nil && !(item.target is PlaceholderMenuTarget), "enabled placeholder \(id) on \(tree.node(atRow: index)?.title ?? "?")")
                }
            }
            for id in ["repository.remoteBranch.pull", "repository.remoteBranch.fetchRebase", "repository.stash.drop"] {
                #expect(seen.contains(id), "\(id) is offered and routed")
            }

            let folderRow = try #require(row { if case .folder(_, let isRemote) = $0.kind { !isRemote } else { false } }, "branch folder row")
            let folderNode = try #require(tree.node(atRow: folderRow), "folder node")
            tree.toggleSelectionWithDescendants(row: folderRow)
            try await Task.sleep(nanoseconds: 500_000_000)
            let selectedTitles = Set(tree.selectedNodesForTesting.map { $0.id })
            let expected = Set(([folderNode] + folderNode.children).map { $0.id })
            #expect(expected.isSubset(of: selectedTitles), "⌘⇧-click selects the folder with its descendants: \(selectedTitles)")

            let mainRow = try #require(row { if case .branch(let branch) = $0.kind { branch.isCurrent } else { false } }, "current branch row")
            _ = tree.contextMenu(forRow: mainRow)
            try await wait("grid follows the branch selection") { grid.selectedCommits.map(\.id) == [browser.selectedCommitID] && !grid.isShowingLoading }
            var menu = tree.contextMenu(forRow: mainRow)
            for id in ["repository.branch.checkout", "repository.branch.merge", "repository.branch.reset", "repository.branch.delete"] {
                #expect(menuItem(withIdentifier: id, in: menu)?.isEnabled == false, "current branch disables \(id)")
            }
            #expect(menuItem(withIdentifier: "repository.branch.create", in: menu)?.isEnabled == true, "current branch can create")

            #expect(browser.selectedCommitID.flatMap { id in browser.revisions.first { $0.id == id } } != nil, "selecting the branch selects its revision")
            NSPasteboard.general.clearContents()
            let hash = try #require(menuItem(withIdentifier: "revision.copy.hash", in: menu), "copy hash item")
            NSApp.sendAction(hash.action!, to: hash.target, from: hash)
            let head = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(NSPasteboard.general.string(forType: .string) == head, "copy commit hash copies the selected revision")

            #expect(menuItem(withIdentifier: "repository.sortOrder", in: menu) == nil, "Git default sorting hides Sort order")
            #expect(menuItem(withIdentifier: "repository.sortBy.gitDefault", in: menu)?.state == .on, "current sort is checked")
            let alpha = try #require(menuItem(withIdentifier: "repository.sortBy.alphaNumeric", in: menu), "alpha-numeric sort")
            NSApp.sendAction(alpha.action!, to: alpha.target, from: alpha)
            menu = tree.contextMenu(forRow: try #require(row { if case .branch = $0.kind { true } else { false } }, "branch row"))
            #expect(
                menuItem(withIdentifier: "repository.sortOrder.descending", in: menu)?.state == .on,
                "explicit sort shows the checked upstream default order (descending)")

            let stashRow = try #require(row { if case .stash = $0.kind { true } else { false } }, "stash row")
            _ = tree.contextMenu(forRow: stashRow)
            let stashesBefore = try fixture.git(["stash", "list"])
            tree.performShortcut("tree.delete")
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(try fixture.git(["stash", "list"]) == stashesBefore && window.attachedSheet == nil, "Delete on a stash node does nothing")

            var preferences = AppSettingsStore.shared.repositoryTreePreferences
            preferences.rootOrder = [.branches, .remotes, .worktrees, .tags, .submodules, .stashes]
            preferences.visibleRoots.remove(.remotes)
            AppSettingsStore.shared.saveRepositoryTreePreferences(preferences)
            tree.reloadForTesting()
            let branchesRow = try #require(row { $0.title == "Branches" }, "Branches root")
            menu = tree.contextMenu(forRow: branchesRow)
            let down = try #require(menuItem(withIdentifier: "repository.root.moveDown", in: menu), "Move down")
            NSApp.sendAction(down.action!, to: down.target, from: down)
            let order = AppSettingsStore.shared.repositoryTreePreferences.rootOrder
            #expect(Array(order.prefix(3)) == [.worktrees, .remotes, .branches], "Move down swaps with the next visible root: \(order)")

            let headID = RevisionID.object(try fixture.head())
            grid.selectCommit(id: headID)
            try await wait("HEAD selected") { browser.selectedCommitID == headID }
            let labels = grid.labelContext
            grid.labelContext = labels
            grid.applyBuildStatusColumnSettings()
            try await Task.sleep(nanoseconds: 300_000_000)
            #expect(browser.selectedCommitID == headID && grid.selectedCommits.map(\.id) == [headID], "grid reloads keep the selection")

            grid.setAndApplyPathFilter("no-such-path")
            try await wait("filtered grid") { !grid.isShowingLoading && !browser.revisions.contains { !$0.isArtificial } }
            let tagRow = try #require(row { if case .tag = $0.kind { true } else { false } }, "tag row")
            menu = tree.contextMenu(forRow: tagRow)
            let create = try #require(menuItem(withIdentifier: "repository.tag.createBranch", in: menu), "tag Create branch")
            #expect(create.isEnabled, "hidden tag can create a branch")
            NSApp.sendAction(create.action!, to: create.target, from: create)
            func createWindow() -> NSWindow? {
                window.attachedSheet ?? NSApp.windows.first { $0.isVisible && $0.title == "Create branch" }
            }
            try await wait("Create branch dialog for a hidden tag") { createWindow() != nil }
            if let sheet = window.attachedSheet { window.endSheet(sheet) } else { createWindow()?.close() }
            grid.setAndApplyPathFilter("")
        }

        @MainActor
        static func testSearch() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("file.txt", "base\n")
            try fixture.commitAll("base")
            for branch in ["topic/one", "topic/two", "other"] { try fixture.git(["branch", branch]) }
            let state = try await GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit()).loadRepositoryState()
            let tree = RepositoryOutlineViewController()
            let window = NSWindow(contentViewController: tree)
            window.setContentSize(NSSize(width: 320, height: 600))
            window.orderFront(nil)
            defer { window.close() }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let outline = try #require(descendants(tree.view).compactMap { $0 as? NSOutlineView }.first)
            let field = try #require(descendants(tree.view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
            let button = try #require(descendants(tree.view).compactMap { $0 as? NSButton }.first { $0.toolTip == "Search" }, "search button")
            let rootButton = try #require(descendants(tree.view).compactMap { $0 as? NSButton }.first { $0.toolTip == "Branches" })
            func picture(_ state: NSControl.StateValue) throws -> Data? {
                let saved = rootButton.state
                defer { rootButton.state = saved }
                rootButton.state = state
                let bitmap = try #require(rootButton.bitmapImageRepForCachingDisplay(in: rootButton.bounds))
                rootButton.cacheDisplay(in: rootButton.bounds, to: bitmap)
                return bitmap.tiffRepresentation
            }
            #expect(try picture(.on) != picture(.off), "a shown section's button is drawn checked")
            tree.apply(identity: state.identity, references: state.references, navigation: state.navigation)
            tree.expandAll()
            let rows = tree.rowCount
            func type(_ text: String) throws {
                window.makeFirstResponder(field)
                let editor = try #require(field.currentEditor() as? NSTextView)
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: editor.selectedRange())
            }
            func press(_ selector: Selector) throws {
                (try #require(field.currentEditor() as? NSTextView)).doCommand(by: selector)
            }
            func suggestions() -> [String] {
                (window.childWindows ?? []).flatMap { child -> [String] in
                    guard let table = child.contentView.map(descendants)?.compactMap({ $0 as? NSTableView }).first else { return [] }
                    return (0..<table.numberOfRows).compactMap {
                        (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTextField)?.stringValue
                    }
                }
            }
            func highlighted() -> [String] {
                (0..<outline.numberOfRows).compactMap { row in
                    let label = (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
                    return label?.drawsBackground == true ? label?.stringValue : nil
                }
            }
            func selected() -> [String] { tree.selectedNodesForTesting.map(\.title) }

            try type("TOPIC")
            #expect(tree.rowCount == rows, "typing keeps the whole tree")
            #expect(suggestions() == ["topic/one", "topic/two"], "suggestions list leaf full paths")
            try press(#selector(NSResponder.cancelOperation(_:)))
            #expect(suggestions().isEmpty && field.stringValue == "TOPIC", "Escape closes the list and keeps the text")
            try press(#selector(NSResponder.insertNewline(_:)))
            #expect(tree.rowCount == rows && selected() == ["topic"], "the folder matches first: \(selected())")
            #expect(highlighted() == ["one", "two"], "other matches are highlighted: \(highlighted())")
            button.performClick(nil)
            #expect(selected() == ["topic"], "the first repeated search starts over, as upstream")
            button.performClick(nil)
            #expect(selected() == ["one"], "search steps to the next match")
            tree.performShortcut("tree.search")
            #expect(selected() == ["two"], "the Search shortcut steps to the next match")
            tree.performShortcut("tree.search")
            #expect(selected() == ["topic"], "stepping wraps around")

            try type("topic")
            try press(#selector(NSResponder.moveDown(_:)))
            try press(#selector(NSResponder.insertNewline(_:)))
            #expect(field.stringValue == "topic/two" && selected() == ["two"], "Return accepts the chosen suggestion")
            #expect(suggestions().isEmpty)

            try type("")
            button.performClick(nil)
            #expect(highlighted().isEmpty && tree.rowCount == rows, "searching for nothing clears the highlights")
        }

        @MainActor
        static func testSelectionRestoration() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("file.txt", "base\n")
            try fixture.commitAll("base")
            try fixture.git(["branch", "other"])
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            let state = try await module.loadRepositoryState()
            let tree = RepositoryOutlineViewController()
            let window = NSWindow(contentViewController: tree)
            window.setContentSize(NSSize(width: 320, height: 600))
            defer { window.close() }
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let outline = descendants(tree.view).compactMap { $0 as? NSOutlineView }.first!
            var selections: [String] = []
            tree.onSelection = { selections.append($0.id) }
            tree.apply(identity: state.identity, references: state.references, navigation: state.navigation)
            #expect(selections.isEmpty, "tree initialization restores selection without navigating before the revision grid loads")
            #expect(
                tree.selectedNodesForTesting.contains {
                    if case .branch(let branch) = $0.kind { return branch.isCurrent }
                    return false
                },
                "current branch is still selected initially")
            let other = try #require(
                (0..<tree.rowCount).first { row in
                    if case .branch(let branch) = tree.node(atRow: row)?.kind { return branch.name == "other" }
                    return false
                }, "other branch for explicit selection")
            outline.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
            #expect(selections.count == 1, "explicit branch selection still navigates")
            let selected = Set(tree.selectedNodesForTesting.map(\.id))
            tree.reloadForTesting()
            #expect(
                selections.count == 1 && Set(tree.selectedNodesForTesting.map(\.id)) == selected,
                "tree reload preserves selected node without replaying navigation")
            tree.apply(identity: state.identity, references: state.references, navigation: state.navigation)
            #expect(
                selections.count == 1 && Set(tree.selectedNodesForTesting.map(\.id)) == selected,
                "repository refresh preserves tree selection without replaying modifiers or navigation")
        }

        private static func wait(_ message: @autoclosure () -> String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw TestFailure(description: "LeftPanelTests: timed out waiting for \(message())") }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }

    }
}

typealias LeftPanelTests = UIIntegrationTests.LeftPanelTests
