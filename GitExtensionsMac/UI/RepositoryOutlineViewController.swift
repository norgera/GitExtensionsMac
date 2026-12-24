import GitExtensionsCore
import GitCommands
import AppKit

final class RepositoryTreeNode: NSObject {
    enum Kind {
        case group
        case branch(Branch)
        case remote(Remote)
        case remoteBranch(Branch)
        case tag(Tag)
        case stash(Stash)
        case bisect(RevisionReference, commitID: ObjectID)
        case worktree(Worktree)
        case submodule(SubmoduleTreeItem)
        case folder(prefix: String, isRemote: Bool)
        case tagFolder(prefix: String)
    }

    let id: String
    let title: String
    let kind: Kind
    let symbolName: String
    let toolTip: String
    var children: [RepositoryTreeNode]
    var isRevisionVisible = true
    var isMerged = false

    init(
        id: String,
        title: String,
        kind: Kind,
        symbolName: String,
        toolTip: String? = nil,
        children: [RepositoryTreeNode] = []
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.symbolName = symbolName
        self.toolTip = toolTip ?? title
        self.children = children
    }
}

enum SubmoduleTreePresentation {
    static func menuTitle(_ item: SubmoduleTreeItem, showsStatus: Bool) -> String {
        if showsStatus { return title(item) }
        return item.repositoryURL.lastPathComponent + (item.branch.map { " (\($0))" } ?? "")
    }
    static func defaultCommand(_ item: SubmoduleTreeItem) -> String {
        item.isCurrent ? "repository.submodule.openGE" : "repository.submodule.open"
    }
    static func title(_ item: SubmoduleTreeItem) -> String {
        var text = item.repositoryURL.lastPathComponent
        if let branch = item.branch { text += " (\(branch))" }
        if item.commitState == .uninitialized { text += " (not initialized)" }
        if item.commitState == .missing { text += " (missing)" }
        if item.commitState == .conflicted { text += " (conflict)" }
        if let added = item.addedCommits, let removed = item.removedCommits, added != 0 || removed != 0 {
            text += " (+\(added)-\(removed))"
        }
        return text
    }
    static func icon(_ item: SubmoduleTreeItem) -> String {
        let direction: String? = switch item.commitState {
        case .ahead: "Up"
        case .behind: "Down"
        case .newer: "SemiUp"
        case .older: "SemiDown"
        default: nil
        }
        if let direction { return "SubmoduleRevision" + direction + (item.isDirty ? "Dirty" : "") }
        if item.isDirty { return "SubmoduleDirty" }
        return item.commitState == .modified || item.commitState == .conflicted ? "FileStatusModified" : "FolderSubmodule"
    }
    static func toolTip(_ item: SubmoduleTreeItem) -> String {
        if let summary = item.diffSummary { return SubmoduleDiffPresentation.text(summary, limitOutput: true) }
        if item.addedCommits == nil, item.removedCommits == nil, let counts = item.changeCounts {
            return counts.summary
        }
        var lines = [item.repositoryURL.path]
        if item.isTop { lines.append("Top superproject") }
        if item.isCurrent { lines.append("Current repository") }
        lines.append("Recorded gitlink: \(item.recordedID?.string ?? "—")")
        lines.append("Current commit: \(item.commitID?.string ?? "—")")
        let type: String = switch item.commitState {
        case .same: "Same commit"
        case .ahead: "Fast Forward"
        case .behind: "Rewind"
        case .newer: "Newer commit time"
        case .older: "Older commit time"
        case .modified: "Modified"
        case .missing: "Missing directory"
        case .uninitialized: "Not initialized"
        case .conflicted: "Conflict"
        }
        lines.append("Type: \(type)\(item.isDirty ? " (dirty)" : "")")
        if let added = item.addedCommits, let removed = item.removedCommits { lines.append("\(added) added / \(removed) removed commits") }
        if !item.commitDescription.isEmpty { lines.append(item.commitDescription) }
        return lines.joined(separator: "\n")
    }
}

enum RepositoryTreeBuilder {
    static func build(
        references: RepositoryReferenceState,
        navigation: RepositoryNavigationState,
        preferences: RepositoryTreePreferences,
        aheadBehind: [String: AheadBehindData] = [:]
    ) -> [RepositoryTreeNode] {
        let effectiveSortOrder: RepositoryTreeSortOrder = preferences.sortBy == .gitDefault
            ? .ascending
            : preferences.sortOrder
        let localDisplay = Dictionary(aheadBehind.values.map { ("refs/heads/" + $0.branch, $0.display()) }, uniquingKeysWith: { first, _ in first })
        let remoteDisplay = Dictionary(
            aheadBehind.values.sorted { $0.branch < $1.branch }.map { ($0.remoteRef, $0.display(reverse: true)) },
            uniquingKeysWith: { first, _ in first })
        let localBranches = buildBranchTree(
            references.branches,
            aheadBehind: localDisplay,
            isRemote: false,
            namespace: "local",
            sortBy: preferences.sortBy,
            sortOrder: effectiveSortOrder,
            patterns: preferences.prioritizedBranchNames
        )
        let branchesRoot = root(.branches, symbol: "LocalBranchRoot", children: localBranches)

        let activeRemoteNodes = prioritizedRemotes(navigation.remotes.filter { !$0.isDisabled }, order: effectiveSortOrder, patterns: preferences.prioritizedRemoteNames).map { remote in
            RepositoryTreeNode(
                id: "remote:\(remote.name)",
                title: remote.name,
                kind: .remote(remote),
                symbolName: remoteSymbol(for: remote),
                toolTip: remote.fetchURL,
                children: buildBranchTree(
                    remote.branches,
                    aheadBehind: remoteDisplay,
                    isRemote: true,
                    namespace: remote.name,
                    sortBy: preferences.sortBy,
                    sortOrder: effectiveSortOrder,
                    patterns: preferences.prioritizedBranchNames
                )
            )
        }
        let inactiveRemoteNodes = prioritizedRemotes(navigation.remotes.filter(\.isDisabled), order: effectiveSortOrder, patterns: preferences.prioritizedRemoteNames).map { remote in
            RepositoryTreeNode(
                id: "inactive-remote:\(remote.name)",
                title: remote.name,
                kind: .remote(remote),
                symbolName: "Remotes",
                toolTip: "Inactive remote\n\(remote.fetchURL)"
            )
        }
        let remoteNodes = inactiveRemoteNodes.isEmpty
            ? activeRemoteNodes
            : activeRemoteNodes + [RepositoryTreeNode(
                id: "remote-folder:inactive",
                title: "Inactive",
                kind: .folder(prefix: "", isRemote: true),
                symbolName: "FolderClosed",
                toolTip: "Inactive remotes",
                children: inactiveRemoteNodes
            )]
        let remotesRoot = root(.remotes, symbol: "RemoteBranchRoot", children: remoteNodes)

        let worktreeDisplayPaths = WorktreePresentation.displayPaths(navigation.worktrees)
        let worktreesRoot = root(
            .worktrees,
            symbol: "WorkTree",
            children: navigation.worktrees.map { worktree in
                RepositoryTreeNode(
                    id: "worktree:\(worktree.path)",
                    title: worktree.displayName(worktreeDisplayPaths[worktree.path] ?? worktree.name),
                    kind: .worktree(worktree),
                    symbolName: "WorkTree",
                    toolTip: "\(worktree.path)\(worktree.isCurrent ? " (current)" : worktree.isDeleted ? " (deleted)" : "")\nBranch: \(worktree.branchName)\(worktree.headID.map { "\nHEAD: \($0.shortString)" } ?? "")"
                )
            }
        )

        let tagsRoot = root(
            .tags,
            symbol: "TagHorizontal",
            children: buildTagTree(
                references.tags,
                sortBy: preferences.sortBy,
                sortOrder: effectiveSortOrder,
                patterns: preferences.prioritizedBranchNames
            )
        )

        let treeItems = navigation.submoduleTree.isEmpty ? navigation.submodules.map { module in
            SubmoduleTreeItem(repositoryURL: URL(fileURLWithPath: module.path), parentURL: URL(fileURLWithPath: module.parentPath),
                path: module.path, localPath: module.localPath, isCurrent: false, isTop: false,
                isInitialized: module.state != .uninitialized && module.state != .unknown, branch: nil,
                commitID: module.commitID, recordedID: module.expectedCommitID,
                commitState: module.state == .uninitialized ? .uninitialized : .same, isDirty: module.isDirty)
        } : navigation.submoduleTree
        let submoduleNodes = Dictionary(treeItems.map { submodule in
                return (submodule.path, RepositoryTreeNode(
                    id: "submodule:\(navigation.submoduleTree.isEmpty ? submodule.path : submodule.id)",
                    title: SubmoduleTreePresentation.title(submodule),
                    kind: .submodule(submodule),
                    symbolName: SubmoduleTreePresentation.icon(submodule),
                    toolTip: SubmoduleTreePresentation.toolTip(submodule),
                    children: []
                ))
        }, uniquingKeysWith: { first, _ in first })
        var submodulePaths = submoduleNodes
        for path in submoduleNodes.keys {
            let parts = path.split(separator: "/")
            for length in 1..<max(1, parts.count) {
                let prefix = parts.prefix(length).joined(separator: "/")
                if submodulePaths[prefix] == nil {
                    submodulePaths[prefix] = RepositoryTreeNode(id: "submodule-folder:\(prefix)", title: String(parts[length - 1]),
                        kind: .group, symbolName: "FolderClosed", toolTip: prefix)
                }
            }
        }
        var topSubmodules: [RepositoryTreeNode] = []
        for path in submodulePaths.keys.sorted(by: { $0.localizedCompare($1) == .orderedAscending }) {
            guard let node = submodulePaths[path] else { continue }
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            if !path.isEmpty, let parentNode = submodulePaths[parent] { parentNode.children.append(node) }
            else { topSubmodules.append(node) }
        }
        func compactFolders(_ node: RepositoryTreeNode) {
            for child in node.children { compactFolders(child) }
            node.children = node.children.map { child in
                guard child.id.hasPrefix("submodule-folder:") else { return child }
                var last = child
                var title = child.title
                while last.children.count == 1, let next = last.children.first, next.id.hasPrefix("submodule-folder:") {
                    title += "/" + next.title; last = next
                }
                return RepositoryTreeNode(id: child.id, title: title, kind: .group, symbolName: "FolderClosed", toolTip: last.toolTip, children: last.children)
            }
        }
        topSubmodules.forEach(compactFolders)
        let submodulesRoot = root(.submodules, symbol: "FolderSubmodule", children: topSubmodules)

        let stashesRoot = root(
            .stashes,
            symbol: "stash",
            children: navigation.stashes.map { stash in
                RepositoryTreeNode(
                    id: "stash:\(stash.selector)",
                    title: "\(stash.selector): \(stash.subject)",
                    kind: .stash(stash),
                    symbolName: "stash",
                    toolTip: "\(stash.selector) on \(stash.branchName)\n\(stash.subject)"
                )
            }
        )

        let roots: [RepositoryTreeRoot: RepositoryTreeNode] = [
            .branches: branchesRoot,
            .remotes: remotesRoot,
            .worktrees: worktreesRoot,
            .tags: tagsRoot,
            .submodules: submodulesRoot,
            .stashes: stashesRoot
        ]
        let configured = preferences.rootOrder.compactMap { root in
            preferences.visibleRoots.contains(root) ? roots[root] : nil
        }
        return (bisectRoot(references).map { [$0] } ?? []) + configured
    }

    static let bisectRootID = "root:bisect"

    private static func bisectRoot(_ references: RepositoryReferenceState) -> RepositoryTreeNode? {
        let order: [RevisionReference.Kind: Int] = [.bisectBad: 0, .bisectGood: 1, .bisect: 2]
        let refs = references.referencesByCommit
            .flatMap { id, refs in refs.filter(\.kind.isBisect).map { (commitID: id, reference: $0) } }
            .sorted { (order[$0.reference.kind] ?? 2, $0.reference.id) < (order[$1.reference.kind] ?? 2, $1.reference.id) }
        guard !refs.isEmpty else { return nil }
        let children = refs.map { id, reference in
            let name = String(reference.id.dropFirst("refs/bisect/".count))
            let title = name.hasSuffix("-\(id.string)") ? name.dropLast(id.string.count) + id.shortString : name
            let symbol = switch reference.kind {
            case .bisectBad: "BisectBad"
            case .bisectGood: "BisectGood"
            default: "BisectSkip"
            }
            return RepositoryTreeNode(id: "bisect:\(name)", title: title, kind: .bisect(reference, commitID: id), symbolName: symbol, toolTip: reference.id)
        }
        return RepositoryTreeNode(id: bisectRootID, title: "Bisect", kind: .group, symbolName: "Bisect", children: children)
    }

    private static func root(
        _ root: RepositoryTreeRoot,
        symbol: String,
        children: [RepositoryTreeNode]
    ) -> RepositoryTreeNode {
        RepositoryTreeNode(
            id: "root:\(root.rawValue)",
            title: root.title,
            kind: .group,
            symbolName: symbol,
            children: children
        )
    }

    private static func buildBranchTree(
        _ branches: [Branch],
        aheadBehind: [String: String],
        isRemote: Bool,
        namespace: String,
        sortBy: RepositoryTreeSortBy,
        sortOrder: RepositoryTreeSortOrder,
        patterns: String
    ) -> [RepositoryTreeNode] {
        var roots: [RepositoryTreeNode] = []
        for branch in sortedBranches(branches, by: sortBy, order: sortOrder, patterns: patterns) {
            let parts = branch.name.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var parent: RepositoryTreeNode?
            for (index, part) in parts.enumerated() {
                let prefix = parts.prefix(index + 1).joined(separator: "/")
                if index == parts.count - 1 {
                    let fullName = isRemote ? "\(namespace)/\(branch.name)" : branch.name
                    let state = [
                        branch.isCurrent ? "current" : nil,
                        branch.remoteName.map { "tracks \($0)" },
                        branch.ahead == 0 && branch.behind == 0 ? nil : "ahead \(branch.ahead), behind \(branch.behind)"
                    ].compactMap { $0 }.joined(separator: ", ")
                    let node = RepositoryTreeNode(
                        id: "\(isRemote ? "remote-branch" : "branch"):\(fullName)",
                        title: aheadBehind[branch.id].map { "\(part) (\($0))" } ?? part,
                        kind: isRemote ? .remoteBranch(branch) : .branch(branch),
                        symbolName: isRemote ? "BranchRemote" : "BranchLocal",
                        toolTip: state.isEmpty ? fullName : "\(fullName)\n\(state)"
                    )
                    if let parent { parent.children.append(node) } else { roots.append(node) }
                } else {
                    let siblings = parent?.children ?? roots
                    let id = "\(isRemote ? "remote-folder" : "branch-folder"):\(namespace):\(prefix)"
                    if let existing = siblings.first(where: { $0.id == id }) {
                        parent = existing
                    } else {
                        let folder = RepositoryTreeNode(
                            id: id,
                            title: part,
                            kind: .folder(prefix: prefix, isRemote: isRemote),
                            symbolName: "FolderClosed",
                            toolTip: prefix
                        )
                        if let parent { parent.children.append(folder) } else { roots.append(folder) }
                        parent = folder
                    }
                }
            }
        }
        if sortBy == .alphaNumeric || sortBy == .version || sortBy == .gitDefault {
            sortRecursively(&roots, order: sortOrder, versionAware: sortBy == .version, patterns: patterns)
        }
        return roots
    }

    private static func buildTagTree(
        _ tags: [Tag],
        sortBy: RepositoryTreeSortBy,
        sortOrder: RepositoryTreeSortOrder,
        patterns: String
    ) -> [RepositoryTreeNode] {
        var roots: [RepositoryTreeNode] = []
        for tag in sortedTags(tags, by: sortBy, order: sortOrder) {
            let parts = tag.name.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var parent: RepositoryTreeNode?
            for (index, part) in parts.enumerated() {
                let prefix = parts.prefix(index + 1).joined(separator: "/")
                if index == parts.count - 1 {
                    let leaf = RepositoryTreeNode(
                        id: "tag:\(tag.name)",
                        title: part,
                        kind: .tag(tag),
                        symbolName: "TagHorizontal",
                        toolTip: "\(tag.name)\n\(tag.commitID.shortString)"
                    )
                    if let parent { parent.children.append(leaf) } else { roots.append(leaf) }
                } else {
                    let id = "tag-folder:\(prefix)"
                    let siblings = parent?.children ?? roots
                    if let existing = siblings.first(where: { $0.id == id }) {
                        parent = existing
                    } else {
                        let folder = RepositoryTreeNode(
                            id: id,
                            title: part,
                            kind: .tagFolder(prefix: prefix),
                            symbolName: "FolderClosed",
                            toolTip: prefix
                        )
                        if let parent { parent.children.append(folder) } else { roots.append(folder) }
                        parent = folder
                    }
                }
            }
        }
        if sortBy == .alphaNumeric || sortBy == .version || sortBy == .gitDefault {
            sortRecursively(&roots, order: sortOrder, versionAware: sortBy == .version, patterns: patterns)
        }
        return roots
    }

    private static func sortedBranches(
        _ branches: [Branch],
        by sortBy: RepositoryTreeSortBy,
        order: RepositoryTreeSortOrder,
        patterns: String
    ) -> [Branch] {
        branches.sorted { lhs, rhs in
            let lhsPriority = branchPriority(lhs.name, patterns: patterns)
            let rhsPriority = branchPriority(rhs.name, patterns: patterns)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return compare(
                name: lhs.name,
                metadata: lhs.sortMetadata,
                remote: lhs.remoteName,
                toName: rhs.name,
                metadata: rhs.sortMetadata,
                remote: rhs.remoteName,
                by: sortBy,
                order: order
            )
        }
    }

    private static func sortedTags(
        _ tags: [Tag],
        by sortBy: RepositoryTreeSortBy,
        order: RepositoryTreeSortOrder
    ) -> [Tag] {
        tags.sorted { lhs, rhs in
            compare(
                name: lhs.name,
                metadata: lhs.sortMetadata,
                remote: nil,
                toName: rhs.name,
                metadata: rhs.sortMetadata,
                remote: nil,
                by: sortBy,
                order: order
            )
        }
    }

    private static func compare(
        name lhsName: String,
        metadata lhs: RepositoryReferenceSortMetadata,
        remote lhsRemote: String?,
        toName rhsName: String,
        metadata rhs: RepositoryReferenceSortMetadata,
        remote rhsRemote: String?,
        by sortBy: RepositoryTreeSortBy,
        order: RepositoryTreeSortOrder
    ) -> Bool {
        let result: ComparisonResult = switch sortBy {
        case .gitDefault, .alphaNumeric:
            lhsName.caseInsensitiveCompare(rhsName)
        case .version:
            lhsName.localizedStandardCompare(rhsName)
        case .originatingRemote:
            compareOptionalStrings(lhsRemote, rhsRemote, fallbackLeft: lhsName, fallbackRight: rhsName)
        case .authorDate:
            compareOptionalIntegers(lhs.authorDate, rhs.authorDate, fallbackLeft: lhsName, fallbackRight: rhsName)
        case .committerDate:
            compareOptionalIntegers(lhs.committerDate, rhs.committerDate, fallbackLeft: lhsName, fallbackRight: rhsName)
        case .creatorDate:
            compareOptionalIntegers(lhs.creatorDate, rhs.creatorDate, fallbackLeft: lhsName, fallbackRight: rhsName)
        case .taggerDate:
            compareOptionalIntegers(lhs.taggerDate, rhs.taggerDate, fallbackLeft: lhsName, fallbackRight: rhsName)
        case .objectSize:
            compareOptionalIntegers(lhs.objectSize, rhs.objectSize, fallbackLeft: lhsName, fallbackRight: rhsName)
        }
        return order == .ascending ? result == .orderedAscending : result == .orderedDescending
    }

    private static func compareOptionalIntegers(
        _ lhs: Int64?,
        _ rhs: Int64?,
        fallbackLeft: String,
        fallbackRight: String
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (lhs?, rhs?) where lhs != rhs: lhs < rhs ? .orderedAscending : .orderedDescending
        case (_?, nil): .orderedAscending
        case (nil, _?): .orderedDescending
        default: fallbackLeft.caseInsensitiveCompare(fallbackRight)
        }
    }

    private static func compareOptionalStrings(
        _ lhs: String?,
        _ rhs: String?,
        fallbackLeft: String,
        fallbackRight: String
    ) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (lhs?, rhs?) where lhs != rhs: lhs.caseInsensitiveCompare(rhs)
        case (_?, nil): .orderedAscending
        case (nil, _?): .orderedDescending
        default: fallbackLeft.caseInsensitiveCompare(fallbackRight)
        }
    }

    private static func branchPriority(_ name: String, patterns: String) -> Int {
        CommitInfoPresentation.priorityIndex(name, patterns: patterns) ?? Int.max
    }

    private static func prioritizedRemotes(
        _ remotes: [Remote],
        order: RepositoryTreeSortOrder,
        patterns: String
    ) -> [Remote] {
        sorted(remotes, by: \.name, order: order).enumerated().sorted { lhs, rhs in
            let lhsPriority = CommitInfoPresentation.priorityIndex(lhs.element.name, patterns: patterns) ?? Int.max
            let rhsPriority = CommitInfoPresentation.priorityIndex(rhs.element.name, patterns: patterns) ?? Int.max
            return lhsPriority == rhsPriority ? lhs.offset < rhs.offset : lhsPriority < rhsPriority
        }.map(\.element)
    }

    private static func sorted<T>(
        _ values: [T],
        by keyPath: KeyPath<T, String>,
        order: RepositoryTreeSortOrder
    ) -> [T] {
        values.sorted { lhs, rhs in
            let result = lhs[keyPath: keyPath].localizedStandardCompare(rhs[keyPath: keyPath])
            return order == .ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private static func sortRecursively(
        _ nodes: inout [RepositoryTreeNode],
        order: RepositoryTreeSortOrder,
        versionAware: Bool,
        patterns: String
    ) {
        nodes.sort {
            let lhsPriority = nodePriority($0, patterns: patterns)
            let rhsPriority = nodePriority($1, patterns: patterns)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            let result = versionAware
                ? sortTitle($0).localizedStandardCompare(sortTitle($1))
                : sortTitle($0).caseInsensitiveCompare(sortTitle($1))
            return order == .ascending ? result == .orderedAscending : result == .orderedDescending
        }
        for node in nodes { sortRecursively(&node.children, order: order, versionAware: versionAware, patterns: patterns) }
    }

    private static func sortTitle(_ node: RepositoryTreeNode) -> String {
        switch node.kind {
        case .branch(let branch), .remoteBranch(let branch): branch.name.split(separator: "/").last.map(String.init) ?? branch.name
        default: node.title
        }
    }

    private static func nodePriority(_ node: RepositoryTreeNode, patterns: String) -> Int {
        switch node.kind {
        case .branch(let branch), .remoteBranch(let branch): branchPriority(branch.name, patterns: patterns)
        case .folder(let prefix, _): branchPriority(prefix + "/", patterns: patterns)
        default: Int.max
        }
    }

    private static func remoteSymbol(for remote: Remote) -> String {
        let url = remote.fetchURL.lowercased()
        if url.contains("github.com") { return "GitHub" }
        if url.contains("bitbucket.") { return "BitBucket" }
        if url.contains("visualstudio.com") || url.contains("dev.azure.com") { return "VisualStudioTeamServices" }
        return "Remotes"
    }
}

enum RepositoryTreeStateResolver {
    static func survivingIDs(_ requested: Set<String>, in roots: [RepositoryTreeNode]) -> Set<String> {
        func collect(_ node: RepositoryTreeNode) -> Set<String> {
            node.children.reduce(into: Set([node.id])) { result, child in
                result.formUnion(collect(child))
            }
        }
        let available = roots.reduce(into: Set<String>()) { result, root in
            result.formUnion(collect(root))
        }
        return requested.intersection(available)
    }
}

private final class RepositoryOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onShortcut: ((String) -> Void)?

    var onToggleWithDescendants: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if flags == [.command, .shift], row >= 0, let onToggleWithDescendants {
            window?.makeFirstResponder(self)
            onToggleWithDescendants(row)
            return
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           let command = ApplicationHotkeys.shared.matching(event, category: "Repository tree") {
            onShortcut?(command)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let command = ApplicationHotkeys.shared.matching(event, category: "Repository tree") {
            onShortcut?(command)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

enum RepositoryTreeSearch {
    static func matches(_ text: String, in roots: [RepositoryTreeNode]) -> [RepositoryTreeNode] {
        var queue = roots.map { (node: $0, remote: String?.none) }
        var result: [RepositoryTreeNode] = []
        var index = 0
        while index < queue.count {
            let (node, remote) = queue[index]
            index += 1
            if searchText(of: node, remote: remote).range(of: text, options: .caseInsensitive) != nil { result.append(node) }
            queue += node.children.map { ($0, remoteName(of: node) ?? remote) }
        }
        return result
    }

    static func candidates(for text: String, in roots: [RepositoryTreeNode], limit: Int = 20) -> [String] {
        var result: [String] = []
        func collect(_ nodes: [RepositoryTreeNode], remote: String?) {
            for node in nodes {
                if !hasFullPath(node) || node.children.isEmpty { result.append(searchText(of: node, remote: remote)) }
                collect(node.children, remote: remoteName(of: node) ?? remote)
            }
        }
        for root in roots { collect(root.children, remote: nil) }
        return Array(result.lazy.filter { text.isEmpty || $0.range(of: text, options: .caseInsensitive) != nil }.prefix(limit))
    }

    private static func remoteName(of node: RepositoryTreeNode) -> String? {
        if case .remote(let remote) = node.kind { return remote.name }
        return nil
    }

    private static func hasFullPath(_ node: RepositoryTreeNode) -> Bool {
        switch node.kind {
        case .group, .worktree, .submodule: false
        default: true
        }
    }

    private static func searchText(of node: RepositoryTreeNode, remote: String?) -> String {
        switch node.kind {
        case .remote(let remote): remote.name
        case .folder(let prefix, _) where prefix.isEmpty: node.title
        case .folder(let prefix, let isRemote): isRemote ? [remote, prefix].compactMap { $0 }.joined(separator: "/") : prefix
        case .tagFolder(let prefix): prefix
        default: node.referenceName ?? node.title
        }
    }
}

private final class RepositoryTreeSearchField: NSTextField {
    var onShortcut: ((String) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if currentEditor() != nil,
           let command = ApplicationHotkeys.shared.matching(event, category: "Repository tree"),
           command != "tree.delete" {
            onShortcut?(command)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class RepositoryTreeSuggestionList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var onAccept: (() -> Void)?
    private var items: [String] = []
    private let table = NSTableView()
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Suggestion"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.rowHeight = AppSettingsStore.shared.applicationRowHeight(minimum: 18)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(accept)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .lineBorder
        panel.contentView = scroll
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
    }

    var selectedItem: String? { items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil }

    func show(_ candidates: [String], below field: NSTextField) {
        items = candidates
        table.reloadData()
        guard !items.isEmpty, let owner = field.window else { hide(); return }
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.scrollRowToVisible(0)
        let font = AppSettingsStore.shared.applicationFont(size: 11)
        let textWidth = items.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = max(300, ceil(textWidth) + 12)
        let height = min(800, table.rowHeight * CGFloat(items.count) + 2)
        table.tableColumns[0].width = width - 2
        let anchor = owner.convertToScreen(field.convert(field.bounds, to: nil))
        panel.setFrame(NSRect(x: anchor.minX, y: anchor.minY - height, width: width, height: height), display: true)
        if panel.parent !== owner { owner.addChildWindow(panel, ordered: .above) }
    }

    func moveSelection(by offset: Int) -> Bool {
        guard items.count > 1 else { return false }
        let current = table.selectedRow
        let next = offset > 0 ? (current + 1) % items.count : (current <= 0 ? items.count - 1 : current - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        return true
    }

    func hide() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func cancel() {
        table.deselectAll(nil)
        hide()
    }

    @objc private func accept() {
        if table.clickedRow >= 0 { onAccept?() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { GitExtensionsSelectionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = TableLabel(labelWithString: items[row])
        label.font = AppSettingsStore.shared.applicationFont(size: 11)
        return label
    }
}

final class RepositoryOutlineViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    var onSelection: ((RepositoryTreeNode) -> Void)?
    var onCommand: ((String, RepositoryTreeNode) -> Void)?
    var onFilterReferences: (([String]) -> Void)?

    var selectedRevisions: () -> [Commit] = { [] }
    var onCopyRevisionValue: ((String) -> Void)?

    var onScript: ((ScriptDefinition) -> Void)?

    private let outlineView = RepositoryOutlineView()
    private lazy var widthFitter = OutlineContentWidthFitter(outline: outlineView, chrome: 24) { item in
        guard let node = item as? RepositoryTreeNode else { return nil }
        let bold: Bool = switch node.kind {
        case .branch(let branch): branch.isCurrent
        case .worktree(let worktree): worktree.isCurrent
        case .submodule(let submodule): submodule.isCurrent
        default: false
        }
        return (node.title, AppSettingsStore.shared.applicationFont(size: 11, weight: bold ? .bold : .regular))
    }
    private let searchField = RepositoryTreeSearchField()
    private let suggestions = RepositoryTreeSuggestionList()
    private var searchCriteriaChanged = false
    private var searchResults: [String] = []
    private var highlightedNodes = Set<String>()
    private var visibleRoots: [RepositoryTreeNode] = []
    private var isBareRepository = false
    private var menuFocusedNode: RepositoryTreeNode?
    private var repositoryReferences: RepositoryReferenceState?
    private var repositoryNavigation: RepositoryNavigationState?
    private var repositoryAheadBehind: [String: AheadBehindData] = [:]
    private var hasAppliedRepositoryState = false
    private var ignoreSelectionChangedEvent = false

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let toolbar = AppKitFactory.toolbarBackground()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        let toolbarStack = NSStackView()
        toolbarStack.orientation = .horizontal
        toolbarStack.spacing = 1
        toolbarStack.alignment = .centerY
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false

        let collapse = AppKitFactory.resourceButton("CollapseAll", tooltip: "Collapse all", width: 29, adaptLightness: true, target: self, action: #selector(collapseAll))
        toolbarStack.addArrangedSubview(collapse)
        let rootButtons: [(RepositoryTreeRoot, String)] = [
            (.branches, "LocalBranchRoot"),
            (.remotes, "RemoteBranchRoot"),
            (.worktrees, "WorkTree"),
            (.tags, "TagHorizontal"),
            (.submodules, "FolderSubmodule"),
            (.stashes, "stash")
        ]
        let treePreferences = AppSettingsStore.shared.repositoryTreePreferences
        for (index, item) in rootButtons.enumerated() {
            let button = AppKitFactory.resourceButton(item.1, tooltip: item.0.title, width: 29, target: self, action: #selector(toggleRootVisibility(_:)))
            button.tag = index
            let isVisible = treePreferences.visibleRoots.contains(item.0)
            button.state = isVisible ? .on : .off
            button.setButtonType(.toggle)
            toolbarStack.addArrangedSubview(button)
        }
        toolbar.addSubview(toolbarStack)

        searchField.setAccessibilityLabel("Search")
        searchField.controlSize = .small
        searchField.isBezeled = true
        searchField.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.font = AppSettingsStore.shared.applicationFont(size: 11)
        searchField.bezelStyle = .squareBezel
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.onShortcut = { [weak self] in self?.performShortcut($0) }
        suggestions.onAccept = { [weak self] in self?.acceptSuggestion() }

        let searchButton = AppKitFactory.resourceButton("Preview", tooltip: "Search", width: 26, target: self, action: #selector(searchTree))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RepositoryObject"))
        column.title = "Repository objects"
        column.minWidth = 180
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = AppSettingsStore.shared.applicationRowHeight(minimum: 18)
        outlineView.indentationPerLevel = 19
        outlineView.style = .plain
        outlineView.focusRingType = .none
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.selectionHighlightStyle = .regular
        outlineView.target = self
        outlineView.doubleAction = #selector(openSelectedNode)
        outlineView.intercellSpacing = .zero
        outlineView.backgroundColor = .controlBackgroundColor
        outlineView.delegate = self
        outlineView.dataSource = self
        outlineView.onReturn = { [weak self] in self?.openSelectedNodeFromKeyboard() }
        outlineView.onShortcut = { [weak self] in self?.performShortcut($0) }
        outlineView.onToggleWithDescendants = { [weak self] in self?.toggleSelectionWithDescendants(row: $0) }

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        outlineView.menu = contextMenu

        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(toolbar)
        root.addSubview(searchField)
        root.addSubview(searchButton)
        root.addSubview(scrollView)

        let toolbarHeight = toolbar.heightAnchor.constraint(equalToConstant: 27)
        toolbarHeight.priority = .defaultHigh
        let searchHeight = searchField.heightAnchor.constraint(equalToConstant: 26)
        searchHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbarHeight,

            toolbarStack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 3),
            toolbarStack.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            searchField.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: searchButton.leadingAnchor),
            searchButton.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            searchButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            searchHeight,

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        view = root
    }

    func apply(
        identity: RepositoryIdentityState,
        references: RepositoryReferenceState,
        navigation: RepositoryNavigationState,
        aheadBehind: [String: AheadBehindData] = [:]
    ) {
        repositoryReferences = references
        repositoryAheadBehind = aheadBehind
        repositoryNavigation = navigation
        isBareRepository = identity.currentRepository.isBare
        rebuildTree(preservingExpansion: hasAppliedRepositoryState)
        hasAppliedRepositoryState = true
    }

    @objc private func collapseAll() {
        outlineView.collapseItem(nil, collapseChildren: true)
    }

    @objc private func toggleRootVisibility(_ sender: NSButton) {
        guard RepositoryTreeRoot.allCases.indices.contains(sender.tag) else { return }
        let root = RepositoryTreeRoot.allCases[sender.tag]
        var treePreferences = AppSettingsStore.shared.repositoryTreePreferences
        if sender.state == .on { treePreferences.visibleRoots.insert(root) }
        else { treePreferences.visibleRoots.remove(root) }
        AppSettingsStore.shared.saveRepositoryTreePreferences(treePreferences)
        if root == .stashes {
            var preferences = AppSettingsStore.shared.stashPreferences
            preferences.showStashesInRepositoryTree = sender.state == .on
            AppSettingsStore.shared.saveStashPreferences(preferences)
        } else if root == .tags {
            var preferences = AppSettingsStore.shared.tagPreferences
            preferences.showTagsInRepositoryTree = sender.state == .on
            AppSettingsStore.shared.saveTagPreferences(preferences)
        }
        rebuildTree(preservingExpansion: true)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        suggestions.hide()
    }

    func controlTextDidChange(_ obj: Notification) {
        searchCriteriaChanged = true
        let text = searchField.stringValue
        suggestions.show(RepositoryTreeSearch.candidates(for: text, in: visibleRoots), below: searchField)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        suggestions.hide()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): return suggestions.moveSelection(by: 1)
        case #selector(NSResponder.moveUp(_:)): return suggestions.moveSelection(by: -1)
        case #selector(NSResponder.insertNewline(_:)): acceptSuggestion(); return true
        case #selector(NSResponder.cancelOperation(_:)): suggestions.cancel(); return true
        default: return false
        }
    }

    private func acceptSuggestion() {
        if let selected = suggestions.selectedItem {
            searchField.stringValue = selected
            searchField.currentEditor()?.selectedRange = NSRange(location: (selected as NSString).length, length: 0)
        }
        searchCriteriaChanged = true
        searchTree()
    }

    @objc private func searchTree() {
        suggestions.hide()
        let criterion = searchField.stringValue
        let isBlank = criterion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if searchCriteriaChanged, !searchResults.isEmpty {
            searchCriteriaChanged = false
            searchResults = []
            highlightedNodes = []
            updateHighlights()
            if isBlank {
                view.window?.makeFirstResponder(searchField)
                return
            }
        }
        if searchResults.isEmpty, !isBlank {
            searchResults = RepositoryTreeSearch.matches(criterion, in: visibleRoots).map(\.id)
            highlightedNodes = Set(searchResults)
            updateHighlights()
        }
        guard !searchResults.isEmpty else { return }
        let next = searchResults.removeFirst()
        searchResults.append(next)
        if let node = node(withID: next) { selectNode(node) }
    }

    private func updateHighlights() {
        outlineView.enumerateAvailableRowViews { _, row in
            guard let node = self.outlineView.item(atRow: row) as? RepositoryTreeNode,
                  let cell = self.outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView else { return }
            self.configure(cell, for: node)
        }
    }

    private var hasExpandedBisect = false

    private func rebuildTree(preservingExpansion: Bool) {
        guard let repositoryReferences, let repositoryNavigation else { return }
        var expanded = preservingExpansion ? expandedNodeIDs() : []
        let selected = preservingExpansion ? selectedNodeIDs() : []
        var preferences = AppSettingsStore.shared.repositoryTreePreferences
        preferences.normalize()
        visibleRoots = RepositoryTreeBuilder.build(
            references: repositoryReferences,
            navigation: repositoryNavigation,
            preferences: preferences,
            aheadBehind: AppSettingsStore.shared.browseDisplayPreferences.showAheadBehind ? repositoryAheadBehind : [:]
        )
        if !hasExpandedBisect, visibleRoots.first?.id == RepositoryTreeBuilder.bisectRootID {
            hasExpandedBisect = true
            expanded.insert(RepositoryTreeBuilder.bisectRootID)
        }
        let available = Set(allNodes().map(\.id))
        searchResults.removeAll { !available.contains($0) }
        highlightedNodes.formIntersection(available)
        let wasIgnoringSelection = ignoreSelectionChangedEvent
        ignoreSelectionChangedEvent = true
        defer { ignoreSelectionChangedEvent = wasIgnoringSelection }
        outlineView.reloadData()
        widthFitter.setNeedsUpdate()
        if preservingExpansion {
            restore(expandedIDs: expanded, selectedIDs: selected)
        } else {
            applyInitialExpansionAndSelection()
        }
    }

    private func applyInitialExpansionAndSelection() {
        for root in visibleRoots {
            switch root.id {
            case "root:branches", "root:remotes", RepositoryTreeBuilder.bisectRootID: outlineView.expandItem(root)
            case "root:worktrees" where root.children.count > 1: outlineView.expandItem(root)
            case "root:submodules": outlineView.expandItem(root, expandChildren: true)
            default: break
            }
        }
        if let branches = visibleRoots.first(where: { $0.id == "root:branches" }) {
            outlineView.expandItem(branches)
            if let current = firstNode(in: branches, matching: { node in
                if case .branch(let branch) = node.kind { return branch.isCurrent }
                return false
            }) {
                expandAncestors(of: current, beneath: branches)
                let row = outlineView.row(forItem: current)
                if row >= 0 { outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            }
        }
    }

    private func restore(expandedIDs: Set<String>, selectedIDs: Set<String>) {
        let expandedIDs = RepositoryTreeStateResolver.survivingIDs(expandedIDs, in: visibleRoots)
        let selectedIDs = RepositoryTreeStateResolver.survivingIDs(selectedIDs, in: visibleRoots)
        for id in expandedIDs {
            if let node = node(withID: id) {
                expandAncestors(of: node)
                outlineView.expandItem(node)
            }
        }
        restoreSelection(selectedIDs)
        if outlineView.selectedRowIndexes.isEmpty,
           let current = allNodes().first(where: {
               if case .branch(let branch) = $0.kind { return branch.isCurrent }
               return false
           }) {
            selectNode(current)
        }
    }

    private func restoreSelection(_ ids: Set<String>) {
        let rows = IndexSet(ids.compactMap { id in
            guard let node = node(withID: id) else { return nil }
            expandAncestors(of: node)
            let row = outlineView.row(forItem: node)
            return row >= 0 ? row : nil
        })
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    private func expandedNodeIDs() -> Set<String> {
        Set(allNodes().filter { outlineView.isItemExpanded($0) }.map(\.id))
    }

    private func selectedNodeIDs() -> Set<String> {
        Set(outlineView.selectedRowIndexes.compactMap {
            (outlineView.item(atRow: $0) as? RepositoryTreeNode)?.id
        })
    }

    private func allNodes() -> [RepositoryTreeNode] {
        func flatten(_ node: RepositoryTreeNode) -> [RepositoryTreeNode] {
            [node] + node.children.flatMap(flatten)
        }
        return visibleRoots.flatMap(flatten)
    }

    private func node(withID id: String) -> RepositoryTreeNode? {
        allNodes().first(where: { $0.id == id })
    }

    private func selectNode(_ node: RepositoryTreeNode) {
        expandAncestors(of: node)
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    private func expandAncestors(of target: RepositoryTreeNode) {
        for root in visibleRoots where expandAncestors(of: target, beneath: root) { return }
    }

    private func firstNode(in node: RepositoryTreeNode, matching predicate: (RepositoryTreeNode) -> Bool) -> RepositoryTreeNode? {
        if predicate(node) { return node }
        for child in node.children {
            if let match = firstNode(in: child, matching: predicate) { return match }
        }
        return nil
    }

    @discardableResult
    private func expandAncestors(of target: RepositoryTreeNode, beneath node: RepositoryTreeNode) -> Bool {
        if node === target { return true }
        for child in node.children where expandAncestors(of: target, beneath: child) {
            outlineView.expandItem(node)
            return true
        }
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? RepositoryTreeNode)?.children.count ?? visibleRoots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? RepositoryTreeNode)?.children[index] ?? visibleRoots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? RepositoryTreeNode else { return false }
        return !node.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        GitExtensionsSelectionRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        return false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? RepositoryTreeNode else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("RepositoryTreeCell")
        let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? makeCell(identifier: identifier)
        configure(cell, for: node)
        return cell
    }

    private func configure(_ cell: NSTableCellView, for node: RepositoryTreeNode) {
        cell.textField?.stringValue = node.title
        let isHiddenRevision: Bool = switch node.kind {
        case .branch, .remoteBranch, .tag, .stash, .bisect: !node.isRevisionVisible
        default: false
        }
        let symbolName: String = switch node.kind {
        case _ where isHiddenRevision: "EyeClosed"
        case .branch where node.isMerged: "BranchLocalMerged"
        case .remoteBranch where node.isMerged: "BranchRemoteMerged"
        case .remote(let remote) where remote.isDisabled: "EyeClosed"
        default: node.symbolName
        }
        let adaptsLightness = ["Branch", "EyeClosed", "EyeOpened", "RemoteEnableAndFetch"].contains(symbolName)
        let image = AppKitFactory.resourceImage(symbolName, accessibilityDescription: node.title, adaptLightness: adaptsLightness)
            ?? NSImage(systemSymbolName: symbolName, accessibilityDescription: node.title)
        image?.isTemplate = false
        cell.imageView?.image = image
        cell.imageView?.contentTintColor = nil
        cell.toolTip = node.toolTip
        switch node.kind {
        case .branch, .remoteBranch:
            let fullPath = node.referenceName ?? node.title
            if !node.isRevisionVisible {
                cell.toolTip = "'\(fullPath)' is not currently visible"
            } else if node.isMerged {
                cell.toolTip = "'\(fullPath.split(separator: "/").last.map(String.init) ?? fullPath)' is contained in the currently selected commit"
            }
        default:
            break
        }

        switch node.kind {
        case .branch(let branch) where branch.isCurrent:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11, weight: .bold)
            cell.textField?.textColor = .labelColor
        case .worktree(let worktree) where worktree.isCurrent:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11, weight: .bold)
            cell.textField?.textColor = .labelColor
        case .submodule(let item) where item.isCurrent:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11, weight: .bold)
            cell.textField?.textColor = .labelColor
        case _ where isHiddenRevision:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11)
            cell.textField?.textColor = .tertiaryLabelColor
        case .remote(let remote) where remote.isDisabled:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11)
            cell.textField?.textColor = .secondaryLabelColor
        case .worktree(let worktree) where worktree.isDeleted:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11)
            cell.textField?.textColor = .secondaryLabelColor
        default:
            cell.textField?.font = AppSettingsStore.shared.applicationFont(size: 11)
            cell.textField?.textColor = .labelColor
        }
        let row = outlineView.row(forItem: node)
        let isHighlighted = highlightedNodes.contains(node.id) && !outlineView.selectedRowIndexes.contains(row)
        cell.textField?.drawsBackground = isHighlighted
        if isHighlighted {
            cell.textField?.backgroundColor = ApplicationColors.infoBackground
            cell.textField?.textColor = ApplicationColors.infoText
        }
    }

    private func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byClipping
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.imageView = image
        cell.textField = text
        cell.addSubview(image)
        cell.addSubview(text)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 3),
            text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -3),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if !highlightedNodes.isEmpty { updateHighlights() }
        guard !ignoreSelectionChangedEvent, outlineView.selectedRow >= 0,
              let node = outlineView.item(atRow: outlineView.selectedRow) as? RepositoryTreeNode else { return }

        if node.objectID != nil, !node.isRevisionVisible {
            switch node.kind {
            case .branch, .remoteBranch:
                guard TrackingBranchNavigation.canNavigate(visible: node.isRevisionVisible, alternate: NSEvent.modifierFlags.contains(.option)) else { return }
            default: return
            }
        }
        onSelection?(node)
    }

    func toggleSelectionWithDescendants(row: Int) {
        guard let node = outlineView.item(atRow: row) as? RepositoryTreeNode else { return }
        let select = !outlineView.selectedRowIndexes.contains(row)
        outlineView.expandItem(node, expandChildren: true)
        func nodes(_ node: RepositoryTreeNode) -> [RepositoryTreeNode] { [node] + node.children.flatMap(nodes) }
        let rows = IndexSet(nodes(node).map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
        if select { outlineView.selectRowIndexes(rows, byExtendingSelection: true) }
        else { rows.forEach { outlineView.deselectRow($0) } }
    }

    func contextMenu(forRow row: Int) -> NSMenu {
        let menu = NSMenu()
        guard let node = outlineView.item(atRow: row) as? RepositoryTreeNode else { return menu }
        if !outlineView.selectedRowIndexes.contains(row) {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        populateMenu(menu, focused: node)
        return menu
    }

    var rowCount: Int { outlineView.numberOfRows }
    func node(atRow row: Int) -> RepositoryTreeNode? { outlineView.item(atRow: row) as? RepositoryTreeNode }
    func expandAll() { outlineView.expandItem(nil, expandChildren: true) }
    func reloadForTesting() { rebuildTree(preservingExpansion: true) }
    var selectedNodesForTesting: [RepositoryTreeNode] { selectedNodes() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard outlineView.clickedRow >= 0,
              let node = outlineView.item(atRow: outlineView.clickedRow) as? RepositoryTreeNode else {
            menu.removeAllItems()
            return
        }
        if !outlineView.selectedRowIndexes.contains(outlineView.clickedRow) {
            outlineView.selectRowIndexes(IndexSet(integer: outlineView.clickedRow), byExtendingSelection: false)
        }

        populateMenu(menu, focused: node)
    }

    func performShortcut(_ command: String) {
        if command == "tree.search" { searchTree(); return }
        if command == "tree.multiSelectWithChildren" {
            outlineView.selectedRowIndexes.reversed().forEach { row in
                guard let node = outlineView.item(atRow: row) as? RepositoryTreeNode else { return }
                outlineView.expandItem(node, expandChildren: true)
                func nodes(_ node: RepositoryTreeNode) -> [RepositoryTreeNode] { [node] + node.children.flatMap(nodes) }
                outlineView.selectRowIndexes(IndexSet(nodes(node).map { outlineView.row(forItem: $0) }.filter { $0 >= 0 }), byExtendingSelection: true)
            }
            return
        }
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? RepositoryTreeNode else { return }
        let menu = NSMenu()
        populateMenu(menu, focused: node)

        let ids: Set<String> = command == "tree.rename" ? ["repository.branch.rename"] : [
            "repository.branch.delete", "repository.remoteBranch.delete", "repository.tag.delete"
        ]
        func find(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items where item.isEnabled {
                if let id = item.identifier?.rawValue, ids.contains(id), item.action != nil { return item }
                if let submenu = item.submenu, let match = find(submenu) { return match }
            }
            return nil
        }
        if let item = find(menu) { performMenuCommand(item) }
    }

    private func populateMenu(_ menu: NSMenu, focused node: RepositoryTreeNode) {

        let selectedNodes = outlineView.selectedRowIndexes.compactMap { index in
            outlineView.item(atRow: index) as? RepositoryTreeNode
        }
        let parents = selectedNodes.filter { !$0.children.isEmpty }
        var context = RepositoryContextMenuContext(
            focused: node.menuKind,
            selected: selectedNodes.map(\.menuKind),
            selectedHaveChildren: !parents.isEmpty,
            selectedHaveExpandableChildren: parents.contains { !outlineView.isItemExpanded($0) },
            selectedHaveCollapsibleChildren: parents.contains { outlineView.isItemExpanded($0) },
            isBareRepository: isBareRepository,
            focusedRootCanMoveUp: rootIndex(of: node).map { $0 > 0 && visibleRoots[$0 - 1].id != RepositoryTreeBuilder.bisectRootID } ?? false,
            focusedRootCanMoveDown: rootIndex(of: node).map { $0 < visibleRoots.count - 1 } ?? false
        )
        context.focusedRevisionVisible = node.isRevisionVisible
        context.copyRevisions = selectedRevisions()
        context.scripts = ((try? ApplicationScriptsStore.shared.load()) ?? []).filter(\.enabled)
            .map { ($0.id.uuidString, $0.name, $0.addToRevisionGridContextMenu) }
        let preferences = AppSettingsStore.shared.repositoryTreePreferences
        context.sortByIsGitDefault = preferences.sortBy == .gitDefault
        populatePlaceholderMenu(menu, with: RepositoryContextMenuBuilder.build(context))
        menuFocusedNode = node

        retargetMenuItems(in: menu, where: { $0.hasPrefix("repository.") || $0.hasPrefix("revision.copy.") },
                          target: self, action: #selector(performMenuCommand(_:)))

        menuItem(withIdentifier: "repository.sortBy.\(preferences.sortBy.rawValue)", in: menu)?.state = .on
        menuItem(withIdentifier: "repository.sortOrder.\(preferences.sortOrder.rawValue)", in: menu)?.state = .on

        if !menu.items.contains(where: \.isEnabled) { menu.removeAllItems() }
    }

    @objc private func performMenuCommand(_ sender: NSMenuItem) {
        guard let identifier = sender.identifier?.rawValue, let menuFocusedNode else { return }
        if identifier.hasPrefix("revision.copy.") {
            onCopyRevisionValue?(identifier)
            return
        }
        if identifier.hasPrefix("repository.script.run.") {
            let scriptID = String(identifier.dropFirst("repository.script.run.".count))
            if let script = ((try? ApplicationScriptsStore.shared.load()) ?? []).first(where: { $0.id.uuidString == scriptID }) { onScript?(script) }
            return
        }
        switch identifier {
        case "repository.worktree.copyPath":
            copyToClipboard(menuFocusedNode.copyValue)
            return
        case "repository.filter":
            let references = outlineView.selectedRowIndexes.compactMap {
                (outlineView.item(atRow: $0) as? RepositoryTreeNode)?.referenceName
            }
            onFilterReferences?(references)
            return
        case "repository.expand":
            selectedNodes().forEach { outlineView.expandItem($0, expandChildren: true) }
            return
        case "repository.collapse":
            selectedNodes().forEach { outlineView.collapseItem($0, collapseChildren: true) }
            return
        case "repository.root.moveUp":
            moveRoot(menuFocusedNode, offset: -1)
            return
        case "repository.root.moveDown":
            moveRoot(menuFocusedNode, offset: 1)
            return
        case "repository.sortOrder.ascending":
            setSortOrder(.ascending)
            return
        case "repository.sortOrder.descending":
            setSortOrder(.descending)
            return
        case "repository.worktree.show":
            if case .worktree(let worktree) = menuFocusedNode.kind {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.path)])
            }
            return
        default:
            let sortPrefix = "repository.sortBy."
            if identifier.hasPrefix(sortPrefix),
               let sortBy = RepositoryTreeSortBy(rawValue: String(identifier.dropFirst(sortPrefix.count))) {
                setSortBy(sortBy)
                return
            }
            break
        }
        onCommand?(identifier, menuFocusedNode)
    }

    private func selectedNodes() -> [RepositoryTreeNode] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? RepositoryTreeNode }
    }

    private func copyToClipboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    private func rootIndex(of node: RepositoryTreeNode) -> Int? {
        visibleRoots.firstIndex(where: { $0.id == node.id })
    }

    private func moveRoot(_ node: RepositoryTreeNode, offset: Int) {
        guard let root = node.repositoryTreeRoot else { return }
        var preferences = AppSettingsStore.shared.repositoryTreePreferences
        guard let index = preferences.rootOrder.firstIndex(of: root) else { return }

        var destination = index + offset
        while preferences.rootOrder.indices.contains(destination), !preferences.visibleRoots.contains(preferences.rootOrder[destination]) {
            destination += offset
        }
        guard preferences.rootOrder.indices.contains(destination) else { return }
        preferences.rootOrder.swapAt(index, destination)
        AppSettingsStore.shared.saveRepositoryTreePreferences(preferences)
        rebuildTree(preservingExpansion: true)
    }

    private func setSortOrder(_ order: RepositoryTreeSortOrder) {
        var preferences = AppSettingsStore.shared.repositoryTreePreferences
        preferences.sortOrder = order
        AppSettingsStore.shared.saveRepositoryTreePreferences(preferences)
        rebuildTree(preservingExpansion: true)
    }

    private func setSortBy(_ sortBy: RepositoryTreeSortBy) {
        var preferences = AppSettingsStore.shared.repositoryTreePreferences
        preferences.sortBy = sortBy
        AppSettingsStore.shared.saveRepositoryTreePreferences(preferences)
        rebuildTree(preservingExpansion: true)
    }

    @objc private func openSelectedNode() {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? RepositoryTreeNode else { return }
        performDefaultAction(for: node)
    }

    private func openSelectedNodeFromKeyboard() {
        guard outlineView.selectedRow >= 0,
              let node = outlineView.item(atRow: outlineView.selectedRow) as? RepositoryTreeNode else { return }
        performDefaultAction(for: node)
    }

    private func performDefaultAction(for node: RepositoryTreeNode) {
        switch node.kind {
        case .branch:
            guard !isBareRepository else { return }
            onCommand?("repository.branch.checkout", node)
        case .remoteBranch:
            guard !isBareRepository else { return }
            onCommand?("repository.remoteBranch.checkout", node)
        case .tag:
            guard !isBareRepository else { return }
            onCommand?("repository.tag.createBranch", node)
        case .stash:
            guard !isBareRepository else { return }
            onCommand?("repository.stash.open", node)
        case .remote:
            onCommand?("repository.remote.manage", node)
        case .worktree(let worktree) where worktree.canOpen:
            onCommand?("repository.worktree.open", node)
        case .bisect:
            if node.isRevisionVisible { onSelection?(node) }
        case .submodule(let submodule):
            onCommand?(SubmoduleTreePresentation.defaultCommand(submodule), node)
        default:
            break
        }
    }

    func updateRevisionState(revisions: [Commit], selectedRevisionID: RevisionID?) {
        let visible = Set(revisions.map(\.id))
        let commitsByID = Dictionary(uniqueKeysWithValues: revisions.map { ($0.id, $0) })
        var ancestors = Set<RevisionID>()
        var pending = selectedRevisionID.map { [$0] } ?? []
        while let id = pending.popLast() {
            guard ancestors.insert(id).inserted else { continue }
            pending.append(contentsOf: commitsByID[id]?.graphParentIDs ?? [])
        }
        for node in allNodes() {
            guard let objectID = node.objectID else { continue }
            let revisionID = RevisionID.object(objectID)
            node.isRevisionVisible = visible.contains(revisionID)
            switch node.kind {
            case .branch, .remoteBranch:
                node.isMerged = ancestors.contains(revisionID) && revisionID != selectedRevisionID
            default:
                node.isMerged = false
            }
        }

        guard outlineView.numberOfRows > 0 else { return }
        outlineView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outlineView.numberOfRows),
                               columnIndexes: IndexSet(integersIn: 0..<outlineView.numberOfColumns))
    }

    func select(reference: RevisionReference) {
        let node = allNodes().first { candidate in
            switch (reference.kind, candidate.kind) {
            case (.currentBranch, .branch(let branch)), (.localBranch, .branch(let branch)):
                return branch.name == reference.name
            case (.remoteBranch, .remoteBranch(let branch)):
                let fullName = branch.remoteName.map { "\($0)/\(branch.name)" } ?? branch.name
                return fullName == reference.name
            case (.tag, .tag(let tag)):
                return tag.name == reference.name
            case (.stash, .stash(let stash)):
                return stash.selector == reference.name
            default:
                return false
            }
        }
        if let node { selectNode(node) }
    }
}

private extension RepositoryTreeNode {
    var menuKind: RepositoryMenuNodeKind {
        switch kind {
        case .group:
            if id.hasPrefix("submodule-folder:") { return .group(.other) }
            return .group(RepositoryMenuNodeKind.Group(rawValue: title) ?? .other)
        case .branch(let branch):
            return .localBranch(isCurrent: branch.isCurrent)
        case .remote(let remote):
            let normalizedURL = remote.fetchURL.lowercased()
            return .remote(
                enabled: !remote.isDisabled,
                hasHTTPURL: normalizedURL.hasPrefix("http://") || normalizedURL.hasPrefix("https://")
            )
        case .remoteBranch:
            return .remoteBranch
        case .tag:
            return .tag
        case .stash:
            return .stash
        case .bisect:
            return .bisect
        case .worktree(let worktree):
            return .worktree(
                isCurrent: worktree.isCurrent,
                pathExists: !worktree.isDeleted && FileManager.default.fileExists(atPath: worktree.path),
                isMain: worktree.isMain
            )
        case .submodule(let submodule):
            return .submodule(isInitialized: submodule.isInitialized, isCurrent: submodule.isCurrent)
        case .folder(_, let isRemote):
            return isRemote ? .remoteBranchFolder : .branchFolder
        case .tagFolder:
            return .tagFolder
        }
    }

    var repositoryTreeRoot: RepositoryTreeRoot? {
        guard id.hasPrefix("root:") else { return nil }
        return RepositoryTreeRoot(rawValue: String(id.dropFirst("root:".count)))
    }

    var objectID: ObjectID? {
        switch kind {
        case .branch(let branch), .remoteBranch(let branch): branch.commitID
        case .tag(let tag): tag.commitID
        case .stash(let stash): stash.commitID
        case .bisect(_, let commitID): commitID
        default: nil
        }
    }

    var referenceName: String? {
        switch kind {
        case .branch(let branch): branch.name
        case .remoteBranch(let branch): branch.remoteName.map { "\($0)/\(branch.name)" } ?? branch.name
        case .tag(let tag): tag.name
        case .stash(let stash): stash.selector
        case .bisect(let reference, _): reference.name
        default: nil
        }
    }

    var copyValue: String {
        switch kind {
        case .worktree(let worktree): worktree.path
        default: referenceName ?? title
        }
    }
}
