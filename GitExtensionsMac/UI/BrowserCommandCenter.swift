import GitExtensionsCore
import GitCommands
import AppKit

import Combine

extension Notification.Name {
    static let browserCommand = Notification.Name("GitExtensionsMac.browserCommand")
}

enum BrowserCommand: Equatable, Sendable {
    case openRepository
    case closeToDashboard
    case cloneRepository
    case initializeRepository
    case settings
    case repositorySettings
    case scripts
    case plugins
    case viewHostedPullRequests
    case createHostedPullRequest
    case forkHostedRepository
    case addHostedUpstream
    case executePlugin(UUID)
    case clearRecentRepositories
    case openRecentRepository(URL)
    case openRepositoryAtRevisions(URL, [RevisionID])

    case refresh
    case toggleRevisionTags
    case toggleBuildStatusIcon
    case toggleBuildStatusText
    case commit
    case pullFetch
    case pull
    case openPullDialog
    case pullMerge
    case pullRebase
    case push
    case fetch
    case fetchAll
    case fetchAndPruneAll
    case remoteRepositories
    case mergeBranches
    case createBranch
    case deleteBranch
    case checkoutBranch
    case checkoutRevision
    case createTag
    case deleteTag
    case manageStashes
    case resetChanges
    case cleanRepository
    case bisect
    case reflog
    case formatPatch
    case archiveRevision
    case applyPatch
    case viewPatch
    case manageWorktrees
    case manageSubmodules
    case updateSubmodules
    case synchronizeSubmodules
    case solveMergeConflicts
    case cherryPick
    case rebase

    case undoLastCommit
    case openFileExplorer
    case openTerminal
    case deleteIndexLock
    case compressGitDatabase

    case editGitIgnore
    case editGitInfoExclude
    case editGitAttributes
    case editMailMap
    case editGitConfig

    case sparseWorkingCopy

    case recoverLostObjects
    case toggleLeftPanel
    case outputHistory
    case toggleSplitViewLayout
    case commitInfoPosition(Int)
    case toolbarVisibility(String)
    case toolbarItemVisibility(String)
    case stash
    case stashPop
    case stashStaged
    case quickPull
    case quickFetch
    case quickPush
    case quickPullOrFetch
    case focusFilter
    case focusNextTab(Bool)
    case goToSuperproject
    case goToSubmodule
    case revisionGridRestoringFileFocus(String)

    case revisionGrid(String)

    case addNotes

    case fileListCommand(String)
    case refreshDashboard
    case recentRepositoriesSettings

    case gitGui
    case gitK

    case showStatus(String)
    case unavailable(String)
}

private final class BrowserCommandPayload: NSObject {
    let command: BrowserCommand

    init(_ command: BrowserCommand) {
        self.command = command
    }
}

enum BrowserCommandCenter {
    static func perform(_ command: BrowserCommand) {
        NotificationCenter.default.post(
            name: .browserCommand,
            object: BrowserCommandPayload(command)
        )
    }

    @MainActor
    static var isDialogOpen: Bool {
        NSApp.windows.contains { $0.isVisible && $0.attachedSheet != nil }
    }

    @MainActor
    static func performFromMainMenu(_ command: BrowserCommand) {
        guard !isDialogOpen else { NSSound.beep(); return }
        perform(command)
    }

    static func command(from notification: Notification) -> BrowserCommand? {
        (notification.object as? BrowserCommandPayload)?.command
    }

    static func assign(_ command: BrowserCommand, to menuItem: NSMenuItem) {
        menuItem.representedObject = BrowserCommandPayload(command)
    }

    static func command(from menuItem: NSMenuItem?) -> BrowserCommand? {
        (menuItem?.representedObject as? BrowserCommandPayload)?.command
    }
}

@MainActor
final class BrowserCommandAvailability: ObservableObject {
    static let shared = BrowserCommandAvailability()
    struct PluginEntry: Identifiable {
        let id: UUID
        let title: String
        let icon: NSImage?
    }
    @Published var plugins: [PluginEntry] = []

    @Published var canMerge = false
    @Published var showBuildStatusIcon = AppSettingsStore.shared.showBuildStatusIconColumn
    @Published var showBuildStatusText = AppSettingsStore.shared.showBuildStatusTextColumn
    @Published var canCreateBranch = false
    @Published var canDeleteBranch = false
    @Published var canCheckoutBranch = false
    @Published var canCheckoutRevision = false
    @Published var canCreateTag = false
    @Published var canDeleteTag = false
    @Published var canReset = false
    @Published var canClean = false
    @Published var canBisect = false
    @Published var canReflog = false
    @Published var canPatch = false
    @Published var canArchive = false
    @Published var canManageWorktrees = false
    @Published var canManageSubmodules = false

    @Published var toolbars: [BrowserToolbarState] = []

    @Published var layout = BrowserLayoutPreferences()

    @Published var hasRepository = false

    @Published var isDashboard = false
    @Published var isBareRepository = false

    @Published var selectionEligibility = BrowserCommandEligibility()

    @Published var gridMenuState: RevisionGridMenuModel.State?

    private init() {}
}

extension BrowserCommand {

    static func browseHotkey(_ identifier: String) -> BrowserCommand? {
        switch identifier {
        case "stash": .stash
        case "stashPop": .stashPop
        case "stashStaged": .stashStaged
        case "quickPull": .quickPull
        case "quickFetch": .quickFetch
        case "quickPullOrFetch": .quickPullOrFetch
        case "quickPush": .quickPush
        case "toggleLeftPanel": .toggleLeftPanel
        case "gitBash": .openTerminal
        case "focusFilter": .focusFilter
        case "focusNextTab": .focusNextTab(true)
        case "focusPrevTab": .focusNextTab(false)
        case "goToSuperproject": .goToSuperproject
        case "goToSubmodule": .goToSubmodule
        case "goToChild": .revisionGridRestoringFileFocus("revision.navigate.child")
        case "goToParent": .revisionGridRestoringFileFocus("revision.navigate.parent")
        case "toggleArtificialAndHead": .revisionGrid("revision.navigate.toggleArtificial")
        case "openCommitsWithDifftool": .revisionGrid("revision.compare.difftool")
        case "addNotes": .addNotes
        case "openWithDifftool", "openWithDifftoolFirstToLocal", "openWithDifftoolSelectedToLocal",
             "openAsTempFile", "openAsTempFileWith", "findFileInSelectedCommit", "editFile": .fileListCommand(identifier)
        default: nil
        }
    }
}

struct BrowserToolbarState: Equatable, Sendable, Identifiable {
    struct Item: Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        var isVisible: Bool
    }
    let id: String
    var isVisible: Bool
    var items: [Item]
}

struct BrowserCommandEligibility: Equatable, Sendable {

    var singleNormalCommitNotBare = false

    var rebase = false

    var singleNormalCommit = false

    var notBare = false

    static func make(selected: [Commit], isBare: Bool) -> Self {
        let single = selected.count == 1 && !selected[0].isArtificial
        var eligibility = Self()
        eligibility.singleNormalCommit = single
        eligibility.singleNormalCommitNotBare = single && !isBare
        eligibility.rebase = (1...2).contains(selected.count) && selected.allSatisfy { !$0.isArtificial } && !isBare
        eligibility.notBare = !isBare
        return eligibility
    }
}

final class PlaceholderMenuTarget: NSObject {
    static let shared = PlaceholderMenuTarget()

    @objc func perform(_ sender: NSMenuItem) {
        BrowserCommandCenter.perform(
            .unavailable(sender.title.replacingOccurrences(of: "…", with: ""))
        )
    }
}

func placeholderMenuItem(_ title: String, keyEquivalent: String = "") -> NSMenuItem {
    let item = NSMenuItem(
        title: title,
        action: #selector(PlaceholderMenuTarget.perform(_:)),
        keyEquivalent: keyEquivalent
    )
    item.target = PlaceholderMenuTarget.shared
    return item
}

enum ContextMenuImages {
    static let names: [String: String] = [
        "repository.branch.checkout": "BranchCheckout", "repository.branch.create": "Branch", "repository.branch.delete": "BranchDelete",
        "repository.branch.merge": "Merge", "repository.branch.rebase": "Rebase", "repository.branch.rename": "Renamed",
        "repository.branch.reset": "ResetCurrentBranchToHere", "repository.collapse": "CollapseAll", "repository.expand": "ExpandAll",
        "repository.filter": "ShowThisBranchOnly", "repository.folder.create": "BranchCreate", "repository.folder.deleteAll": "BranchDelete",
        "repository.remote.disable": "EyeClosed", "repository.remote.enable": "EyeOpened", "repository.remote.enableFetch": "RemoteEnableAndFetch",
        "repository.remote.fetch": "PullFetch", "repository.remote.manage": "Remotes", "repository.remote.openURL": "Globe", "repository.remote.prune": "PullFetchPrune",
        "repository.remoteBranch.checkout": "BranchCheckout", "repository.remoteBranch.create": "Branch", "repository.remoteBranch.delete": "BranchDelete",
        "repository.remoteBranch.fetch": "Stage", "repository.remoteBranch.fetchCheckout": "BranchCheckout", "repository.remoteBranch.fetchCreate": "Branch",
        "repository.remoteBranch.fetchRebase": "Rebase", "repository.remoteBranch.merge": "Merge", "repository.remoteBranch.pull": "Pull",
        "repository.remoteBranch.rebase": "Rebase", "repository.remoteBranch.reset": "ResetCurrentBranchToHere", "repository.remotes.fetch": "PullFetchAll",
        "repository.remotes.manage": "Remotes", "repository.remotes.prune": "PullFetchPruneAll", "repository.root.moveDown": "ArrowDown",
        "repository.root.moveUp": "ArrowUp", "repository.script": "Console", "repository.sortBy": "SortBy", "repository.sortOrder": "SortBy",
        "repository.submodule.commit": "RepoStateDirtySubmodules", "repository.submodule.open": "FolderOpen", "repository.submodule.openGE": "GitExtensionsLogo16",
        "repository.submodule.reset": "ResetWorkingDirChanges", "repository.submodule.stash": "stash", "repository.submodule.update": "SubmodulesUpdate",
        "repository.submodules.manage": "SubmodulesManage", "repository.submodules.synchronize": "SubmodulesSync", "repository.tag.checkout": "BranchCheckout",
        "repository.tag.createBranch": "Branch", "repository.tag.delete": "BranchDelete", "repository.tag.merge": "Merge", "repository.tag.rebase": "Rebase",
        "repository.tag.reset": "ResetCurrentBranchToHere", "repository.worktree.copyPath": "CopyToClipboard", "repository.worktree.open": "FolderOpen",
        "repository.worktree.show": "BrowseFileExplorer", "revision.artificial.commit": "RepoStateDirty", "revision.artificial.resetChanges": "ResetWorkingDirChanges",
        "revision.bisect.bad": "BisectBad", "revision.bisect.good": "BisectGood", "revision.bisect.skip": "BisectSkip", "revision.bisect.stop": "BisectStop",
        "revision.branch.checkout": "BranchCheckout", "revision.branch.create": "BranchCreate", "revision.branch.delete": "BranchDelete",
        "revision.branch.merge": "Merge", "revision.branch.push": "Push", "revision.branch.rebase": "Rebase", "revision.branch.rename": "Renamed",
        "revision.branch.resetCurrent": "ResetCurrentBranchToHere", "revision.branch.resetOther": "ResetAnotherBranchToHere", "revision.buildReport": "Integration",
        "revision.commit.advanced": "Advanced", "revision.commit.archive": "ArchiveRevision", "revision.commit.checkout": "Checkout",
        "revision.commit.cherryPick": "CherryPick", "revision.commit.revert": "RevertCommit", "revision.compare": "Diff", "revision.copy": "CopyToClipboard",
        "revision.navigate": "GotoCommit", "revision.pullRequestPage": "PullRequest", "revision.script": "Console", "revision.selectInLeftPanel": "FileTree",
        "revision.stash.apply": "stash", "revision.stash.drop": "stash", "revision.stash.pop": "stash", "revision.tag.create": "TagCreate",
        "revision.tag.delete": "TagDelete", "revision.view": "AdvancedSettings"
    ]
    private static let adaptsLightness: Set<String> = [
        "repository.remote.enable", "repository.remote.enableFetch", "repository.remote.disable", "repository.collapse", "repository.expand",
        "repository.branch.create", "repository.remoteBranch.create", "repository.tag.createBranch", "repository.remoteBranch.fetchCreate",
        "revision.pullRequestPage"
    ]

    static func name(for id: String) -> String? {
        if let name = names[id] { return name }
        if id.hasPrefix("revision.selectInLeftPanel.ref.") { return names["revision.selectInLeftPanel"] }
        return nil
    }

    @MainActor
    static func apply(to item: NSMenuItem) {
        guard let id = item.identifier?.rawValue, let name = name(for: id) else { return }
        AppKitFactory.setMenuImage(name, for: item, adaptLightness: adaptsLightness.contains(id))
    }
}

@MainActor
func populatePlaceholderMenu(_ menu: NSMenu, with entries: [ContextMenuEntry]) {
    menu.removeAllItems()
    menu.autoenablesItems = false

    for entry in entries {
        switch entry {
        case .separator:
            menu.addItem(.separator())

        case .command(let id, let title, let isEnabled):
            let item = placeholderMenuItem(title)
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.representedObject = id
            item.isEnabled = isEnabled
            item.toolTip = RepositoryContextMenuBuilder.toolTips[id]
            ContextMenuImages.apply(to: item)
            menu.addItem(item)

        case .submenu(let id, let title, let isEnabled, let children):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id)
            item.representedObject = id
            item.isEnabled = isEnabled
            let childMenu = NSMenu(title: title)
            populatePlaceholderMenu(childMenu, with: children)
            item.submenu = childMenu
            ContextMenuImages.apply(to: item)
            for child in childMenu.items where child.identifier?.rawValue.hasPrefix(id + ".ref.") == true {
                AppKitFactory.setMenuImage(child.identifier?.rawValue.hasPrefix(id + ".ref.refs/remotes/") == true ? "BranchRemote" : "BranchLocal", for: child)
            }
            menu.addItem(item)
        }
    }
}

func menuItem(withIdentifier identifier: String, in menu: NSMenu) -> NSMenuItem? {
    for item in menu.items {
        if item.identifier?.rawValue == identifier { return item }
        if let submenu = item.submenu,
           let nested = menuItem(withIdentifier: identifier, in: submenu) {
            return nested
        }
    }
    return nil
}

func retargetMenuItems(
    in menu: NSMenu,
    where predicate: (String) -> Bool,
    target: AnyObject,
    action: Selector
) {
    for item in menu.items {
        if let identifier = item.identifier?.rawValue, predicate(identifier) {
            item.target = target
            item.action = action
        }
        if let submenu = item.submenu {
            retargetMenuItems(in: submenu, where: predicate, target: target, action: action)
        }
    }
}
