import AppKit
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @MainActor
    @Suite("File status ui")
    enum FileStatusUITests {
        @Test("Renamed files keep their old name in the tree and flat lists, with folder and old name dimmed")
        @MainActor
        static func renamedFileTitles() throws {
            let store = AppSettingsStore.shared
            let original = store.preferences
            defer { store.save(original) }
            var preferences = original
            preferences.truncatePathMethod = .none
            store.save(preferences)
            let renamed = ChangedFile(id: "r", path: "src/new.txt", oldPath: "lib/old.txt", changeType: .renamed, additions: 0, deletions: 0)
            let other = ChangedFile(id: "o", path: "src/other.txt", oldPath: nil, changeType: .modified, additions: 0, deletions: 0)
            func leaves(tree: Bool) -> [ChangedFileNode] {
                func flatten(_ node: ChangedFileNode) -> [ChangedFileNode] { node.file == nil ? node.children.flatMap(flatten) : [node] }
                return ChangedFileListTreeBuilder.build(
                    files: [renamed, other], grouping: .path, isTreeMode: tree, usesDenseTree: true, showsGroupNodesInFlatList: false
                ).flatMap(flatten)
            }
            #expect(leaves(tree: true).map(\.title) == ["new.txt (lib/old.txt)", "other.txt"])
            #expect(leaves(tree: false).map(\.title) == ["src/new.txt (lib/old.txt)", "src/other.txt"])
            let node = try #require(leaves(tree: false).first)
            let cell = ChangedFileCellView()
            cell.apply(node: node)
            let text = try #require(cell.textField?.attributedStringValue)
            func color(_ location: Int) -> NSColor? { text.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor }
            #expect(text.string == "src/new.txt (lib/old.txt)")
            #expect(color(0) == .secondaryLabelColor && color(4) == .labelColor && color(11) == .secondaryLabelColor)
            cell.backgroundStyle = .emphasized
            let selected = try #require(cell.textField?.attributedStringValue)
            #expect(selected.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor == .alternateSelectedControlTextColor)
            preferences.truncatePathMethod = .fileNameOnly
            store.save(preferences)
            #expect(leaves(tree: true).first?.title == "new.txt (old.txt)")
        }

        @Test("Scenarios") static func run() async throws {

            let savedPreferences = AppSettingsStore.shared.fileStatusListPreferences
            AppSettingsStore.shared.saveFileStatusListPreferences(FileStatusListPreferences())
            defer { AppSettingsStore.shared.saveFileStatusListPreferences(savedPreferences) }
            try testListingWithoutCommands()
            try await testDiffTab()
            try await testUntrackedConfiguration()
            try await testAIPrompt()
            try await testWorkingDirectory()
            try await testFileTreeAndGrep()
            try await testSubmoduleCommitQueue()
            try await testBrowserStageKeepsSelection()
            testFolderDescription()
        }

        private static let implemented: Set<String> = [
            "file.openSubmodule", "tree.selectAll", "tree.collapseAll", "tree.expandAll", "tree.collapseRootFolders",
            "file.submodule.update", "file.submodule.reset", "file.submodule.stash", "file.submodule.commit",
            "file.stage", "file.unstage", "file.reset.first", "file.reset.second", "file.resetChunk", "file.interactiveAdd", "file.cherryPick",
            "file.difftool", "file.difftool.selectedToLocal", "file.difftool.firstToLocal", "file.difftool.twoSelected",
            "file.difftool.remembered", "file.difftool.rememberSecond", "file.difftool.rememberFirst",
            "file.open.local", "file.open.localWith", "file.open.revision", "file.open.revisionWith", "file.save", "file.move",
            "file.delete", "file.copyAIPrompt", "file.copyPaths", "file.copyPaths.relativePOSIX", "file.copyPaths.relativeNative", "file.copyPaths.fullNative",
            "file.showFinder", "file.showFileTree", "file.filterGrid", "file.find", "file.findCommit",
            "file.showFindCommit", "file.skipWorktree", "file.assumeUnchanged", "file.stopTracking",
            "file.edit.local", "file.ignore.gitignore", "file.ignore.exclude", "file.blame", "file.history",
            "sort.pathTree", "sort.pathFlat", "sort.extensionTree", "sort.extensionFlat", "sort.statusTree", "sort.statusFlat",
        ]
        private static let alwaysDisabled: Set<String> = []

        private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        private static func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { item in [item] + (item.submenu.map(items) ?? []) } }
        private static func outline(_ controller: NSViewController) -> NSOutlineView {
            descendants(controller.view).compactMap { $0 as? NSOutlineView }.first { $0.accessibilityIdentifier() == "FileStatusList" }!
        }
        private static func rows(_ outline: NSOutlineView) -> [ChangedFileNode] {
            (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ChangedFileNode }
        }
        private static func select(_ outline: NSOutlineView, where predicate: (ChangedFileNode) -> Bool) {
            guard let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? ChangedFileNode).map(predicate) == true }) else {
                Issue.record("FileStatusUITests: row not found in \(rows(outline).map(\.title))")
                return
            }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        private static func wait(_ message: @autoclosure () -> String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw TestFailure(description: "FileStatusUITests: timed out waiting for \(message())") }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        private static func click(_ button: NSButton, toggles: Bool = false) {
            if toggles { button.state = button.state == .on ? .off : .on }
            NSApp.sendAction(button.action!, to: button.target, from: button)
        }

        private static func checkMenu(_ menu: NSMenu, _ context: String) {
            for item in items(menu) where item.submenu == nil && item.isEnabled {
                guard let id = item.identifier?.rawValue else { continue }
                let base = id.components(separatedBy: ".tool:")[0]
                #expect(implemented.contains(base) && item.action != nil && item.target != nil, "\(context): enabled placeholder \(id)")
            }
            for item in items(menu) {
                if let id = item.identifier?.rawValue, alwaysDisabled.contains(id) { #expect(!item.isEnabled, "\(context): \(id) must stay disabled") }
            }
        }

        private static func testListingWithoutCommands() throws {
            let controller = ChangedFilesViewController(mode: .diff)
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 480, height: 500))
            defer { window.close() }
            let file = ChangedFile(id: "file.txt", path: "file.txt", oldPath: nil, changeType: .modified, additions: 1, deletions: 0)
            controller.apply(groups: [FileStatusGroup(first: .index, second: .workingDirectory, summary: "Working directory", files: [file])], revisions: [.workingDirectory])
            let list = outline(controller)
            select(list) { $0.file != nil }
            let menu = list.menu!
            controller.menuNeedsUpdate(menu)
            for id in ["file.reset", "file.save", "file.move", "file.history", "file.blame"] {
                #expect(items(menu).first { $0.identifier?.rawValue == id && $0.submenu == nil }?.isEnabled != true, "a list without commands enables \(id)")
            }
            let copy = items(menu).first { $0.identifier?.rawValue == "file.copyPaths" }
            #expect(
                copy?.submenu?.items.map { $0.identifier?.rawValue ?? "" } == FileStatusCopyPathKind.allCases.map { "file.copyPaths." + $0.rawValue },
                "copy submenu upstream order and Mac-only variants")
            let defaultAction = copy?.submenu?.items.last
            let font = defaultAction?.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true, "full native default is bold")
            #expect(controller.currentlySelectedFiles().map(\.path) == ["file.txt"], "selection")
        }

        private static func makeController(_ mode: FileStatusListMode, fixture: FileStatusFixture, module: GitRepositoryModule) -> (
            RevisionDiffViewController, NSWindow
        ) {
            let controller = RevisionDiffViewController(mode: mode)
            controller.fileStatusSource = module
            controller.repositoryURL = fixture.repo
            controller.contentProvider = { commit, file, encoding in try await module.prepareFilePresentation(for: commit, file: file, encoding: encoding) }
            controller.treeEntriesProvider = { commit in try await module.loadRepositoryFiles(for: commit) }
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 900, height: 600))
            window.makeKeyAndOrderFront(nil)
            return (controller, window)
        }

        private static func testDiffTab() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("shared.txt", "base\n")
            try fixture.write("keep.txt", "keep\n")
            try fixture.commitAll("base")
            let base = try fixture.head()
            try fixture.git(["checkout", "-q", "-b", "topic"])
            try fixture.write("a-only.txt", "a\n")
            try fixture.write("shared.txt", "topic\n")
            try fixture.commitAll("topic")
            let topic = try fixture.head()
            try fixture.git(["checkout", "-q", "main"])
            try fixture.write("dir/b-only.txt", "b\n")
            try fixture.write("dir/b-two.txt", "b2\n")
            try fixture.write("shared.txt", "main\n")
            try fixture.commitAll("main")
            let main = try fixture.head()
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            let (controller, window) = makeController(.diff, fixture: fixture, module: module)
            defer { window.close() }
            var commands: [FileStatusListCommand] = []
            controller.onCommand = { commands.append($0) }
            controller.parentsOf = { revision in revision == .object(main) ? [.object(base)] : [] }
            let list = outline(controller)

            controller.setDiffs(revisions: [FileStatusTests.commitModel(main, parents: [base])], headID: main)
            try await wait("single revision listing") { rows(list).contains { $0.file.map { $0.path.hasSuffix("b-only.txt") } == true } }
            #expect(
                rows(list).first?.isDiffGroup == true && rows(list).first?.title.contains("Diff with A ") == true
                    && rows(list).first?.title.contains("Diff with A: ") == false, "diff group root \(rows(list).map(\.title))")
            select(list) { $0.file?.path == "shared.txt" }
            let menu = list.menu!
            controller.filesController.menuNeedsUpdate(menu)
            checkMenu(menu, "revision file")
            for id in ["file.reset", "file.open.revision", "file.save", "file.showFileTree", "file.filterGrid", "file.findCommit"] {
                #expect(menuItem(withIdentifier: id, in: menu)?.isEnabled == true, "revision file enables \(id)")
            }
            #expect(menuItem(withIdentifier: "file.stage", in: menu) == nil, "revision file has no stage")
            controller.onFileHistory = { _, _ in }
            controller.filesController.menuNeedsUpdate(menu)
            let regularHistory = menuItem(withIdentifier: "file.history", in: menu)!
            #expect(regularHistory.attributedTitle == nil, "history stays regular without Browser file-tree handoff")
            controller.onBlameInFileTree = { _, _ in }
            controller.filesController.menuNeedsUpdate(menu)
            for id in ["file.open.revision", "file.open.revisionWith", "file.difftool", "file.edit.local", "file.move", "file.save"] {
                if let entry = menuItem(withIdentifier: id, in: menu), let chord = ApplicationHotkeys.shared.chord(for: id) {
                    #expect(
                        entry.keyEquivalent == chord.key && entry.keyEquivalentModifierMask.rawValue == chord.modifiers,
                        "native menu exposes configured function/modifier shortcut for \(id)")
                }
            }
            let fullPaths = menuItem(withIdentifier: "file.copyPaths.fullNative", in: menu)!
            let pathsChord = ApplicationHotkeys.shared.chord(for: "file.copyPaths")!
            #expect(
                fullPaths.keyEquivalent == pathsChord.key && fullPaths.keyEquivalentModifierMask.rawValue == pathsChord.modifiers,
                "full-path submenu exposes configured Copy cue")
            if #available(macOS 27.0, *) {
                #expect(
                    ["file.reset", "file.open.revision", "file.save", "file.move", "file.copyPaths", "file.filterGrid", "file.history", "file.blame"].allSatisfy
                    { menuItem(withIdentifier: $0, in: menu)?.preferredImageVisibility == .visible }, "source file action icons explicitly visible")
            }
            let historyFont = menuItem(withIdentifier: "file.history", in: menu)?.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            #expect(historyFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true, "bound file-tree handoff makes File history bold")
            for id in ["file.difftool.captionFirst", "file.difftool.captionSecond"] {
                let caption = menuItem(withIdentifier: id, in: menu)!
                let font = caption.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                #expect(
                    !caption.isEnabled && font.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } == true,
                    "disabled diff captions use source italic emphasis")
            }
            controller.onBlameInFileTree = nil
            controller.filesController.menuNeedsUpdate(menu)
            #expect(menuItem(withIdentifier: "file.history", in: menu)?.attributedTitle == nil, "reused menu resets emphasis when handoff is removed")

            controller.filesController.perform("file.filterGrid")
            #expect(
                commands.last?.identifier == "file.filterGrid" && commands.last?.items.first?.second == .object(main)
                    && commands.last?.items.first?.first == .object(base), "filter command routed with revisions")

            select(list) { $0.folderPath == "dir" }
            #expect(
                controller.filesController.selectedFolder == "dir"
                    && controller.filesController.selectedItems().map(\.file.path).sorted() == ["dir/b-only.txt", "dir/b-two.txt"],
                "folder selection")
            controller.filesController.menuNeedsUpdate(menu)
            checkMenu(menu, "folder")
            #expect(
                menuItem(withIdentifier: "tree.selectAll", in: menu)?.isEnabled == true && menuItem(withIdentifier: "file.move", in: menu)?.isEnabled == true,
                "folder offers tree commands and move")

            controller.setDiffs(
                revisions: [FileStatusTests.commitModel(main, parents: [base]), FileStatusTests.commitModel(topic, parents: [base])], headID: main)
            try await wait("A/B groups \(rows(list).map { "\($0.title)|\($0.isDiffGroup)" })") {
                rows(list).filter(\.isDiffGroup).count == 3 && rows(list).contains { $0.file?.isRangeDiff == true }
            }
            let buttons = descendants(controller.view).compactMap { $0 as? NSButton }
            let onlyA = buttons.first { $0.toolTip == "Show files changed in A only" }!
            #expect(controller.filesController.isToolbarItemVisible("btnA"), "A/B filter visible with A/B groups")
            let firstGroupFiles = { rows(list).compactMap(\.file).filter { $0.id.hasPrefix(controller.filesController.allItems.first!.group.id) } }
            #expect(firstGroupFiles().contains { $0.path == "a-only.txt" }, "A-only change listed \(firstGroupFiles().map(\.path))")
            click(onlyA, toggles: true)
            #expect(
                !firstGroupFiles().contains { $0.path == "a-only.txt" } && firstGroupFiles().contains { $0.path == "shared.txt" },
                "A filter hides A-only changes")
            click(onlyA, toggles: true)

            select(list) { $0.file?.isRangeDiff == true }
            controller.filesController.menuNeedsUpdate(menu)
            #expect(menuItem(withIdentifier: "file.difftool.menu", in: menu)?.isEnabled != true, "range diff has no difftool")

            var preferences = AppSettingsStore.shared.fileStatusListPreferences
            let savedPreferences = preferences
            defer { AppSettingsStore.shared.saveFileStatusListPreferences(savedPreferences) }
            preferences.showDiffForAllParents = false
            AppSettingsStore.shared.saveFileStatusListPreferences(preferences)
            controller.setDiffs(
                revisions: [FileStatusTests.commitModel(main, parents: [base]), FileStatusTests.commitModel(topic, parents: [base])], headID: main)
            try await wait("single A->B group") { rows(list).filter(\.isDiffGroup).count == 1 && !rows(list).contains { $0.file?.isRangeDiff == true } }
            #expect(!controller.filesController.isToolbarItemVisible("btnA"), "A/B filter hidden without A/B groups")
            #expect(
                controller.filesController.isToolbarItemVisible("btnSettings") && controller.filesController.isToolbarItemVisible("btnRefresh"),
                "Settings and Refresh stay in the Diff toolbar")
        }

        private static func testWorkingDirectory() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("tracked.txt", "one\n")
            try fixture.commitAll("base")
            let head = try fixture.head()
            try fixture.write("tracked.txt", "two\n")
            try fixture.write("untracked.txt", "new\n")
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            let (controller, window) = makeController(.diff, fixture: fixture, module: module)
            defer { window.close() }
            var refreshes = 0
            controller.onRefreshArtificial = { refreshes += 1 }
            controller.parentsOf = { $0 == .workingDirectory ? [.index] : $0 == .index ? [.object(head)] : [] }
            let list = outline(controller)
            let revisions = [FileStatusTests.artificial(.workingDirectory, head: head)]
            controller.setDiffs(revisions: revisions, headID: head)
            try await wait("worktree listing") { rows(list).contains { $0.file?.path == "untracked.txt" } }

            let refresh = descendants(controller.view).compactMap { $0 as? NSButton }.first { $0.toolTip == "Refresh artificial commit" }!
            #expect(refresh.isEnabled, "refresh enabled for the working directory")
            click(refresh)
            #expect(refreshes == 1, "refresh requests the artificial status")

            select(list) { $0.file?.path == "tracked.txt" }
            let menu = list.menu!
            controller.filesController.menuNeedsUpdate(menu)
            checkMenu(menu, "worktree file")
            for id in [
                "file.stage", "file.reset", "file.resetChunk", "file.interactiveAdd", "file.skipWorktree", "file.assumeUnchanged",
                "file.stopTracking", "file.delete", "file.open.local",
            ] {
                #expect(menuItem(withIdentifier: id, in: menu)?.isEnabled == true, "worktree enables \(id)")
            }
            #expect(
                menuItem(withIdentifier: "file.open.revision", in: menu) == nil && menuItem(withIdentifier: "file.cherryPick", in: menu) == nil,
                "worktree has no revision temp file or cherry pick")

            let settings = descendants(controller.view).compactMap { $0 as? NSPopUpButton }.first { $0.toolTip == "Settings" }!
            controller.filesController.menuNeedsUpdate(settings.menu!)
            let untracked = settings.menu!.items.first { $0.title == "Show untracked files" }!
            #expect(untracked.isEnabled && untracked.state == .on, "show untracked enabled for the worktree")
            #expect(
                settings.menu!.items.first { $0.title == "Edit ignored files" }?.isEnabled == true
                    && settings.menu!.items.first { $0.title == "Edit locally ignored files" }?.isEnabled == true, "ignore editors are offered")
            #expect(
                !settings.menu!.items.contains { $0.title == "Show ignored files" || $0.title == "Show assumed-unchanged files" },
                "Browse hides ignored/assumed-unchanged options")
            NSApp.sendAction(untracked.action!, to: untracked.target, from: untracked)
            try await wait("untracked hidden") {
                !rows(list).contains { $0.file?.path == "untracked.txt" } && rows(list).contains { $0.file?.path == "tracked.txt" }
            }

            _ = try fixture.git(["update-index", "--skip-worktree", "tracked.txt"])
            controller.filesController.menuNeedsUpdate(settings.menu!)
            let skip = settings.menu!.items.first { $0.title == "Show skip-worktree files" }!
            NSApp.sendAction(skip.action!, to: skip.target, from: skip)
            try await wait("skip-worktree listed") { controller.filesController.allItems.contains { $0.file.isSkipWorktree && $0.file.path == "tracked.txt" } }

            controller.setDiffs(revisions: [FileStatusTests.commitModel(head, parents: [])], headID: head)
            try await wait("root listing") { rows(list).contains { $0.file?.path == "tracked.txt" && $0.file?.changeType == .added } }
            #expect(!refresh.isEnabled, "refresh disabled for a real revision")
            controller.filesController.menuNeedsUpdate(settings.menu!)
            settings.menu!.update()
            #expect(
                settings.menu!.items.first { $0.title == "Show untracked files" }?.isEnabled == false
                    && settings.menu!.items.first { $0.title == "Show skip-worktree files" }?.isEnabled == false,
                "worktree-only settings stay disabled after AppKit menu validation")
            let grouping = descendants(controller.view).compactMap { $0 as? NSPopUpButton }.first { $0.toolTip == "File list grouping options" }!
            grouping.menu!.update()
            let denseTree = grouping.menu!.items.first { $0.tag == 10 }!
            let groupNodes = grouping.menu!.items.first { $0.tag == 11 }!
            #expect(
                !settings.menu!.autoenablesItems && !grouping.menu!.autoenablesItems && denseTree.isEnabled != groupNodes.isEnabled,
                "grouping menu keeps exclusive Dense tree / group-node enablement after validation")
        }

        private static func testUntrackedConfiguration() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("tracked.txt", "one\n")
            try fixture.commitAll("base")
            let head = try fixture.head()
            try fixture.write("tracked.txt", "two\n")
            try fixture.write("untracked.txt", "new\n")
            _ = try fixture.git(["config", "status.showUntrackedFiles", "no"])
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            let (controller, window) = makeController(.diff, fixture: fixture, module: module)
            defer { window.close() }
            let list = outline(controller)
            let revisions = [FileStatusTests.artificial(.workingDirectory, head: head)]
            controller.setDiffs(revisions: revisions, headID: head)
            try await wait("configured listing") { rows(list).contains { $0.file?.path == "tracked.txt" } }
            #expect(
                !controller.filesController.showsUntrackedFiles && !rows(list).contains { $0.file?.path == "untracked.txt" },
                "status.showUntrackedFiles=no hides untracked files initially")
            _ = try fixture.git(["config", "status.showUntrackedFiles", "all"])
            controller.settingsSaved()
            controller.setDiffs(revisions: revisions, headID: head)
            try await wait("reconfigured listing") { rows(list).contains { $0.file?.path == "untracked.txt" } }
        }

        private static func testAIPrompt() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("a.txt", "one\n")
            try fixture.write("b.txt", "one\n")
            try fixture.commitAll("base")
            let root = try fixture.head()
            try fixture.write("a.txt", "two\n")
            try fixture.write("new.txt", "first\nsecond\n")
            try FileManager.default.createSymbolicLink(atPath: fixture.repo.appendingPathComponent("link").path, withDestinationPath: "a.txt")
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            func file(_ path: String, tracked: Bool = true) -> ChangedFile {
                var file = ChangedFile(id: path, path: path, oldPath: nil, changeType: .modified, additions: 0, deletions: 0)
                file.isTracked = tracked
                return file
            }
            let work = try await module.unifiedDiffs(
                [
                    .init(
                        first: .index, second: .workingDirectory, summary: "",
                        files: [file("a.txt"), file("new.txt", tracked: false), file("link", tracked: false), file("missing", tracked: false)])
                ], contextLines: 10)
            #expect(work.hasPrefix("--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1,2 @@\n+first\n+second\nlink -> a.txt\ndiff --git a/a.txt b/a.txt\n"), "\(work)")
            #expect(work.hasSuffix("-one\n+two\n"), "\(work)")
            let initial = try await module.unifiedDiffs(
                [.init(first: nil, second: .object(root), summary: "", files: [file("a.txt"), file("b.txt")])], contextLines: 10)
            #expect(initial.contains("+++ b/a.txt") && initial.contains("+++ b/b.txt"), "initial commit compares with the empty tree")
            let combined = try await module.unifiedDiffs(
                [.init(first: nil, second: .object(root), summary: "", kind: .combined, files: [file("a.txt")])], contextLines: 10)
            #expect(combined.isEmpty, "combined diffs are skipped")
            let suite = "AIPrompt.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppSettingsStore(defaults: defaults)
            let locations = DistributedSettings(
                localURL: fixture.root.appendingPathComponent("local.settings"), distributedURL: fixture.root.appendingPathComponent("shared.settings"))
            let prompt = try DistributedSettings.aiDiffPrompt(locations, store: store, diffs: "DIFF\n")
            #expect(prompt.hasPrefix("# Role & Objective\n") && prompt.contains("```diff\nDIFF\n```\n\n# Guidelines"), "default prompt encloses the diffs")
            store.saveDetailedSetting(DistributedSettings.aiDiffPrefix, value: "global")
            store.saveDetailedSetting(DistributedSettings.aiDiffSuffix, value: "end")
            try DistributedSettings.write([DistributedSettings.aiDiffPrefix: "local"], to: locations.localURL)
            #expect(try DistributedSettings.aiDiffPrompt(locations, store: store, diffs: "DIFF\n") == "local\nDIFF\nend", "effective settings are used")
            _ = try DistributedSettings.write([DistributedSettings.aiDiffPrefix: ""], to: locations.localURL)
            #expect(try DistributedSettings.aiDiffPrompt(locations, store: store, diffs: "DIFF\n") == "\nDIFF\nend", "a stored empty text overrides the other levels")

            let settings = SettingsViewController(store: store, source: nil, initialPage: "detailed", initialScope: .global, repositoryChanged: {})
            let window = NSWindow(contentViewController: settings)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            func suffix() throws -> NSTextView {
                try #require(views(settings.view).compactMap { $0 as? NSTextView }.first { $0.identifier?.rawValue == DistributedSettings.aiDiffSuffix })
            }
            let editor = try suffix()
            #expect(editor.string == "end")
            let hint = try #require(editor.subviews.compactMap { $0 as? NSTextField }.first)
            #expect(hint.isHidden && hint.stringValue == "no value set; for empty string, enter \"<empty string>\" without the double quotes")
            editor.string = ""
            editor.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: editor))
            #expect(!hint.isHidden, "an unset text shows the hint")
            editor.string = "<empty string>"
            editor.delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: editor))
            let apply = try #require(views(settings.view).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "Settings.Apply" })
            NSApp.sendAction(apply.action!, to: apply.target, from: apply)
            for _ in 0..<300 where store.aiDiffPrompts[DistributedSettings.aiDiffSuffix] == "end" || !apply.isEnabled {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(store.aiDiffPrompts[DistributedSettings.aiDiffSuffix]?.isEmpty == true, "the marker stores an empty text")
            #expect(try suffix().string == "<empty string>", "a stored empty text differs from no value")
        }

        private static func testFileTreeAndGrep() async throws {
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("src/main.c", "int main() { return needle; }\n")
            try fixture.write("src/util.c", "int util;\n")
            try fixture.write("README", "Needle in docs\n")
            try fixture.commitAll("tree")
            let head = try fixture.head()
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            _ = try await module.loadRepositoryState()
            var preferences = AppSettingsStore.shared.fileStatusListPreferences
            let saved = preferences
            defer { AppSettingsStore.shared.saveFileStatusListPreferences(saved) }
            preferences.showFindInCommitFilesGitGrep = true
            preferences.gitGrepIgnoreCase = false
            preferences.gitGrepMatchWholeWord = false
            preferences.gitGrepUserArguments = ""
            AppSettingsStore.shared.saveFileStatusListPreferences(preferences)
            let (controller, window) = makeController(.fileTree, fixture: fixture, module: module)
            defer { window.close() }
            let list = outline(controller)
            controller.setDiffs(revisions: [FileStatusTests.commitModel(head, parents: [])], headID: head)
            try await wait("tree listing") { rows(list).contains { $0.folderPath == "src" } }

            #expect(
                !rows(list).contains { $0.isDiffGroup } && Set(controller.filesController.allItems.map(\.file.path)) == ["README", "src/main.c", "src/util.c"],
                "tree lists every file \(controller.filesController.allItems.map(\.file.path))")
            let srcRow = list.row(forItem: rows(list).first { $0.folderPath == "src" })
            #expect(!list.isItemExpanded(list.item(atRow: srcRow)), "root folders start collapsed")
            let menu = list.menu!
            select(list) { $0.file?.path == "README" }
            controller.filesController.menuNeedsUpdate(menu)
            checkMenu(menu, "tree file")
            #expect(menuItem(withIdentifier: "file.showFileTree", in: menu) == nil, "no Show in File tree inside the File tree")
            #expect(menuItem(withIdentifier: "tree.collapseRootFolders", in: menu) == nil, "collapse root folders only with expanded roots")

            let grepBox = descendants(controller.view).compactMap { $0 as? NSComboBox }.first { $0.accessibilityIdentifier() == "FileStatusGitGrep" }!
            #expect(!grepBox.isHidden, "grep input box shown in the file tree")
            grepBox.stringValue = "needle"
            controller.filesController.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: grepBox))
            try await wait(
                "grep results \(controller.filesController.allItems.map { "\($0.group.kind):\($0.file.path)" }) grep=\(controller.filesController.grepText)"
            ) { controller.filesController.allItems.map(\.file.path) == ["src/main.c"] }
            #expect(rows(list).contains { $0.file?.path == "src/main.c" }, "grep results expanded")
            select(list) { $0.file?.path == "src/main.c" }
            preferences.gitGrepIgnoreCase = true
            AppSettingsStore.shared.saveFileStatusListPreferences(preferences)
            grepBox.stringValue = "needle"
            controller.filesController.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: grepBox))
            try await wait("case-insensitive grep") { Set(controller.filesController.allItems.map(\.file.path)) == ["README", "src/main.c"] }

            grepBox.stringValue = ""
            controller.filesController.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: grepBox))
            try await wait("tree restored") { controller.filesController.allItems.count == 3 }

            controller.selectFileOrFolder("src/util.c")
            #expect(controller.filesController.selectedItems().map(\.file.path) == ["src/util.c"], "select file in tree")
        }

        private static func testFolderDescription() {
            let group = FileStatusGroup(first: nil, second: .workingDirectory, summary: "", files: [])
            let items = ["dir/a.txt", "dir/sub/b.txt"].map {
                FileStatusListItem(group: group, file: ChangedFile(id: $0, path: $0, oldPath: nil, changeType: .modified, additions: 0, deletions: 0))
            }
            #expect(RevisionDiffViewController.folderDescription("dir", items: items) == "(2) dir/\n\na.txt\nsub/b.txt", "folder description")
        }

        static func testBrowserStageKeepsSelection() async throws {
            let store = AppSettingsStore.shared
            let savedPreferences = store.revisionGridPreferences
            var preferences = RevisionGridPreferences()
            preferences.showArtificialCommits = false
            store.saveRevisionGridPreferences(preferences)
            defer { store.saveRevisionGridPreferences(savedPreferences) }
            let fixture = try FileStatusFixture.make()
            defer { fixture.remove() }
            try fixture.write("shared.txt", "one\n")
            try fixture.commitAll("base")
            let head = try fixture.head()
            try fixture.write("shared.txt", "two\n")
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            let browser = RepositoryBrowserViewController(repositoryModule: module)
            let window = NSWindow(contentViewController: browser)
            window.setContentSize(NSSize(width: 1200, height: 800))
            defer { window.close() }
            window.makeKeyAndOrderFront(nil)
            func controllers(_ root: NSViewController) -> [NSViewController] { [root] + root.children.flatMap(controllers) }
            try await wait("browser loaded") { browser.revisions.contains { $0.id == .object(head) } }
            let grid = controllers(browser).compactMap { $0 as? RevisionGridViewController }.first!
            let diff = controllers(browser).compactMap { $0 as? RevisionDiffViewController }.first { $0.mode == .diff }!

            try await wait("browser history finished") { !grid.isShowingLoading }
            #expect(!browser.revisions.contains { $0.isArtificial }, "hidden artificial revisions honor the configured preference")
            #expect(grid.performGridCommand("revision.view.artificial"), "show artificial revisions command is handled")
            try await wait("working directory visible after preference change") {
                browser.revisions.contains { $0.id == .workingDirectory } && !grid.isShowingLoading
            }

            let tabs = controllers(browser).compactMap { $0 as? DetailTabsViewController }.first!
            for index in 0..<4 where diff.view.window == nil || diff.view.isHiddenOrHasHiddenAncestor { tabs.selectTab(at: index) }
            grid.selectCommit(id: .workingDirectory)
            try await wait("worktree diff \(browser.selectedCommitID.map(String.init(describing:)) ?? "-")") {
                browser.selectedCommitID == .workingDirectory && diff.filesController.allItems.contains { $0.file.path == "shared.txt" }
            }
            diff.filesController.selectItems(diff.filesController.allItems.filter { $0.file.path == "shared.txt" })
            diff.filesController.perform("file.stage")
            try await wait("staged") { ((try? fixture.git(["diff", "--cached", "--name-only"])) ?? "") == "shared.txt\n" }
            try await wait("refreshed \(browser.selectedCommitID.map(String.init(describing:)) ?? "-")") {
                browser.statusLabel.stringValue.hasPrefix("Staged") || browser.statusLabel.stringValue.hasPrefix("Selected")
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            #expect(
                browser.selectedCommitID == .workingDirectory, "stage keeps the Working directory selected: \(String(describing: browser.selectedCommitID))")
        }

        private static func testSubmoduleCommitQueue() async throws {
            let fixture = try FileStatusFixture.make()
            let child = try FileStatusFixture.make()
            defer {
                fixture.remove()
                child.remove()
            }
            try child.write("file", "child\n")
            try child.commitAll("child")
            for path in ["one", "two"] {
                try fixture.git(["-c", "protocol.file.allow=always", "submodule", "add", child.repo.path, path])
            }
            try fixture.commitAll("children")
            let module = GitRepositoryModule(repositoryURL: fixture.repo, git: FileStatusFixtureGit())
            let browser = RepositoryBrowserViewController(repositoryModule: module)
            let window = NSWindow(contentViewController: browser)
            window.setContentSize(NSSize(width: 1000, height: 700))
            defer { window.close() }
            window.makeKeyAndOrderFront(nil)
            try await wait("Browser repository for submodule Commit") { browser.repositoryIdentity != nil }
            let commands = GitUICommands(repositoryModule: module, browser: browser)
            let group = FileStatusGroup(first: .index, second: .workingDirectory, summary: "", files: [])
            let items = ["one", "two"].map { path -> FileStatusListItem in
                var file = ChangedFile(id: path, path: path, oldPath: nil, changeType: .modified, additions: 0, deletions: 0)
                file.isSubmodule = true
                return FileStatusListItem(group: group, file: file)
            }
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            func commitWindows() -> [NSWindow] {
                NSApp.windows.filter { $0.isVisible && !existing.contains(ObjectIdentifier($0)) && $0.title.hasPrefix("Commit") }
            }
            defer { for window in commitWindows() { window.close() } }
            commands.performFileStatusCommand(.init(identifier: "file.submodule.commit", items: items, folder: nil, tool: nil, focused: nil, remembered: nil))
            try await wait("first submodule Commit") { commitWindows().count == 1 }
            let first = commitWindows()[0]
            first.close()
            try await wait("second submodule Commit") { commitWindows().count == 1 && commitWindows()[0] !== first }
            commitWindows()[0].close()
            #expect(commitWindows().isEmpty, "selected submodules each open once, in sequence")
        }
    }
}

typealias FileStatusUITests = UIIntegrationTests.FileStatusUITests
