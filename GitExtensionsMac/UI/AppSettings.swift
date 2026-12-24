import GitExtensionsCore
import GitCommands
import AppKit
import Foundation

enum ApplicationTheme: String, Codable, CaseIterable, Sendable {
    case system = "System default"
    case light = "Light"
    case dark = "Dark"
}

enum ApplicationFontRole: String, Codable, CaseIterable {
    case code, application, commit, monospace
    var title: String {
        switch self {
        case .code: "Code font"
        case .application: "Application font"
        case .commit: "Commit font"
        case .monospace: "Monospace font"
        }
    }
}

struct StoredApplicationFont: Codable, Equatable {
    let name: String
    let size: Double

    init(_ font: NSFont) { name = font.fontName; size = font.pointSize }
    var font: NSFont? {
        guard size.isFinite, size > 0, size <= 288 else { return nil }
        return NSFont(name: name, size: size)
    }
}

struct ApplicationFontPreferences: Codable, Equatable {
    var fonts: [ApplicationFontRole: StoredApplicationFont] = [:]
    var showEolMarkerAsGlyph = false

    init() {}
    private enum CodingKeys: String, CodingKey { case fonts, showEolMarkerAsGlyph }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fonts = try values.decodeIfPresent([ApplicationFontRole: StoredApplicationFont].self, forKey: .fonts) ?? [:]
        showEolMarkerAsGlyph = try values.decodeIfPresent(Bool.self, forKey: .showEolMarkerAsGlyph) ?? false
    }

    func font(_ role: ApplicationFontRole, fallback: NSFont) -> NSFont {
        fonts[role]?.font ?? fallback
    }
}

struct BrowseDisplayPreferences: Codable, Equatable, Sendable {
    var showChangedFilesOnCommitButton = true
    var showArtificialRevisionCounts = true
    var showSubmoduleStatus = false
    var showAheadBehind = true
    var quickSearchTimeoutMilliseconds = 4000
    var maximumRevisionCount = 100000

    init() {}
    private enum CodingKeys: String, CodingKey { case showChangedFilesOnCommitButton, showArtificialRevisionCounts, showSubmoduleStatus, showAheadBehind, quickSearchTimeoutMilliseconds, maximumRevisionCount }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        showChangedFilesOnCommitButton = try values.decodeIfPresent(Bool.self, forKey: .showChangedFilesOnCommitButton) ?? true
        showArtificialRevisionCounts = try values.decodeIfPresent(Bool.self, forKey: .showArtificialRevisionCounts) ?? true
        showSubmoduleStatus = try values.decodeIfPresent(Bool.self, forKey: .showSubmoduleStatus) ?? false
        showAheadBehind = try values.decodeIfPresent(Bool.self, forKey: .showAheadBehind) ?? true
        quickSearchTimeoutMilliseconds = try values.decodeIfPresent(Int.self, forKey: .quickSearchTimeoutMilliseconds) ?? 4000
        maximumRevisionCount = max(0, try values.decodeIfPresent(Int.self, forKey: .maximumRevisionCount) ?? 100000)
    }

    func commitTitle(changedFiles: Int) -> String {
        showChangedFilesOnCommitButton ? "Commit (\(changedFiles))" : "Commit"
    }

    func branchCounts(ahead: Int, behind: Int) -> String {
        showAheadBehind && (ahead > 0 || behind > 0) ? " ↑\(ahead) ↓\(behind)" : ""
    }
}

struct AppPreferences: Codable, Equatable, Sendable {

    var reopenLastRepository = false

    var maximumRecentRepositories = 20
    var theme: ApplicationTheme = .system
    var mergeCommonParentLanes = true
    var straightenGraphDiagonals = true
    var renderGraphWithDiagonals = true
    var diffContextLines = 3
    var ignoreWhitespace = false
    var defaultAllowEmpty = false
    var autoStashDuringRebase = false
    var gitExecutablePath = "/usr/bin/git"
    var sshPath = ""
    var editorPath = ""
    var shellPath = "/bin/zsh"
    var defaultShell = "terminal"
    var externalDiffToolPath = ""
    var externalMergeToolPath = ""
    var signingKey = ""

    var openSubmoduleDiffInSeparateWindow = false
    var automaticContinuousScroll = false
    var automaticContinuousScrollDelay = 600
    var outputHistoryDepth = 20
    var showConsoleTab = true
    var showOutputHistoryAsTab = true
    var outputHistoryPanelVisible = false
    var provideAutocompletion = true
    var showErrorsWhenStagingFiles = true
    var dontShowHelpImages = false
    var truncatePathMethod: TruncatePathMethod = .none
    var composeCommitMessages = true

    init() {}
    private enum CodingKeys: String, CodingKey {
        case reopenLastRepository, maximumRecentRepositories, theme, mergeCommonParentLanes, straightenGraphDiagonals, renderGraphWithDiagonals, diffContextLines, ignoreWhitespace, defaultAllowEmpty, autoStashDuringRebase, gitExecutablePath, editorPath, shellPath, externalDiffToolPath, externalMergeToolPath, signingKey, openSubmoduleDiffInSeparateWindow, automaticContinuousScroll, automaticContinuousScrollDelay, outputHistoryDepth, showOutputHistoryAsTab, outputHistoryPanelVisible
        case showConsoleTab, provideAutocompletion, showErrorsWhenStagingFiles, dontShowHelpImages, truncatePathMethod, composeCommitMessages, sshPath, defaultShell
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        let defaults = AppPreferences()
        reopenLastRepository = value(.reopenLastRepository, defaults.reopenLastRepository)
        maximumRecentRepositories = value(.maximumRecentRepositories, defaults.maximumRecentRepositories)
        theme = value(.theme, defaults.theme)
        mergeCommonParentLanes = value(.mergeCommonParentLanes, defaults.mergeCommonParentLanes)
        straightenGraphDiagonals = value(.straightenGraphDiagonals, defaults.straightenGraphDiagonals)
        renderGraphWithDiagonals = value(.renderGraphWithDiagonals, defaults.renderGraphWithDiagonals)
        diffContextLines = value(.diffContextLines, defaults.diffContextLines)
        ignoreWhitespace = value(.ignoreWhitespace, defaults.ignoreWhitespace)
        defaultAllowEmpty = value(.defaultAllowEmpty, defaults.defaultAllowEmpty)
        autoStashDuringRebase = value(.autoStashDuringRebase, defaults.autoStashDuringRebase)
        gitExecutablePath = value(.gitExecutablePath, defaults.gitExecutablePath)
        sshPath = value(.sshPath, defaults.sshPath)
        editorPath = value(.editorPath, defaults.editorPath)
        shellPath = value(.shellPath, defaults.shellPath)
        defaultShell = value(.defaultShell, defaults.defaultShell)
        externalDiffToolPath = value(.externalDiffToolPath, defaults.externalDiffToolPath)
        externalMergeToolPath = value(.externalMergeToolPath, defaults.externalMergeToolPath)
        signingKey = value(.signingKey, defaults.signingKey)
        openSubmoduleDiffInSeparateWindow = value(.openSubmoduleDiffInSeparateWindow, defaults.openSubmoduleDiffInSeparateWindow)
        automaticContinuousScroll = value(.automaticContinuousScroll, defaults.automaticContinuousScroll)
        automaticContinuousScrollDelay = value(.automaticContinuousScrollDelay, defaults.automaticContinuousScrollDelay)
        outputHistoryDepth = max(0, value(.outputHistoryDepth, defaults.outputHistoryDepth))
        showConsoleTab = value(.showConsoleTab, defaults.showConsoleTab)
        showOutputHistoryAsTab = value(.showOutputHistoryAsTab, defaults.showOutputHistoryAsTab)
        outputHistoryPanelVisible = value(.outputHistoryPanelVisible, defaults.outputHistoryPanelVisible)
        provideAutocompletion = value(.provideAutocompletion, defaults.provideAutocompletion)
        showErrorsWhenStagingFiles = value(.showErrorsWhenStagingFiles, defaults.showErrorsWhenStagingFiles)
        dontShowHelpImages = value(.dontShowHelpImages, defaults.dontShowHelpImages)
        truncatePathMethod = value(.truncatePathMethod, defaults.truncatePathMethod)
        composeCommitMessages = value(.composeCommitMessages, defaults.composeCommitMessages)
    }
}

enum TruncatePathMethod: String, Codable, CaseIterable, Sendable {
    case none = "None"
    case compact = "Compact"
    case trimStart = "TrimStart"
    case fileNameOnly = "FileNameOnly"

    var keepsFullWidth: Bool { self == .none || self == .fileNameOnly }

    var lineBreakMode: NSLineBreakMode {
        switch self {
        case .none, .fileNameOnly: .byClipping
        case .compact: .byTruncatingMiddle
        case .trimStart: .byTruncatingHead
        }
    }

    func title(path: String, oldPath: String?) -> String {
        guard self == .fileNameOnly else { return oldPath.map { "\(path) (\($0))" } ?? path }
        let name = Self.fileName(path)
        guard let oldPath else { return name }
        let oldName = Self.fileName(oldPath)
        return oldName == name ? name : "\(name) (\(oldName))"
    }

    func filterKeys(path: String, oldPath: String?) -> [String] {
        let trimmed = [path, oldPath].compactMap { $0 }.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        return self == .fileNameOnly ? trimmed.map(Self.fileName) : trimmed
    }

    private static func fileName(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (trimmed as NSString).lastPathComponent
    }
}

enum PullActionPreference: String, Codable, CaseIterable, Sendable {
    case openDialog
    case merge
    case rebase
    case fetch
    case fetchAll
    case fetchPruneAll
}

enum PullAutoPopPreference: String, Codable, CaseIterable, Sendable {
    case ask
    case always
    case never
}

struct PullPreferences: Codable, Equatable, Sendable {
    var defaultAction: PullActionPreference = .merge
    var formAction: PullActionPreference = .merge
    var autoStash = false
    var autoPopStash: PullAutoPopPreference = .ask
    var includeUntrackedInAutoStash = false
    var recentURLs: [String] = []
    var helpExpanded = true
    var closeProcessOnSuccess = false
    var confirmFetchAndPruneAll = true
}

struct RepositoryCreationPreferences: Codable, Equatable, Sendable {
    var recentSources: [String] = []
    var cloneDestinationPath = ""
    var cloneWindowWidth = 647.0
    var cloneWindowHeight = 359.0
    var initWindowWidth = 542.0
    var initWindowHeight = 174.0
    var cloneInitializeAllSubmodules = true

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        recentSources = try values.decodeIfPresent([String].self, forKey: .recentSources) ?? []
        cloneDestinationPath = try values.decodeIfPresent(String.self, forKey: .cloneDestinationPath) ?? ""
        cloneWindowWidth = try values.decodeIfPresent(Double.self, forKey: .cloneWindowWidth) ?? 647
        cloneWindowHeight = try values.decodeIfPresent(Double.self, forKey: .cloneWindowHeight) ?? 359
        initWindowWidth = try values.decodeIfPresent(Double.self, forKey: .initWindowWidth) ?? 542
        initWindowHeight = try values.decodeIfPresent(Double.self, forKey: .initWindowHeight) ?? 174
        cloneInitializeAllSubmodules = try values.decodeIfPresent(Bool.self, forKey: .cloneInitializeAllSubmodules) ?? true
    }
}

struct ResetPreferences: Codable, Equatable, Sendable {
    var checkoutOtherBranchAfterReset = true
}

struct RebasePreferences: Codable, Equatable, Sendable {
    var helpExpanded = true
}

struct CherryPickPreferences: Codable, Equatable, Sendable {
    var automaticallyCommit = false
    var addReference = false
}

struct StashPreferences: Codable, Equatable, Sendable {
    var keepIndex = false
    var includeUntracked = false
    var dontConfirmDrop = false
    var showStashCount = false
    var showStashesInRepositoryTree = true
    var windowWidth = 708.0
    var windowHeight = 520.0
    var dividerPosition = 280.0
}

struct RevisionGridPreferences: Codable, Equatable, Sendable {
    var showGraphColumn = true
    var showNotesColumn = false

    var showAuthorAvatarColumn = true
    var showAuthorNameColumn = true
    var showDateColumn = true
    var showObjectIDColumn = true
    var showAuthorDate = true
    var relativeDate = true
    var showCommitBody = true
    var showRemoteBranches = true
    var showArtificialCommits = true
    var showStashes = true
    var maxStashesWithUntrackedFiles = 10
    var showGitNotes = false
    var showSessionRefs = false
    var sessionRefsFilters = RevisionReadOptions.defaultSessionRefsFilters
    var showOnlyFirstParent = false
    var hideMergeCommits = false
    var showSimplifyByDecoration = false
    var fullHistoryInFileHistory = false
    var simplifyMergesInFileHistory = false
    var followRenamesInFileHistory = true
    var followRenamesInFileHistoryExactOnly = false
    var loadFileHistoryOnShow = true
    var loadBlameOnShow = true
    var useBrowseForFileHistory = true
    var showSuperprojectTags = false
    var showSuperprojectBranches = true
    var showSuperprojectRemoteBranches = false

    var showAnnotatedTagsMessages = true

    var showRevisionGridTooltips = true
    var showGpgInformation = true

    var revisionFilterHistory: [String] = []

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = RevisionGridPreferences()
        func value<T: Decodable>(_ key: CodingKeys, _ current: T) throws -> T { try values.decodeIfPresent(T.self, forKey: key) ?? current }
        showGraphColumn = try value(.showGraphColumn, fallback.showGraphColumn)
        showNotesColumn = try value(.showNotesColumn, fallback.showNotesColumn)
        showAuthorAvatarColumn = try value(.showAuthorAvatarColumn, fallback.showAuthorAvatarColumn)
        showAuthorNameColumn = try value(.showAuthorNameColumn, fallback.showAuthorNameColumn)
        showDateColumn = try value(.showDateColumn, fallback.showDateColumn)
        showObjectIDColumn = try value(.showObjectIDColumn, fallback.showObjectIDColumn)
        showAuthorDate = try value(.showAuthorDate, fallback.showAuthorDate)
        relativeDate = try value(.relativeDate, fallback.relativeDate)
        showCommitBody = try value(.showCommitBody, fallback.showCommitBody)
        showRemoteBranches = try value(.showRemoteBranches, fallback.showRemoteBranches)
        showArtificialCommits = try value(.showArtificialCommits, fallback.showArtificialCommits)
        showStashes = try value(.showStashes, fallback.showStashes)
        maxStashesWithUntrackedFiles = try value(.maxStashesWithUntrackedFiles, fallback.maxStashesWithUntrackedFiles)
        showGitNotes = try value(.showGitNotes, fallback.showGitNotes)
        showSessionRefs = try value(.showSessionRefs, fallback.showSessionRefs)
        sessionRefsFilters = try value(.sessionRefsFilters, fallback.sessionRefsFilters)
        showOnlyFirstParent = try value(.showOnlyFirstParent, fallback.showOnlyFirstParent)
        hideMergeCommits = try value(.hideMergeCommits, fallback.hideMergeCommits)
        showSimplifyByDecoration = try value(.showSimplifyByDecoration, fallback.showSimplifyByDecoration)
        fullHistoryInFileHistory = try value(.fullHistoryInFileHistory, fallback.fullHistoryInFileHistory)
        simplifyMergesInFileHistory = try value(.simplifyMergesInFileHistory, fallback.simplifyMergesInFileHistory)
        followRenamesInFileHistory = try value(.followRenamesInFileHistory, fallback.followRenamesInFileHistory)
        followRenamesInFileHistoryExactOnly = try value(.followRenamesInFileHistoryExactOnly, fallback.followRenamesInFileHistoryExactOnly)
        loadFileHistoryOnShow = try value(.loadFileHistoryOnShow, fallback.loadFileHistoryOnShow)
        loadBlameOnShow = try value(.loadBlameOnShow, fallback.loadBlameOnShow)
        useBrowseForFileHistory = try value(.useBrowseForFileHistory, fallback.useBrowseForFileHistory)
        showSuperprojectTags = try value(.showSuperprojectTags, fallback.showSuperprojectTags)
        showSuperprojectBranches = try value(.showSuperprojectBranches, fallback.showSuperprojectBranches)
        showSuperprojectRemoteBranches = try value(.showSuperprojectRemoteBranches, fallback.showSuperprojectRemoteBranches)
        showAnnotatedTagsMessages = try value(.showAnnotatedTagsMessages, fallback.showAnnotatedTagsMessages)
        showRevisionGridTooltips = try value(.showRevisionGridTooltips, fallback.showRevisionGridTooltips)
        showGpgInformation = try value(.showGpgInformation, fallback.showGpgInformation)
        revisionFilterHistory = try value(.revisionFilterHistory, fallback.revisionFilterHistory)
    }
}

extension RevisionSortOrder {
    var settingsTitle: String {
        switch self {
        case .gitDefault: "GitDefault"
        case .authorDate: "AuthorDate"
        case .topology: "Topology"
        }
    }
}

struct RevisionGridRuntimeSettings: Codable, Equatable, Sendable {
    var sortOrder: RevisionSortOrder = .gitDefault
    var showCurrentBranchOnly = false
    var branchFilterEnabled = false
    var showReflogReferences = false
}

struct CommitInfoPreferences: Codable, Equatable, Sendable {
    var showContainedInBranchesLocal = true
    var showContainedInBranchesRemote = false
    var showContainedInBranchesRemoteIfNoLocal = false
    var showContainedInTags = true
    var showTagThisCommitDerivesFrom = true

    var showContainedInBranches: Bool {
        showContainedInBranchesLocal || showContainedInBranchesRemote || showContainedInBranchesRemoteIfNoLocal
    }

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = CommitInfoPreferences()
        func value(_ key: CodingKeys, _ current: Bool) -> Bool { ((try? values.decodeIfPresent(Bool.self, forKey: key)) ?? nil) ?? current }
        showContainedInBranchesLocal = value(.showContainedInBranchesLocal, fallback.showContainedInBranchesLocal)
        showContainedInBranchesRemote = value(.showContainedInBranchesRemote, fallback.showContainedInBranchesRemote)
        showContainedInBranchesRemoteIfNoLocal = value(.showContainedInBranchesRemoteIfNoLocal, fallback.showContainedInBranchesRemoteIfNoLocal)
        showContainedInTags = value(.showContainedInTags, fallback.showContainedInTags)
        showTagThisCommitDerivesFrom = value(.showTagThisCommitDerivesFrom, fallback.showTagThisCommitDerivesFrom)
    }
}

struct TagPreferences: Codable, Equatable, Sendable {
    var showTagsInRevisionGrid = true
    var showTagsInRepositoryTree = true
}

enum RepositoryTreeRoot: String, Codable, CaseIterable, Sendable {
    case branches
    case remotes
    case worktrees
    case tags
    case submodules
    case stashes

    var title: String {
        switch self {
        case .branches: "Branches"
        case .remotes: "Remotes"
        case .worktrees: "Worktrees"
        case .tags: "Tags"
        case .submodules: "Submodules"
        case .stashes: "Stashes"
        }
    }
}

enum RepositoryTreeSortOrder: String, Codable, CaseIterable, Sendable {
    case ascending
    case descending

    var settingsTitle: String { self == .ascending ? "A ↓ Z" : "Z ↑ A" }
}

enum RepositoryTreeSortBy: String, Codable, CaseIterable, Sendable {
    case gitDefault
    case authorDate
    case committerDate
    case creatorDate
    case taggerDate
    case alphaNumeric
    case version
    case objectSize
    case originatingRemote

    var title: String {
        switch self {
        case .gitDefault: "Git default"
        case .authorDate: "Author date"
        case .committerDate: "Committer date"
        case .creatorDate: "Creator date"
        case .taggerDate: "Tagger date"
        case .alphaNumeric: "Alpha-numeric"
        case .version: "Version"
        case .objectSize: "Object size"
        case .originatingRemote: "Originating remote"
        }
    }
}

struct RepositoryTreePreferences: Codable, Equatable, Sendable {
    var visibleRoots = Set(RepositoryTreeRoot.allCases)
    var rootOrder = RepositoryTreeRoot.allCases
    var sortBy: RepositoryTreeSortBy = .gitDefault
    var sortOrder: RepositoryTreeSortOrder = .descending
    var prioritizedBranchNames = CommitInfoPresentation.prioritizedBranchNames
    var prioritizedRemoteNames = CommitInfoPresentation.prioritizedRemoteNames

    init() {}

    private enum CodingKeys: String, CodingKey {
        case visibleRoots, rootOrder, sortBy, sortOrder, prioritizedBranchNames, prioritizedRemoteNames
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        visibleRoots = try container.decodeIfPresent(Set<RepositoryTreeRoot>.self, forKey: .visibleRoots)
            ?? Set(RepositoryTreeRoot.allCases)
        rootOrder = try container.decodeIfPresent([RepositoryTreeRoot].self, forKey: .rootOrder)
            ?? RepositoryTreeRoot.allCases
        sortBy = try container.decodeIfPresent(RepositoryTreeSortBy.self, forKey: .sortBy) ?? .gitDefault
        sortOrder = try container.decodeIfPresent(RepositoryTreeSortOrder.self, forKey: .sortOrder) ?? .descending
        prioritizedBranchNames = try container.decodeIfPresent(String.self, forKey: .prioritizedBranchNames)
            ?? CommitInfoPresentation.prioritizedBranchNames
        prioritizedRemoteNames = try container.decodeIfPresent(String.self, forKey: .prioritizedRemoteNames)
            ?? CommitInfoPresentation.prioritizedRemoteNames
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(visibleRoots, forKey: .visibleRoots)
        try container.encode(rootOrder, forKey: .rootOrder)
        try container.encode(sortBy, forKey: .sortBy)
        try container.encode(sortOrder, forKey: .sortOrder)
        try container.encode(prioritizedBranchNames, forKey: .prioritizedBranchNames)
        try container.encode(prioritizedRemoteNames, forKey: .prioritizedRemoteNames)
    }

    mutating func normalize() {
        var seen = Set<RepositoryTreeRoot>()
        rootOrder = rootOrder.filter { seen.insert($0).inserted }
        rootOrder.append(contentsOf: RepositoryTreeRoot.allCases.filter { seen.insert($0).inserted })
        visibleRoots.formIntersection(RepositoryTreeRoot.allCases)
    }
}

struct BrowserLayoutPreferences: Codable, Equatable, Sendable {
    enum CommitInfoPosition: Int, Codable, Sendable, CaseIterable {
        case belowList, leftwardFromList, rightwardFromList
    }
    struct Splitter: Codable, Equatable, Sendable {
        var distance: Double
        var size: Double
    }
    var commitInfoPosition = CommitInfoPosition.belowList
    var showSplitViewLayout = true
    var leftPanelCollapsed = false

    var toolbarItemVisibility: [String: Bool] = [:]
    var splitters: [String: Splitter] = [:]

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        commitInfoPosition = try values.decodeIfPresent(CommitInfoPosition.self, forKey: .commitInfoPosition) ?? .belowList
        showSplitViewLayout = try values.decodeIfPresent(Bool.self, forKey: .showSplitViewLayout) ?? true
        leftPanelCollapsed = try values.decodeIfPresent(Bool.self, forKey: .leftPanelCollapsed) ?? false
        toolbarItemVisibility = try values.decodeIfPresent([String: Bool].self, forKey: .toolbarItemVisibility) ?? [:]
        splitters = try values.decodeIfPresent([String: Splitter].self, forKey: .splitters) ?? [:]
    }

    static func restoredDistance(_ saved: Splitter?, size: Double, fixed: RetainingSplitViewController.ResizeBehavior) -> Double? {
        guard let saved, saved.size > 0, saved.distance > 0, size > 0 else { return nil }
        if saved.size == size { return saved.distance }
        switch fixed {
        case .proportional: return size * saved.distance / saved.size
        case .fixedLeadingPane: return saved.distance
        case .fixedTrailingPane: return size - (saved.size - saved.distance)
        }
    }
}

struct RemoteManagementPreferences: Codable, Equatable, Sendable {
    var recentURLs: [String] = []
    var windowWidth = 950.0
    var windowHeight = 470.0
}

struct MergePreferences: Codable, Equatable, Sendable {
    var noCommit = false
    var noFastForward = false
    var addLogMessages = false
    var logMessagesCount = 20
    var helpExpanded = true
}

enum CheckoutLocalChangesPreference: String, Codable, CaseIterable, Sendable {
    case keep
    case merge
    case stash
    case force
}

struct ConfirmationPreferences: Codable, Equatable, Sendable {
    var dontConfirmRebase = false
    var dontConfirmResolveConflicts = false
    var dontConfirmCommitAfterConflictsResolved = false
    var dontConfirmSecondAbortConfirmation = false
    var dontConfirmSwitchWorktree = false
    var dontConfirmUpdateSubmodulesOnCheckout: Bool?

    init() {}
    private enum CodingKeys: String, CodingKey {
        case dontConfirmRebase, dontConfirmResolveConflicts, dontConfirmCommitAfterConflictsResolved
        case dontConfirmSecondAbortConfirmation, dontConfirmSwitchWorktree, dontConfirmUpdateSubmodulesOnCheckout
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> Bool { ((try? values.decodeIfPresent(Bool.self, forKey: key)) ?? nil) ?? false }
        dontConfirmRebase = value(.dontConfirmRebase)
        dontConfirmResolveConflicts = value(.dontConfirmResolveConflicts)
        dontConfirmCommitAfterConflictsResolved = value(.dontConfirmCommitAfterConflictsResolved)
        dontConfirmSecondAbortConfirmation = value(.dontConfirmSecondAbortConfirmation)
        dontConfirmSwitchWorktree = value(.dontConfirmSwitchWorktree)
        dontConfirmUpdateSubmodulesOnCheckout = (try? values.decodeIfPresent(Bool.self, forKey: .dontConfirmUpdateSubmodulesOnCheckout)) ?? nil
    }
}

struct CheckoutBranchPreferences: Codable, Equatable, Sendable {
    var checkForUncommittedChanges = true
    var alwaysShowDialog = false
    var localChangesAction: CheckoutLocalChangesPreference = .keep
    var useDefaultLocalChangesAction = false
    var createLocalBranchForRemote = false
    var autoPopStash: PullAutoPopPreference = .ask
    var confirmDirectCheckout = false
    var dontConfirmDeleteUnmerged = false
    var autoNormaliseBranchName = true
    var branchNameReplacement = "_"
    var updateSubmodulesOnCheckout: Bool? = nil
    var checkoutWindowWidth = 626.0
    var createWindowWidth = 580.0
    var deleteWindowWidth = 420.0
    var renameWindowWidth = 484.0
}

enum PushRejectedActionPreference: String, Codable, CaseIterable, Sendable {
    case ask
    case none
    case defaultPull
    case rebase
    case merge
}

struct PushPreferences: Codable, Equatable, Sendable {
    var recursiveSubmodules: RepositoryPushSubmoduleMode = .check
    var recentURLs: [String] = []
    var showAdvancedOptions = false
    var confirmNewBranch = true
    var confirmAddTrackingReference = true
    var rejectedAction: PushRejectedActionPreference = .ask
    var loadRemoteBranchesDirectly = false
}

struct CommitMessageTemplate: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var name = ""
    var text = ""
    var expandsBranchRegularExpressions = false
}

struct CommitValidationPreferences: Codable, Equatable, Sendable {
    var maximumSubjectLength = 0
    var maximumLineLength = 0
    var requireEmptySecondLine = false
    var indentAfterFirstLine = true
    var autoWrap = true
    var regularExpression = ""
}

typealias SplitterSetting = BrowserLayoutPreferences.Splitter

struct CommitPreferences: Codable, Equatable, Sendable {
    var historyLimit = 6
    var showOnlyMyMessages = false
    var ensureSecondLineEmpty = true
    var rememberAmendState = true
    var closeAfterCommit = true
    var closeAfterLastCommit = true
    var refreshOnFocus = false
    var selectStagedOnMessageFocus = true
    var showCommitAndPush = true
    var showResetUnstaged = true
    var showResetAll = true
    var confirmAmend = true
    var confirmDetachedHead = true
    var forceWithLeaseAfterAmend = false
    var lastCommitMessage = ""
    var templates: [CommitMessageTemplate] = []
    var validation = CommitValidationPreferences()
    var windowWidth = 918.0
    var windowHeight = 644.0
}

enum FileStatusGrouping: String, Codable, CaseIterable, Sendable {
    case path
    case fileExtension
    case status
}

struct BlamePreferences: Codable, Equatable, Sendable {
    var ignoreWhitespace = true
    var detectCopyInFile = false
    var detectCopyInAll = false
    var displayAuthorFirst = false
    var showAuthor = true
    var showAuthorDate = true
    var showAuthorTime = true
    var showLineNumbers = false
    var showOriginalFilePath = true
    var showAuthorAvatar = true

    var useDiffViewerForBlame = false

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BlamePreferences()
        ignoreWhitespace = try values.decodeIfPresent(Bool.self, forKey: .ignoreWhitespace) ?? defaults.ignoreWhitespace
        detectCopyInFile = try values.decodeIfPresent(Bool.self, forKey: .detectCopyInFile) ?? defaults.detectCopyInFile
        detectCopyInAll = try values.decodeIfPresent(Bool.self, forKey: .detectCopyInAll) ?? defaults.detectCopyInAll
        displayAuthorFirst = try values.decodeIfPresent(Bool.self, forKey: .displayAuthorFirst) ?? defaults.displayAuthorFirst
        showAuthor = try values.decodeIfPresent(Bool.self, forKey: .showAuthor) ?? defaults.showAuthor
        showAuthorDate = try values.decodeIfPresent(Bool.self, forKey: .showAuthorDate) ?? defaults.showAuthorDate
        showAuthorTime = try values.decodeIfPresent(Bool.self, forKey: .showAuthorTime) ?? defaults.showAuthorTime
        showLineNumbers = try values.decodeIfPresent(Bool.self, forKey: .showLineNumbers) ?? defaults.showLineNumbers
        showOriginalFilePath = try values.decodeIfPresent(Bool.self, forKey: .showOriginalFilePath) ?? defaults.showOriginalFilePath
        showAuthorAvatar = try values.decodeIfPresent(Bool.self, forKey: .showAuthorAvatar) ?? defaults.showAuthorAvatar
        useDiffViewerForBlame = try values.decodeIfPresent(Bool.self, forKey: .useDiffViewerForBlame) ?? defaults.useDiffViewerForBlame
    }
}

struct FileStatusListPreferences: Codable, Equatable, Sendable {
    var grouping: FileStatusGrouping = .path
    var isTreeMode = true
    var usesDenseTree = false
    var showsGroupNodesInFlatList = false

    var showDiffForAllParents = true

    var showFindInCommitFilesGitGrep = false

    var findInFilesGitGrepTypeIndex = 1

    var gitGrepUserArguments = ""
    var gitGrepIgnoreCase = false
    var gitGrepMatchWholeWord = false

    var hiddenToolbarItems: [String] = []

    init(
        grouping: FileStatusGrouping = .path,
        isTreeMode: Bool = true,
        usesDenseTree: Bool = false,
        showsGroupNodesInFlatList: Bool = false
    ) {
        self.grouping = grouping
        self.isTreeMode = isTreeMode
        self.usesDenseTree = usesDenseTree
        self.showsGroupNodesInFlatList = showsGroupNodesInFlatList
    }

    var grepOptions: GitGrepOptions {
        GitGrepOptions(userArguments: gitGrepUserArguments, ignoreCase: gitGrepIgnoreCase, matchWholeWord: gitGrepMatchWholeWord)
    }

    private enum CodingKeys: String, CodingKey {
        case grouping, isTreeMode, usesDenseTree, showsGroupNodesInFlatList, showDiffForAllParents,
             showFindInCommitFilesGitGrep, findInFilesGitGrepTypeIndex, gitGrepUserArguments, gitGrepIgnoreCase,
             gitGrepMatchWholeWord, hiddenToolbarItems
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        let defaults = FileStatusListPreferences()
        grouping = value(.grouping, defaults.grouping)
        isTreeMode = value(.isTreeMode, defaults.isTreeMode)
        usesDenseTree = value(.usesDenseTree, defaults.usesDenseTree)
        showsGroupNodesInFlatList = value(.showsGroupNodesInFlatList, defaults.showsGroupNodesInFlatList)
        showDiffForAllParents = value(.showDiffForAllParents, defaults.showDiffForAllParents)
        showFindInCommitFilesGitGrep = value(.showFindInCommitFilesGitGrep, defaults.showFindInCommitFilesGitGrep)
        findInFilesGitGrepTypeIndex = value(.findInFilesGitGrepTypeIndex, defaults.findInFilesGitGrepTypeIndex)
        gitGrepUserArguments = value(.gitGrepUserArguments, defaults.gitGrepUserArguments)
        gitGrepIgnoreCase = value(.gitGrepIgnoreCase, defaults.gitGrepIgnoreCase)
        gitGrepMatchWholeWord = value(.gitGrepMatchWholeWord, defaults.gitGrepMatchWholeWord)
        hiddenToolbarItems = value(.hiddenToolbarItems, defaults.hiddenToolbarItems)
    }
}

struct FileViewerPreferences: Codable, Equatable, Sendable {
    var usesHistogram = false
    var whitespace: DiffWhitespaceMode = .none
    var contextLines = 3
    var showsEntireFile = false
    var treatsAllFilesAsText = false
    var showsNonPrintingCharacters = false
    var showsSyntaxHighlighting = true
    var textEncoding: RepositoryTextEncoding = .automatic
    var diffAppearance: DiffDisplayAppearance = .patch
    var useGitColoring = true
    var reverseGitColoring = true
    var verticalRulerPosition = 0
    var omitUninterestingDiff = false
    var showAvailableDiffTools = true
    var maxDiffFileSizeMegabytes = FilePreviewLimit.defaultMegabytes {
        didSet { maxDiffFileSizeMegabytes = FilePreviewLimit.clamped(maxDiffFileSizeMegabytes) }
    }

    init() {}
    private enum CodingKeys: String, CodingKey {
        case usesHistogram, whitespace, contextLines, showsEntireFile, treatsAllFilesAsText
        case showsNonPrintingCharacters, showsSyntaxHighlighting, textEncoding, diffAppearance, useGitColoring, reverseGitColoring
        case verticalRulerPosition, omitUninterestingDiff, showAvailableDiffTools, maxDiffFileSizeMegabytes
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        usesHistogram = try values.decodeIfPresent(Bool.self, forKey: .usesHistogram) ?? false
        whitespace = try values.decodeIfPresent(DiffWhitespaceMode.self, forKey: .whitespace) ?? .none
        contextLines = try values.decodeIfPresent(Int.self, forKey: .contextLines) ?? 3
        showsEntireFile = try values.decodeIfPresent(Bool.self, forKey: .showsEntireFile) ?? false
        treatsAllFilesAsText = try values.decodeIfPresent(Bool.self, forKey: .treatsAllFilesAsText) ?? false
        showsNonPrintingCharacters = try values.decodeIfPresent(Bool.self, forKey: .showsNonPrintingCharacters) ?? false
        showsSyntaxHighlighting = try values.decodeIfPresent(Bool.self, forKey: .showsSyntaxHighlighting) ?? true
        textEncoding = try values.decodeIfPresent(RepositoryTextEncoding.self, forKey: .textEncoding) ?? .automatic
        diffAppearance = (try? values.decodeIfPresent(DiffDisplayAppearance.self, forKey: .diffAppearance)) ?? .patch
        useGitColoring = try values.decodeIfPresent(Bool.self, forKey: .useGitColoring) ?? true
        reverseGitColoring = try values.decodeIfPresent(Bool.self, forKey: .reverseGitColoring) ?? true
        verticalRulerPosition = min(1000, max(0, try values.decodeIfPresent(Int.self, forKey: .verticalRulerPosition) ?? 0))
        omitUninterestingDiff = try values.decodeIfPresent(Bool.self, forKey: .omitUninterestingDiff) ?? false
        showAvailableDiffTools = try values.decodeIfPresent(Bool.self, forKey: .showAvailableDiffTools) ?? true
        maxDiffFileSizeMegabytes = FilePreviewLimit.clamped(
            try values.decodeIfPresent(Int.self, forKey: .maxDiffFileSizeMegabytes) ?? FilePreviewLimit.defaultMegabytes)
    }

    func availableDiffTools(_ loaded: [String]) -> [String] {
        showAvailableDiffTools && loaded.count > 1 ? loaded : []
    }

    var diffOptions: FileDiffOptions {
        var options = FileDiffOptions(
            whitespace: whitespace,
            contextLines: contextLines,
            showsEntireFile: showsEntireFile,
            treatsAllFilesAsText: treatsAllFilesAsText,
            usesHistogram: usesHistogram,
            appearance: diffAppearance,
            difftasticSyntaxHighlighting: diffAppearance == .difftastic ? showsSyntaxHighlighting : true,
            useGitColoring: useGitColoring,
            reverseGitColoring: reverseGitColoring,
            textEncoding: textEncoding
        )
        options.omitsUninterestingCombinedDiff = omitUninterestingDiff
        return options
    }
}

struct FileViewerRememberPreferences: Codable, Equatable, Sendable {
    var whitespace = true
    var entireFile = false
    var nonPrinting = false
    var contextLines = false
    var syntaxHighlighting = true
    var diffAppearance = false

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        whitespace = try values.decodeIfPresent(Bool.self, forKey: .whitespace) ?? true
        entireFile = try values.decodeIfPresent(Bool.self, forKey: .entireFile) ?? false
        nonPrinting = try values.decodeIfPresent(Bool.self, forKey: .nonPrinting) ?? false
        contextLines = try values.decodeIfPresent(Bool.self, forKey: .contextLines) ?? false
        syntaxHighlighting = try values.decodeIfPresent(Bool.self, forKey: .syntaxHighlighting) ?? true
        diffAppearance = try values.decodeIfPresent(Bool.self, forKey: .diffAppearance) ?? false
    }
}

enum CommitMessageValidationIssue: Equatable, Sendable {
    case subjectTooLong(actual: Int, maximum: Int)
    case lineTooLong(String)
    case secondLineMustBeEmpty
    case regularExpressionMismatch(String)

    var localizedDescription: String {
        switch self {
        case .subjectTooLong:
            "First line of commit message contains too many characters.\nDo you want to continue?"
        case .lineTooLong(let line):
            "The following line of commit message contains too many characters:\n\n\(line)\n\nDo you want to continue?"
        case .secondLineMustBeEmpty:
            "Second line of commit message is not empty.\nDo you want to continue?"
        case .regularExpressionMismatch:
            "Commit message does not match RegEx.\nDo you want to continue?"
        }
    }
}

enum CommitMessageValidator {
    static func issues(
        in message: String,
        preferences: CommitValidationPreferences,
        skipRegularExpression: Bool = false,
        regularExpressionText: String? = nil
    ) -> [CommitMessageValidationIssue] {
        let lines = message.components(separatedBy: .newlines)
        var result: [CommitMessageValidationIssue] = []
        if preferences.maximumSubjectLength > 0,
           let subject = lines.first(where: { !$0.isEmpty }),
           subject.count > preferences.maximumSubjectLength {
            result.append(.subjectTooLong(actual: subject.count, maximum: preferences.maximumSubjectLength))
        }
        if preferences.maximumLineLength > 0 {
            for line in lines where line.count > preferences.maximumLineLength {
                result.append(.lineTooLong(line))
            }
        }
        if preferences.requireEmptySecondLine, lines.count > 2, !lines[1].isEmpty {
            result.append(.secondLineMustBeEmpty)
        }
        let expression = preferences.regularExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        if !skipRegularExpression, !expression.isEmpty,
           let regex = try? NSRegularExpression(pattern: expression) {
            let text = regularExpressionText ?? message
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if regex.firstMatch(in: text, range: range) == nil {
                result.append(.regularExpressionMismatch(expression))
            }
        }
        return result
    }
}

enum CommitTemplateExpander {
    static func expand(_ text: String, forBranch branch: String, enabled: Bool) -> String {
        guard enabled,
              let placeholder = try? NSRegularExpression(pattern: #"\{\{(.*?)\}\}(?:\[(\d+)\])?"#) else { return text }
        var result = text
        let matches = placeholder.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
        for match in matches.reversed() {
            guard let whole = Range(match.range(at: 0), in: result),
                  let patternRange = Range(match.range(at: 1), in: text) else { continue }
            let pattern = String(text[patternRange])
            let groupIndex: Int
            if match.range(at: 2).location != NSNotFound,
               let indexRange = Range(match.range(at: 2), in: text) {
                groupIndex = Int(text[indexRange]) ?? 1
            } else {
                groupIndex = 1
            }
            let replacement: String
            if let branchRegex = try? NSRegularExpression(pattern: pattern),
               let branchMatch = branchRegex.firstMatch(in: branch, range: NSRange(branch.startIndex..<branch.endIndex, in: branch)),
               groupIndex < branchMatch.numberOfRanges,
               let group = Range(branchMatch.range(at: groupIndex), in: branch) {
                replacement = String(branch[group])
            } else {
                replacement = ""
            }
            result.replaceSubrange(whole, with: replacement)
        }
        return result
    }
}

enum CommitMessageAutoFormatter {
    static func format(_ message: String, preferences: CommitValidationPreferences) -> String {
        guard !message.isEmpty else { return message }
        var lines = message.components(separatedBy: "\n")
        if preferences.requireEmptySecondLine, lines.count > 1, !lines[1].isEmpty {
            let body = (preferences.indentAfterFirstLine ? " - " : "") + lines[1]
            lines[1] = ""
            lines.insert(body, at: 2)
        }
        guard preferences.autoWrap, preferences.maximumLineLength > 0 else {
            return lines.joined(separator: "\n")
        }
        let firstBodyLine = preferences.requireEmptySecondLine ? 2 : 1
        guard lines.count > firstBodyLine else { return lines.joined(separator: "\n") }
        var index = firstBodyLine
        while index < lines.count {
            let wrapped = wrap(lines[index], limit: preferences.maximumLineLength)
            lines.replaceSubrange(index...index, with: wrapped)
            index += max(1, wrapped.count)
        }
        return lines.joined(separator: "\n")
    }

    private static func wrap(_ line: String, limit: Int) -> [String] {
        guard limit > 0, line.count > limit else { return [line] }
        var remaining = line
        var result: [String] = []
        while remaining.count > limit {
            let boundary = remaining.index(remaining.startIndex, offsetBy: limit)
            let prefix = remaining[..<boundary]
            let breakIndex = prefix.lastIndex(where: { $0.isWhitespace }) ?? boundary
            let rawLinePart = remaining[..<breakIndex]
            let linePart = String(rawLinePart.reversed().drop(while: { $0.isWhitespace }).reversed())
            if linePart.isEmpty {
                result.append(String(prefix))
                remaining = String(remaining[boundary...])
            } else {
                result.append(linePart)
                remaining = String(remaining[breakIndex...]).trimmingCharacters(in: .whitespaces)
            }
        }
        result.append(remaining)
        return result
    }
}

private struct LegacyRecentRepository: Codable {
    let path: String
}

@MainActor
final class AppSettingsStore {
    static let shared = AppSettingsStore()

    private enum Key {
        static let preferences = "GitExtensionsMac.preferences.v1"
        static let fonts = "GitExtensionsMac.fonts.v1"
        static let legacyRecentRepositories = "GitExtensionsMac.recentRepositories.v1"
        static let recentHistory = "GitExtensionsMac.repositoryHistory.recent.v1"
        static let favouriteHistory = "GitExtensionsMac.repositoryHistory.favourite.v1"
        static let recentRepositorySettings = "GitExtensionsMac.recentRepositorySettings.v1"
        static let lastRepository = "GitExtensionsMac.lastRepository"
        static let pullPreferences = "GitExtensionsMac.pullPreferences.v1"
        static let pushPreferences = "GitExtensionsMac.pushPreferences.v1"
        static let commitPreferences = "GitExtensionsMac.commitPreferences.v1"
        static let commitMessageEditorPreferences = "GitExtensionsMac.commitMessageEditorPreferences.v1"
        static let processDialogPreferences = "GitExtensionsMac.processDialogPreferences.v1"
        static let fileStatusListPreferences = "GitExtensionsMac.fileStatusListPreferences.v1"
        static let blamePreferences = "GitExtensionsMac.blamePreferences.v1"
        static let fileViewerPreferences = "GitExtensionsMac.fileViewerPreferences.v1"
        static let fileViewerRemember = "GitExtensionsMac.fileViewerRemember.v1"
        static let rebasePreferences = "GitExtensionsMac.rebasePreferences.v1"
        static let cherryPickPreferences = "GitExtensionsMac.cherryPickPreferences.v1"
        static let stashPreferences = "GitExtensionsMac.stashPreferences.v1"
        static let browseDisplay = "GitExtensionsMac.browseDisplay.v1"
        static let splitters = "GitExtensionsMac.splitters.v1"
        static let tagPreferences = "GitExtensionsMac.tagPreferences.v1"
        static let repositoryTreePreferences = "GitExtensionsMac.repositoryTreePreferences.v1"
        static let remoteManagementPreferences = "GitExtensionsMac.remoteManagementPreferences.v1"
        static let browserLayoutPreferences = "GitExtensionsMac.browserLayoutPreferences.v1"
        static let mergePreferences = "GitExtensionsMac.mergePreferences.v1"
        static let unsetDetailedSettings = "GitExtensionsMac.detailedSettings.unset.v1"
        static let aiDiffPrompts = "GitExtensionsMac.detailedSettings.aiDiffPrompts.v1"
        static let checkoutBranchPreferences = "GitExtensionsMac.checkoutBranchPreferences.v1"
        static let confirmationPreferences = "GitExtensionsMac.confirmationPreferences.v1"
        static let legacyDontConfirmSwitchWorktree = "GitExtensionsMac.DontConfirmSwitchWorktree"
        static let repositoryCreationPreferences = "GitExtensionsMac.repositoryCreationPreferences.v1"
        static let resetPreferences = "GitExtensionsMac.resetPreferences.v1"
        static let showReflogReferences = "GitExtensionsMac.showReflogReferences"
        static let revisionGridPreferences = "GitExtensionsMac.revisionGridPreferences.v1"
        static let revisionGridRuntimeDefaults = "GitExtensionsMac.revisionGridRuntimeDefaults.v1"
        static let showBuildStatusIconColumn = "GitExtensionsMac.showbuildstatusiconcolumn"
        static let showBuildStatusTextColumn = "GitExtensionsMac.showbuildstatustextcolumn"
    }

    private let defaults: UserDefaults

    var unsetDetailedSettingKeys: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.unsetDetailedSettings) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.unsetDetailedSettings) }
    }

    var aiDiffPrompts: [String: String] { defaults.dictionary(forKey: Key.aiDiffPrompts) as? [String: String] ?? [:] }

    func saveDetailedSetting(_ key: String, value: String?) {
        switch key {
        case DistributedSettings.aiDiffPrefix, DistributedSettings.aiDiffSuffix:
            var prompts = aiDiffPrompts
            prompts[key] = value
            defaults.set(prompts, forKey: Key.aiDiffPrompts)
            return
        case DistributedSettings.remoteBranches:
            var preferences = pushPreferences
            preferences.loadRemoteBranchesDirectly = value?.lowercased() == "true"
            savePushPreferences(preferences)
        case DistributedSettings.mergeLog:
            var preferences = mergePreferences
            preferences.addLogMessages = value?.lowercased() == "true"
            saveMergePreferences(preferences)
        case DistributedSettings.mergeLogCount:
            var preferences = mergePreferences
            preferences.logMessagesCount = value.flatMap(DistributedSettings.normalizedMergeLogCount).flatMap(Int.init) ?? 20
            saveMergePreferences(preferences)
        default: return
        }
        var unset = unsetDetailedSettingKeys
        if value == nil { unset.insert(key) } else { unset.remove(key) }
        unsetDetailedSettingKeys = unset
    }

    var checkSettingsAtStartup: Bool {
        get { defaults.object(forKey: "GitExtensionsMac.checkSettingsAtStartup") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.checkSettingsAtStartup") }
    }

    func recordSettingsCheck(allValid: Bool) {
        if allValid { checkSettingsAtStartup = false }
    }

    private var cachedColorPreferences: ApplicationColorPreferences?
    var colorPreferences: ApplicationColorPreferences {
        get {
            if let cachedColorPreferences { return cachedColorPreferences }
            let value = defaults.data(forKey: "GitExtensionsMac.colors.v1")
                .flatMap { try? JSONDecoder().decode(ApplicationColorPreferences.self, from: $0) } ?? .init()
            cachedColorPreferences = value
            return value
        }
        set {
            cachedColorPreferences = newValue
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "GitExtensionsMac.colors.v1")
            applyAppearance()
            NotificationCenter.default.post(name: .appPreferencesDidChange, object: self)
        }
    }

    var hotkeyOverrides: [String: ApplicationKeyChord] {
        get {
            guard let data = defaults.data(forKey: "GitExtensionsMac.hotkeys.v1") else { return [:] }
            return (try? JSONDecoder().decode([String: ApplicationKeyChord].self, from: data)) ?? [:]
        }
        set {
            ApplicationHotkeys.shared.objectWillChange.send()
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "GitExtensionsMac.hotkeys.v1")
        }
    }

    var revisionLinksXML: String? {
        get { defaults.string(forKey: "GitExtensionsMac.revisionLinks.v1") }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.revisionLinks.v1") }
    }

    private var availableTextEncodingsOverride: [RepositoryTextEncoding]?

    var includedTextEncodings: [RepositoryTextEncoding] {
        get {
            if let availableTextEncodingsOverride { return availableTextEncodingsOverride }
            let baseline = Self.defaultTextEncodings
            let saved = defaults.stringArray(forKey: "GitExtensionsMac.availableEncodings.v1")?.compactMap { RepositoryTextEncoding(rawValue: $0) } ?? baseline
            var result: [RepositoryTextEncoding] = []
            for encoding in saved where encoding != .automatic && !result.contains(encoding) { result.append(encoding) }
            for encoding in Self.requiredTextEncodings where !result.contains(encoding) { result.append(encoding) }
            return result
        }
        set {
            updateAvailableTextEncodings(newValue)
            defaults.set(includedTextEncodings.map(\.rawValue), forKey: "GitExtensionsMac.availableEncodings.v1")
        }
    }
    func updateAvailableTextEncodings(_ values: [RepositoryTextEncoding]) {
        var unique: [RepositoryTextEncoding] = []
        for encoding in values where encoding != .automatic && !unique.contains(encoding) { unique.append(encoding) }
        for encoding in Self.requiredTextEncodings where !unique.contains(encoding) { unique.append(encoding) }
        availableTextEncodingsOverride = unique
    }
    static var defaultTextEncodings: [RepositoryTextEncoding] {
        var values = requiredTextEncodings
        if let oem = RepositoryTextEncoding(ianaName: "ibm437") { values.append(oem) }
        values.append(.windows1252)
        return values
    }
    static var requiredTextEncodings: [RepositoryTextEncoding] {
        [.utf8, RepositoryTextEncoding(ianaName: "us-ascii")!, .utf16LittleEndian]
    }
    static func isProtectedTextEncoding(_ encoding: RepositoryTextEncoding) -> Bool {
        requiredTextEncodings.contains(encoding) || encoding == .utf16BigEndian
    }
    func viewerEncodings(including selected: RepositoryTextEncoding) -> [RepositoryTextEncoding] {
        var values = [.automatic] + includedTextEncodings
        if !values.contains(selected) { values.append(selected) }
        return values
    }
    private(set) var preferences: AppPreferences
    private(set) var fontPreferences: ApplicationFontPreferences
    private(set) var browseDisplayPreferences: BrowseDisplayPreferences
    private(set) var pullPreferences: PullPreferences
    private(set) var pushPreferences: PushPreferences
    private(set) var commitPreferences: CommitPreferences
    private(set) var commitMessageEditorPreferences: CommitMessageEditorPreferences
    private(set) var processDialogPreferences: ProcessDialogPreferences
    private(set) var fileStatusListPreferences: FileStatusListPreferences
    private(set) var blamePreferences: BlamePreferences
    private(set) var fileViewerPreferences: FileViewerPreferences {
        didSet { FilePreviewLimit.megabytes = fileViewerPreferences.maxDiffFileSizeMegabytes }
    }
    private(set) var fileViewerDefaults: FileViewerPreferences
    private(set) var fileViewerRemember: FileViewerRememberPreferences
    private(set) var rebasePreferences: RebasePreferences
    private(set) var cherryPickPreferences: CherryPickPreferences
    private(set) var stashPreferences: StashPreferences
    private(set) var tagPreferences: TagPreferences
    private(set) var repositoryTreePreferences: RepositoryTreePreferences
    private(set) var remoteManagementPreferences: RemoteManagementPreferences
    private(set) var browserLayoutPreferences: BrowserLayoutPreferences
    private(set) var mergePreferences: MergePreferences
    private(set) var checkoutBranchPreferences: CheckoutBranchPreferences
    private(set) var confirmationPreferences: ConfirmationPreferences
    private(set) var repositoryCreationPreferences: RepositoryCreationPreferences
    private(set) var resetPreferences: ResetPreferences

    var showReflogReferences: Bool { revisionGridRuntime.showReflogReferences }
    private(set) var revisionGridPreferences: RevisionGridPreferences

    var revisionGridRuntime: RevisionGridRuntimeSettings
    private(set) var revisionGridRuntimeDefaults: RevisionGridRuntimeSettings
    private(set) var showBuildStatusIconColumn: Bool
    private(set) var showBuildStatusTextColumn: Bool

    private let themeBundledDirectory: URL
    private let themeUserDirectory: URL
    private let themeFailureReporter: (ApplicationThemeFailure) -> Void
    private lazy var themeRuntime = ApplicationThemeRuntime(reader: { [bundled = themeBundledDirectory, user = themeUserDirectory] name, colorblind in
        try ApplicationThemeReader.load(name, colorblind: colorblind, bundled: bundled, user: user)
    }, report: themeFailureReporter)

    init(defaults: UserDefaults = .standard, bundledThemes: URL = ApplicationThemeReader.bundledDirectory,
         userThemes: URL = ApplicationThemeReader.userDirectory, themeFailureReporter: ((ApplicationThemeFailure) -> Void)? = nil) {
        self.defaults = defaults
        themeBundledDirectory = bundledThemes; themeUserDirectory = userThemes
        self.themeFailureReporter = themeFailureReporter ?? { failure in
            NSLog("%@", failure.localizedDescription)
            if defaults === UserDefaults.standard {
                Task { await MutationDialogs.showError(failure, title: "Cannot load theme", window: NSApp?.keyWindow ?? NSApp?.mainWindow, helpURL: ApplicationThemeFailure.helpURL) }
            }
        }
        let decoder = JSONDecoder()
        let loadedPreferences = defaults.data(forKey: Key.preferences)
            .flatMap { try? decoder.decode(AppPreferences.self, from: $0) }
            ?? AppPreferences()
        preferences = loadedPreferences
        if defaults === UserDefaults.standard { GitSshEnvironment.apply(loadedPreferences.sshPath) }
        pullPreferences = defaults.data(forKey: Key.pullPreferences)
            .flatMap { try? decoder.decode(PullPreferences.self, from: $0) }
            ?? PullPreferences()
        pushPreferences = defaults.data(forKey: Key.pushPreferences)
            .flatMap { try? decoder.decode(PushPreferences.self, from: $0) }
            ?? PushPreferences()
        commitPreferences = defaults.data(forKey: Key.commitPreferences)
            .flatMap { try? decoder.decode(CommitPreferences.self, from: $0) }
            ?? CommitPreferences()
        commitMessageEditorPreferences = defaults.data(forKey: Key.commitMessageEditorPreferences)
            .flatMap { try? decoder.decode(CommitMessageEditorPreferences.self, from: $0) }
            ?? CommitMessageEditorPreferences()
        processDialogPreferences = defaults.data(forKey: Key.processDialogPreferences)
            .flatMap { try? decoder.decode(ProcessDialogPreferences.self, from: $0) }
            ?? ProcessDialogPreferences()
        fileStatusListPreferences = defaults.data(forKey: Key.fileStatusListPreferences)
            .flatMap { try? decoder.decode(FileStatusListPreferences.self, from: $0) }
            ?? FileStatusListPreferences()
        blamePreferences = defaults.data(forKey: Key.blamePreferences)
            .flatMap { try? decoder.decode(BlamePreferences.self, from: $0) }
            ?? BlamePreferences()
        fileViewerPreferences = defaults.data(forKey: Key.fileViewerPreferences)
            .flatMap { try? decoder.decode(FileViewerPreferences.self, from: $0) }
            ?? {
                var value = FileViewerPreferences()
                value.contextLines = loadedPreferences.diffContextLines
                value.whitespace = loadedPreferences.ignoreWhitespace ? .all : .none
                return value
            }()
        fontPreferences = defaults.data(forKey: Key.fonts)
            .flatMap { try? decoder.decode(ApplicationFontPreferences.self, from: $0) }
            ?? ApplicationFontPreferences()
        browseDisplayPreferences = defaults.data(forKey: Key.browseDisplay)
            .flatMap { try? decoder.decode(BrowseDisplayPreferences.self, from: $0) }
            ?? BrowseDisplayPreferences()
        fileViewerDefaults = fileViewerPreferences
        FilePreviewLimit.megabytes = fileViewerPreferences.maxDiffFileSizeMegabytes
        fileViewerRemember = defaults.data(forKey: Key.fileViewerRemember)
            .flatMap { try? decoder.decode(FileViewerRememberPreferences.self, from: $0) }
            ?? FileViewerRememberPreferences()
        rebasePreferences = defaults.data(forKey: Key.rebasePreferences)
            .flatMap { try? decoder.decode(RebasePreferences.self, from: $0) }
            ?? RebasePreferences()
        cherryPickPreferences = defaults.data(forKey: Key.cherryPickPreferences)
            .flatMap { try? decoder.decode(CherryPickPreferences.self, from: $0) }
            ?? CherryPickPreferences()
        stashPreferences = defaults.data(forKey: Key.stashPreferences)
            .flatMap { try? decoder.decode(StashPreferences.self, from: $0) }
            ?? StashPreferences()
        tagPreferences = defaults.data(forKey: Key.tagPreferences)
            .flatMap { try? decoder.decode(TagPreferences.self, from: $0) }
            ?? TagPreferences()
        repositoryTreePreferences = defaults.data(forKey: Key.repositoryTreePreferences)
            .flatMap { try? decoder.decode(RepositoryTreePreferences.self, from: $0) }
            ?? RepositoryTreePreferences()
        repositoryTreePreferences.normalize()
        if defaults.data(forKey: Key.repositoryTreePreferences) == nil {
            if !tagPreferences.showTagsInRepositoryTree { repositoryTreePreferences.visibleRoots.remove(.tags) }
            if !stashPreferences.showStashesInRepositoryTree { repositoryTreePreferences.visibleRoots.remove(.stashes) }
        }
        browserLayoutPreferences = defaults.data(forKey: Key.browserLayoutPreferences)
            .flatMap { try? decoder.decode(BrowserLayoutPreferences.self, from: $0) }
            ?? BrowserLayoutPreferences()
        remoteManagementPreferences = defaults.data(forKey: Key.remoteManagementPreferences)
            .flatMap { try? decoder.decode(RemoteManagementPreferences.self, from: $0) }
            ?? RemoteManagementPreferences()
        mergePreferences = defaults.data(forKey: Key.mergePreferences)
            .flatMap { try? decoder.decode(MergePreferences.self, from: $0) }
            ?? MergePreferences()
        checkoutBranchPreferences = defaults.data(forKey: Key.checkoutBranchPreferences)
            .flatMap { try? decoder.decode(CheckoutBranchPreferences.self, from: $0) }
            ?? CheckoutBranchPreferences()
        var confirmations = defaults.data(forKey: Key.confirmationPreferences)
            .flatMap { try? decoder.decode(ConfirmationPreferences.self, from: $0) }
            ?? ConfirmationPreferences()
        if defaults.data(forKey: Key.confirmationPreferences) == nil, defaults.bool(forKey: Key.legacyDontConfirmSwitchWorktree) {
            confirmations.dontConfirmSwitchWorktree = true
        }
        confirmationPreferences = confirmations
        repositoryCreationPreferences = defaults.data(forKey: Key.repositoryCreationPreferences)
            .flatMap { try? decoder.decode(RepositoryCreationPreferences.self, from: $0) }
            ?? RepositoryCreationPreferences()
        resetPreferences = defaults.data(forKey: Key.resetPreferences)
            .flatMap { try? decoder.decode(ResetPreferences.self, from: $0) }
            ?? ResetPreferences()
        revisionGridPreferences = defaults.data(forKey: Key.revisionGridPreferences)
            .flatMap { try? decoder.decode(RevisionGridPreferences.self, from: $0) } ?? RevisionGridPreferences()
        var runtimeDefaults = defaults.data(forKey: Key.revisionGridRuntimeDefaults)
            .flatMap { try? decoder.decode(RevisionGridRuntimeSettings.self, from: $0) } ?? RevisionGridRuntimeSettings()
        if defaults.data(forKey: Key.revisionGridRuntimeDefaults) == nil {

            runtimeDefaults.showReflogReferences = defaults.object(forKey: Key.showReflogReferences) as? Bool ?? false
        }
        revisionGridRuntimeDefaults = runtimeDefaults
        revisionGridRuntime = runtimeDefaults
        showBuildStatusIconColumn = defaults.object(forKey: Key.showBuildStatusIconColumn) as? Bool ?? true
        showBuildStatusTextColumn = defaults.object(forKey: Key.showBuildStatusTextColumn) as? Bool ?? false
        if defaults.object(forKey: Key.unsetDetailedSettings) == nil {
            var unset: Set<String> = []

            if defaults.data(forKey: Key.pushPreferences) == nil { unset.insert(DistributedSettings.remoteBranches) }
            if defaults.data(forKey: Key.mergePreferences) == nil {
                unset.formUnion([DistributedSettings.mergeLog, DistributedSettings.mergeLogCount])
            }
            unsetDetailedSettingKeys = unset
        }
        applyAppearance()
    }

    var lastRepositoryPath: String? {
        defaults.string(forKey: Key.lastRepository)
    }

    func save(_ preferences: AppPreferences) {
        var preferences = preferences
        if colorPreferences.themeFile == ApplicationThemeRecovery.defaultThemeFile { preferences.theme = .light }
        if defaults === UserDefaults.standard {
            CommandLog.shared.setOutputHistoryDepth(preferences.outputHistoryDepth)
            GitSshEnvironment.apply(preferences.sshPath)
        }
        let previous = self.preferences
        self.preferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.preferences)
        var viewer = fileViewerPreferences
        if preferences.diffContextLines != previous.diffContextLines { viewer.contextLines = preferences.diffContextLines }
        if preferences.ignoreWhitespace != previous.ignoreWhitespace { viewer.whitespace = preferences.ignoreWhitespace ? .all : .none }
        if viewer != fileViewerPreferences {
            fileViewerPreferences = viewer
            fileViewerDefaults = viewer
            defaults.set(try? JSONEncoder().encode(viewer), forKey: Key.fileViewerPreferences)
            NotificationCenter.default.post(name: .fileViewerPreferencesDidChange, object: self)
        }
        applyAppearance()
        NotificationCenter.default.post(name: .appPreferencesDidChange, object: self)
    }

    func savePullPreferences(_ preferences: PullPreferences) {
        pullPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.pullPreferences)
        NotificationCenter.default.post(name: .pullPreferencesDidChange, object: self)
    }

    func savePushPreferences(_ preferences: PushPreferences) {
        if preferences.loadRemoteBranchesDirectly != pushPreferences.loadRemoteBranchesDirectly {
            unsetDetailedSettingKeys.remove(DistributedSettings.remoteBranches)
        }
        pushPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.pushPreferences)
        NotificationCenter.default.post(name: .pushPreferencesDidChange, object: self)
    }

    func saveCommitPreferences(_ preferences: CommitPreferences) {
        commitPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.commitPreferences)
        NotificationCenter.default.post(name: .commitPreferencesDidChange, object: self)
    }

    func saveProcessDialogPreferences(_ preferences: ProcessDialogPreferences) {
        processDialogPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.processDialogPreferences)
    }

    func saveCommitMessageEditorPreferences(_ preferences: CommitMessageEditorPreferences) {
        commitMessageEditorPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.commitMessageEditorPreferences)
    }

    func saveFileStatusListPreferences(_ preferences: FileStatusListPreferences) {
        fileStatusListPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.fileStatusListPreferences)
        NotificationCenter.default.post(name: .fileStatusListPreferencesDidChange, object: self)
    }

    func saveBlamePreferences(_ preferences: BlamePreferences) {
        blamePreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.blamePreferences)
        NotificationCenter.default.post(name: .blamePreferencesDidChange, object: self)
    }

    func saveFileViewerPreferences(_ preferences: FileViewerPreferences) {
        fileViewerDefaults = preferences
        fileViewerPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.fileViewerPreferences)
        self.preferences.diffContextLines = preferences.contextLines
        self.preferences.ignoreWhitespace = preferences.whitespace != .none
        defaults.set(try? JSONEncoder().encode(self.preferences), forKey: Key.preferences)
        NotificationCenter.default.post(name: .fileViewerPreferencesDidChange, object: self)
    }

    func saveFileViewerRemember(_ preferences: FileViewerRememberPreferences) {
        fileViewerRemember = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.fileViewerRemember)
    }

    func saveFontPreferences(_ preferences: ApplicationFontPreferences) {
        fontPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.fonts)
    }

    func splitterSetting(_ name: String) -> SplitterSetting? {
        defaults.data(forKey: Key.splitters).flatMap { try? JSONDecoder().decode([String: SplitterSetting].self, from: $0) }?[name]
    }

    func saveSplitterSetting(_ setting: SplitterSetting, for name: String) {
        var all = defaults.data(forKey: Key.splitters).flatMap { try? JSONDecoder().decode([String: SplitterSetting].self, from: $0) } ?? [:]
        all[name] = setting
        defaults.set(try? JSONEncoder().encode(all), forKey: Key.splitters)
    }

    func saveBrowseDisplayPreferences(_ preferences: BrowseDisplayPreferences) {
        browseDisplayPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.browseDisplay)
    }

    var codeFont: NSFont { fontPreferences.font(.code, fallback: .monospacedSystemFont(ofSize: 11, weight: .regular)) }
    var codeParagraphStyle: NSParagraphStyle { codeParagraphStyle(lineBreakMode: .byWordWrapping) }
    var codeTextAttributes: [NSAttributedString.Key: Any] {
        [.font: codeFont, .paragraphStyle: codeParagraphStyle(lineBreakMode: .byClipping)]
    }
    private func codeParagraphStyle(lineBreakMode: NSLineBreakMode) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: codeFont]).width
        style.lineBreakMode = lineBreakMode
        return style
    }
    var diffGutterFont: NSFont { fontPreferences.font(.code, fallback: .monospacedDigitSystemFont(ofSize: 10, weight: .regular)) }
    var diffLineHeight: CGFloat {
        guard fontPreferences.fonts[.code] != nil else { return BrowserMetrics.diffRowHeight }
        let font = codeFont
        return max(BrowserMetrics.diffRowHeight, ceil(font.ascender - font.descender + font.leading + 3))
    }
    var commitFont: NSFont { fontPreferences.font(.commit, fallback: .messageFont(ofSize: 0)) }
    var monospaceFont: NSFont { fontPreferences.font(.monospace, fallback: .monospacedSystemFont(ofSize: 11, weight: .regular)) }
    func applicationFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        guard let font = fontPreferences.fonts[.application]?.font else { return .systemFont(ofSize: size, weight: weight) }
        return weight >= .semibold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
    }

    func applicationRowHeight(minimum: CGFloat) -> CGFloat {
        [ApplicationFontRole.application, .monospace].reduce(minimum) { height, role in
            guard let font = fontPreferences.fonts[role]?.font else { return height }
            return max(height, ceil(font.ascender - font.descender + font.leading + 4))
        }
    }

    func updateFileViewerPreferences(_ preferences: FileViewerPreferences) {
        guard preferences != fileViewerPreferences else { return }
        fileViewerPreferences = preferences
        let previousDefaults = fileViewerDefaults
        fileViewerDefaults.textEncoding = preferences.textEncoding
        fileViewerDefaults.usesHistogram = preferences.usesHistogram
        fileViewerDefaults.treatsAllFilesAsText = preferences.treatsAllFilesAsText
        fileViewerDefaults.useGitColoring = preferences.useGitColoring
        fileViewerDefaults.reverseGitColoring = preferences.reverseGitColoring
        if fileViewerRemember.contextLines {
            fileViewerDefaults.contextLines = preferences.contextLines
        }
        if fileViewerDefaults != previousDefaults {
            defaults.set(try? JSONEncoder().encode(fileViewerDefaults), forKey: Key.fileViewerPreferences)
        }
        NotificationCenter.default.post(name: .fileViewerPreferencesDidChange, object: self)
    }

    func preferencesForNewFileViewer() -> FileViewerPreferences {
        var result = fileViewerPreferences
        if !fileViewerRemember.whitespace { result.whitespace = fileViewerDefaults.whitespace }
        if !fileViewerRemember.entireFile { result.showsEntireFile = fileViewerDefaults.showsEntireFile }
        if !fileViewerRemember.nonPrinting { result.showsNonPrintingCharacters = fileViewerDefaults.showsNonPrintingCharacters }
        if !fileViewerRemember.syntaxHighlighting { result.showsSyntaxHighlighting = fileViewerDefaults.showsSyntaxHighlighting }
        if !fileViewerRemember.diffAppearance { result.diffAppearance = fileViewerDefaults.diffAppearance }
        if !fileViewerRemember.contextLines { result.contextLines = 3 }
        fileViewerPreferences = result
        return result
    }

    func applyFileViewerPreferences(_ preferences: FileViewerPreferences) {
        updateFileViewerPreferences(preferences)
        NotificationCenter.default.post(name: .fileViewerSettingsApplied, object: self)
    }

    func saveRebasePreferences(_ preferences: RebasePreferences) {
        rebasePreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.rebasePreferences)
    }

    func saveCherryPickPreferences(_ preferences: CherryPickPreferences) {
        cherryPickPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.cherryPickPreferences)
    }

    func saveStashPreferences(_ preferences: StashPreferences) {
        stashPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.stashPreferences)
    }

    func saveTagPreferences(_ preferences: TagPreferences) {
        tagPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.tagPreferences)
    }

    func saveRepositoryTreePreferences(_ preferences: RepositoryTreePreferences) {
        var preferences = preferences
        preferences.normalize()
        repositoryTreePreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.repositoryTreePreferences)
    }

    func saveBrowserLayoutPreferences(_ preferences: BrowserLayoutPreferences) {
        browserLayoutPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.browserLayoutPreferences)
    }

    func saveRemoteManagementPreferences(_ preferences: RemoteManagementPreferences) {
        remoteManagementPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.remoteManagementPreferences)
    }

    var remotesCacheLength: Int {
        get { (defaults.object(forKey: "GitExtensionsMac.RemotesCacheLength") as? NSNumber)?.intValue ?? 30 }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.RemotesCacheLength") }
    }

    var remoteRepositoryHistory: [String] {
        migrateRemoteRepositoryHistory()
        return Array((defaults.stringArray(forKey: "GitExtensionsMac.remoteRepositoryHistory.v1") ?? []).prefix(max(0, remotesCacheLength)))
    }

    func saveRemoteRepositoryHistory(_ values: [String]) {
        defaults.set(Array(values.prefix(max(0, recentRepositorySettings.historySize))), forKey: "GitExtensionsMac.remoteRepositoryHistory.v1")
    }

    private func migrateRemoteRepositoryHistory() {
        guard defaults.object(forKey: "GitExtensionsMac.remoteRepositoryHistory.v1") == nil else { return }
        let histories = [repositoryCreationPreferences.recentSources, pullPreferences.recentURLs, pushPreferences.recentURLs, remoteManagementPreferences.recentURLs]
        var merged: [String] = []
        for index in 0..<(histories.map(\.count).max() ?? 0) {
            for values in histories where values.indices.contains(index) {
                let value = values[index]
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !merged.contains(where: { $0.compare(value, options: .caseInsensitive, locale: .current) == .orderedSame }) { merged.append(value) }
            }
        }
        defaults.set(merged, forKey: "GitExtensionsMac.remoteRepositoryHistory.legacy.v1")
        saveRemoteRepositoryHistory(merged)
    }

    func recordRemoteURL(_ value: String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var history = remoteRepositoryHistory
        if let index = history.firstIndex(where: { $0.compare(value, options: .caseInsensitive, locale: .current) == .orderedSame }) {
            if index == 0 { return }
            let existing = history.remove(at: index)
            history.insert(existing, at: 0)
        } else { history.insert(value, at: 0) }
        saveRemoteRepositoryHistory(history)
    }

    func removeRemoteURL(_ value: String) {
        var history = remoteRepositoryHistory
        guard let index = history.firstIndex(where: { $0.compare(value, options: .caseInsensitive, locale: .current) == .orderedSame }) else { return }
        history.remove(at: index)
        saveRemoteRepositoryHistory(history)
    }

    func deleteRemoteURLHistory(_ value: String) {
        var history = remoteRepositoryHistory
        guard let index = history.firstIndex(where: { $0.utf16.elementsEqual(value.utf16) }) else { return }
        history.remove(at: index)
        saveRemoteRepositoryHistory(history)
    }

    func replaceRemoteURLHistory(_ oldValue: String?, with newValue: String) {
        guard !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var history = remoteRepositoryHistory
        if let oldValue, oldValue.caseInsensitiveCompare(newValue) != .orderedSame,
           let index = history.firstIndex(where: { $0.utf16.elementsEqual(oldValue.utf16) }) { history.remove(at: index) }
        if !history.contains(where: { $0.utf16.elementsEqual(newValue.utf16) }) { history.insert(newValue, at: 0) }
        saveRemoteRepositoryHistory(history)
    }

    var customGenericRemoteNames: [String] {
        get { (defaults.string(forKey: "GitExtensionsMac.CustomGenericRemoteNames") ?? "").split(separator: ",", omittingEmptySubsequences: true).map(String.init) }
        set { defaults.set(newValue.joined(separator: ","), forKey: "GitExtensionsMac.CustomGenericRemoteNames") }
    }
    var uninformativeRepoNameRegex: String {
        get { defaults.string(forKey: "GitExtensionsMac.UninformativeRepoNameRegex") ?? "app|(repo(sitory)?)" }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.UninformativeRepoNameRegex") }
    }
    var prioritizedBuildServerRemoteNames: String {
        get { defaults.string(forKey: "GitExtensionsMac.PrioritizedBuildServerRemoteNames") ?? "upstream|origin|remote" }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.PrioritizedBuildServerRemoteNames") }
    }
    var authorImageSizeInCommitInfo: Int {
        get {
            let size = (defaults.object(forKey: "GitExtensionsMac.AuthorImageSizeInCommitInfo") as? NSNumber)?.intValue ?? 80
            return size > 0 ? size : 80
        }
        set { defaults.set(newValue, forKey: "GitExtensionsMac.AuthorImageSizeInCommitInfo") }
    }

    func saveMergePreferences(_ preferences: MergePreferences) {
        if preferences.addLogMessages != mergePreferences.addLogMessages {
            unsetDetailedSettingKeys.remove(DistributedSettings.mergeLog)
        }
        if preferences.logMessagesCount != mergePreferences.logMessagesCount {
            unsetDetailedSettingKeys.remove(DistributedSettings.mergeLogCount)
        }
        mergePreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.mergePreferences)
    }

    func saveConfirmationPreferences(_ preferences: ConfirmationPreferences) {
        confirmationPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.confirmationPreferences)
    }

    var effectiveUpdateSubmodulesOnCheckout: Bool? {
        checkoutBranchPreferences.updateSubmodulesOnCheckout ?? confirmationPreferences.dontConfirmUpdateSubmodulesOnCheckout
    }

    func rememberUpdateSubmodulesOnCheckout(_ update: Bool) {
        var confirmations = confirmationPreferences
        confirmations.dontConfirmUpdateSubmodulesOnCheckout = update
        saveConfirmationPreferences(confirmations)
        var checkout = checkoutBranchPreferences
        checkout.updateSubmodulesOnCheckout = update
        saveCheckoutBranchPreferences(checkout)
    }

    func saveCheckoutBranchPreferences(_ preferences: CheckoutBranchPreferences) {
        checkoutBranchPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.checkoutBranchPreferences)
    }

    var spellingDictionary: String {
        get { defaults.string(forKey: "GitExtensionsMac.spellingDictionary.v1") ?? "en-US" }
        set {
            defaults.set(newValue, forKey: "GitExtensionsMac.spellingDictionary.v1")
            NotificationCenter.default.post(name: .spellingDictionaryDidChange, object: self)
        }
    }

    func saveRepositoryCreationPreferences(_ preferences: RepositoryCreationPreferences) {
        repositoryCreationPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.repositoryCreationPreferences)
    }

    func saveResetPreferences(_ preferences: ResetPreferences) {
        resetPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.resetPreferences)
    }

    func saveShowBuildStatus(icon: Bool, text: Bool) {
        showBuildStatusIconColumn = icon; showBuildStatusTextColumn = text
        defaults.set(icon, forKey: Key.showBuildStatusIconColumn)
        defaults.set(text, forKey: Key.showBuildStatusTextColumn)
    }

    func saveShowReflogReferences(_ show: Bool) {
        revisionGridRuntime.showReflogReferences = show
    }

    var commitInfoPreferences: CommitInfoPreferences {
        defaults.data(forKey: "GitExtensionsMac.commitInfoPreferences.v1")
            .flatMap { try? JSONDecoder().decode(CommitInfoPreferences.self, from: $0) } ?? CommitInfoPreferences()
    }

    var avatarPreferences: AvatarPreferences {
        defaults.data(forKey: "GitExtensionsMac.avatarPreferences.v1")
            .flatMap { try? JSONDecoder().decode(AvatarPreferences.self, from: $0) } ?? AvatarPreferences()
    }

    func saveAvatarPreferences(_ preferences: AvatarPreferences) {
        let previous = avatarPreferences
        let clear = previous.provider != preferences.provider || previous.fallback != preferences.fallback || previous.customTemplate != preferences.customTemplate
        defaults.set(try? JSONEncoder().encode(preferences), forKey: "GitExtensionsMac.avatarPreferences.v1")
        if defaults === UserDefaults.standard {
            Task { await AvatarService.shared.configure(preferences, clear: clear) }
        }
    }

    func saveCommitInfoPreferences(_ preferences: CommitInfoPreferences) {
        defaults.set(try? JSONEncoder().encode(preferences), forKey: "GitExtensionsMac.commitInfoPreferences.v1")
    }

    func saveRevisionGridPreferences(_ preferences: RevisionGridPreferences) {
        revisionGridPreferences = preferences
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.revisionGridPreferences)
    }

    func saveRevisionSortOrder(_ order: RevisionSortOrder) {
        revisionGridRuntime.sortOrder = order
        revisionGridRuntimeDefaults.sortOrder = order
        defaults.set(try? JSONEncoder().encode(revisionGridRuntimeDefaults), forKey: Key.revisionGridRuntimeDefaults)
    }

    func saveCurrentViewSettingsAsDefault() {
        revisionGridRuntimeDefaults = revisionGridRuntime
        defaults.set(try? JSONEncoder().encode(revisionGridRuntime), forKey: Key.revisionGridRuntimeDefaults)
        saveFileViewerPreferences(fileViewerPreferences)
    }

    func recordCloneSource(_ source: String) { recordRemoteURL(source) }
    func recordPullURL(_ value: String) { recordRemoteURL(value) }
    func recordPushURL(_ value: String) { recordRemoteURL(value) }

    func recordOpenedRepository(_ url: URL) {
        recordRecentRepository(url)
        defaults.set(RepositoryHistory.normalizedPath(url.path), forKey: Key.lastRepository)
    }

    var recentRepositorySettings: RecentRepositorySettings {
        if let data = defaults.data(forKey: Key.recentRepositorySettings),
           let settings = try? JSONDecoder().decode(RecentRepositorySettings.self, from: data) { return settings }
        var settings = RecentRepositorySettings()
        if preferences.maximumRecentRepositories != 20 {
            settings.historySize = min(max(preferences.maximumRecentRepositories, RecentRepositorySettings.historySizeRange.lowerBound),
                                       RecentRepositorySettings.historySizeRange.upperBound)
        }
        return settings
    }

    func saveRecentRepositorySettings(_ settings: RecentRepositorySettings) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: Key.recentRepositorySettings)
        NotificationCenter.default.post(name: .recentRepositoriesDidChange, object: self)
    }

    var recentRepositories: [RepositoryHistoryEntry] {
        let stored: [RepositoryHistoryEntry]
        if let data = defaults.data(forKey: Key.recentHistory) {
            stored = (try? JSONDecoder().decode([RepositoryHistoryEntry].self, from: data)) ?? []
        } else {
            stored = (defaults.data(forKey: Key.legacyRecentRepositories)
                .flatMap { try? JSONDecoder().decode([LegacyRecentRepository].self, from: $0) } ?? [])
                .map { RepositoryHistoryEntry(path: $0.path) }
        }
        return RepositoryHistory.adjustHistorySize(stored, size: recentRepositorySettings.historySize)
    }

    var favouriteRepositories: [RepositoryHistoryEntry] {
        defaults.data(forKey: Key.favouriteHistory)
            .flatMap { try? JSONDecoder().decode([RepositoryHistoryEntry].self, from: $0) } ?? []
    }

    func saveRecentHistory(_ history: [RepositoryHistoryEntry]) {
        let adjusted = RepositoryHistory.adjustHistorySize(history, size: recentRepositorySettings.historySize)
        defaults.set(try? JSONEncoder().encode(adjusted), forKey: Key.recentHistory)
        NotificationCenter.default.post(name: .recentRepositoriesDidChange, object: self)
    }

    func saveFavouriteHistory(_ history: [RepositoryHistoryEntry]) {
        defaults.set(try? JSONEncoder().encode(history), forKey: Key.favouriteHistory)
        NotificationCenter.default.post(name: .recentRepositoriesDidChange, object: self)
    }

    func recordRecentRepository(_ url: URL) {

        let path = RepositoryHistory.normalizedPath(url.path)
        let history = recentRepositories
        let updated = RepositoryHistory.addAsMostRecent(path, to: history)
        guard updated != history || defaults.data(forKey: Key.recentHistory) == nil else { return }
        saveRecentHistory(updated)
    }

    func removeRecentRepository(path: String) {
        let history = recentRepositories
        let updated = RepositoryHistory.remove(path, from: history)
        if updated != history { saveRecentHistory(updated) }
    }

    func removeFavouriteRepository(path: String) {
        let history = favouriteRepositories
        let updated = RepositoryHistory.remove(path, from: history)
        if updated != history { saveFavouriteHistory(updated) }
    }

    func assignCategory(_ repository: RepositoryHistoryEntry, category: String?) {
        saveFavouriteHistory(RepositoryHistory.assignCategory(repository, category: category, favourites: favouriteRepositories))
    }

    func removeInvalidRepositories(isValid: (String) -> Bool = { RepositoryHistory.isValidGitWorkingDir($0) }) {
        let recent = recentRepositories
        let validRecent = RepositoryHistory.removeInvalid(recent, isValid: isValid)
        if validRecent.count != recent.count { saveRecentHistory(validRecent) }
        let favourites = favouriteRepositories
        let validFavourites = RepositoryHistory.removeInvalid(favourites, isValid: isValid)
        if validFavourites.count != favourites.count { saveFavouriteHistory(validFavourites) }
    }

    func clearRecentRepositories() {
        saveRecentHistory([])
    }

    var availableThemeFiles: [String] { ApplicationThemeReader.availableThemes(user: themeUserDirectory) }

    func validateTheme(_ preferences: ApplicationColorPreferences) throws {
        if !preferences.themeFile.isEmpty {
            _ = try ApplicationThemeReader.load(preferences.themeFile, colorblind: preferences.colorblind,
                                                bundled: themeBundledDirectory, user: themeUserDirectory)
        }
    }

    func loadTheme(_ name: String) -> ApplicationThemeLoadResult {
        let result = themeRuntime.load(name, colorblind: colorPreferences.colorblind)
        if result.resetSelectedTheme {
            var repaired = colorPreferences
            repaired.themeFile = ApplicationThemeRecovery.defaultThemeFile
            cachedColorPreferences = repaired
            defaults.set(try? JSONEncoder().encode(repaired), forKey: "GitExtensionsMac.colors.v1")
            preferences.theme = .light
            defaults.set(try? JSONEncoder().encode(preferences), forKey: Key.preferences)
            NSApp?.appearance = NSAppearance(named: .aqua)
            ApplicationColors.invalidate()
        }
        return result
    }

    func reloadTheme() {
        applyAppearance()
        NotificationCenter.default.post(name: .appPreferencesDidChange, object: self)
    }

    private func applyAppearance() {
        themeRuntime.invalidate()
        ApplicationColors.invalidate()
        let colors = colorPreferences
        if !colors.themeFile.isEmpty || colors.colorblind {
            let selected = colors.themeFile.isEmpty ? (preferences.theme == .dark ? "dark.css" : "invariant.css") : colors.themeFile
            _ = loadTheme(selected)
        }
        guard let application = NSApp else { return }
        switch preferences.theme {
        case .system: application.appearance = nil
        case .light: application.appearance = NSAppearance(named: .aqua)
        case .dark: application.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension Notification.Name {
    static let appPreferencesDidChange = Notification.Name("GitExtensionsMac.appPreferencesDidChange")
    static let spellingDictionaryDidChange = Notification.Name("GitExtensionsMac.spellingDictionaryDidChange")
    static let recentRepositoriesDidChange = Notification.Name("GitExtensionsMac.recentRepositoriesDidChange")
    static let pullPreferencesDidChange = Notification.Name("GitExtensionsMac.pullPreferencesDidChange")
    static let pushPreferencesDidChange = Notification.Name("GitExtensionsMac.pushPreferencesDidChange")
    static let commitPreferencesDidChange = Notification.Name("GitExtensionsMac.commitPreferencesDidChange")
    static let fileStatusListPreferencesDidChange = Notification.Name("GitExtensionsMac.fileStatusListPreferencesDidChange")
    static let blamePreferencesDidChange = Notification.Name("GitExtensionsMac.blamePreferencesDidChange")
    static let fileViewerPreferencesDidChange = Notification.Name("GitExtensionsMac.fileViewerPreferencesDidChange")
    static let fileViewerSettingsApplied = Notification.Name("GitExtensionsMac.fileViewerSettingsApplied")
}
