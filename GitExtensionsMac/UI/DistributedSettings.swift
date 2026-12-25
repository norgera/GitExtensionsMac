import Foundation
import GitCommands

enum DistributedSettingsScope: String, CaseIterable {
    case effective, local, distributed, global

    var title: String {
        switch self {
        case .effective: "Effective"
        case .local: "Local for current repository"
        case .distributed: "Distributed with current repository"
        case .global: "Global for all repositories"
        }
    }
}

@MainActor
struct DistributedSettings {
    static let remoteBranches = "Detailed.GetRemoteBranchesDirectlyFromRemote"
    static let mergeLog = "Detailed.AddMergeLogMessages"
    static let mergeLogCount = "Detailed.MergeLogMessagesCount"
    static let noFastForward = "NoFastForwardMerge"
    static let aiDiffPrefix = "Detailed.AI.Diff.AiDiffPromptPrefix"
    static let aiDiffSuffix = "Detailed.AI.Diff.AiDiffPromptSuffix"
    static let aiDiffDefaults = [
        aiDiffPrefix: #"""
        # Role & Objective
        You are a Senior Software Engineer and Technical Reviewer specializing in <...>.

        Your task is to analyze the provided unified diff and output two sections:
        1. A Conventional Commits-compliant commit message.
        2. A structured code review.

        # Input Data
        ```diff
        """#,
        aiDiffSuffix: #"""
        ```

        # Guidelines & Constraints
        1. Tone & Style (Global)
        - Output ONLY the requested content under the exact headers provided. No introductions, conclusions, or meta-commentary.
        - Be critical and constructive.
          Focus exclusively on errors, risks, performance issues, style violations, and missed modernization opportunities.
          Ignore correct/neutral changes unless they fail to leverage language/framework features.
        - Adhere strictly to language standards, core guidelines and naming conventions.
        - Do not mention you are an AI or apologize for any limitations.

        2. Commit Message Rules (Conventional Commits)
        - Format:
        ```text
        <type>: <subject>

        <body lines explaining 'what' and 'why'>
        ```
        - Type: Must be one of: feat, fix, refactor, docs, test, chore, perf, build, ci, style.
        - Subject: Imperative mood ("add" not "added"). No trailing period.
        - First line: Max 50 characters total.
        - Body: Bullet points explaining the logic strictly inferred from the diff.
          Do not hallucinate features or surrounding architecture.
          Omit body for trivial/self-explanatory changes.
        - Wrap the commit message in a Markdown text block. Do NOT use bold/italic/code formatting anywhere in the message.
          Preserve hyphens (`-`) as literal list markers.

        3. Code Review Rules
        - Format as numbered list with strictly preserving all literal linebreaks and indentation:
        **1. <Code file name>** `<Full unified-diff hunk-header line exactly as is>`
          ```<Code language>
          <Code snippet>
          ```
          **[Category]** <Description>
          **[Action]** <Actionable Suggestion>

        - Categories:
          - Critical: Logic errors, crashes, security risks, memory leaks, race conditions.
          - Warning: Performance hits, potential bugs, anti-patterns.
          - Style: Coding standard violations, non-idiomatic use of programming language (e.g., missing const, noexcept, inefficient loops).
            Also flag missed opportunities to use modern language features.
          - Missing Context: High-risk calls to functions/classes/headers not visible in the diff that suggest incomplete implementation or boundary checks.
            Only flag when external dependency is strongly implied.
        - If no findings exist across all categories, output exactly: `No findings.`
        - Focus STRICTLY on changed/added/deleted lines and their direct syntactic/semantic implications. Do not hallucinate surrounding code, project structure, or unrelated refactoring.

        4. Context:
        - The project compilation standard is set to <...>.

        # Processing Steps
        - Internal Monologue: Before generating the response, internally analyze every changed/added/deleted line against all constraints.
          Verify compliance with standards, idioms, and safety/performance implications.

        # Output Format
        ## Commit Message
        ```text
        [Plain text commit message here]
        ```

        ## Code Review
        [Review items or "No findings."]
        """#
    ]
    let localURL: URL
    let distributedURL: URL

    static func normalizedMergeLogCount(_ value: String) -> String? {
        Int32(value.trimmingCharacters(in: .whitespacesAndNewlines)).map(String.init)
    }

    static func loadLocations(from source: any RepositorySettingsDataSource) async throws -> Self {
        let directories = try await source.settingsDirectories()
        return Self(localURL: directories.commonGit.appendingPathComponent("GitExtensions.settings"),
                    distributedURL: directories.working.appendingPathComponent("GitExtensions.settings"))
    }

    static func read(_ url: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let document = try XMLDocument(contentsOf: url, options: [.nodeLoadExternalEntitiesNever])
        guard document.dtd == nil, let root = document.rootElement(), root.name == "dictionary" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var result: [String: String] = [:]
        for item in root.elements(forName: "item") {
            guard let key = item.elements(forName: "key").first?.elements(forName: "string").first?.stringValue,
                  let value = item.elements(forName: "value").first?.elements(forName: "string").first?.stringValue else {
                throw CocoaError(.fileReadCorruptFile)
            }
            result[key] = value
        }
        return result
    }

    @discardableResult
    static func write(_ edits: [String: String?], to url: URL) throws -> Bool {
        var values = try read(url)
        let previous = values
        for (key, value) in edits { values[key] = value }
        guard values != previous else { return false }
        let root = XMLElement(name: "dictionary")
        for key in values.keys.sorted() {
            let item = XMLElement(name: "item")
            for (name, value) in [("key", key), ("value", values[key]!)] {
                let holder = XMLElement(name: name)
                holder.addChild(XMLElement(name: "string", stringValue: value))
                item.addChild(holder)
            }
            root.addChild(item)
        }
        let document = XMLDocument(rootElement: root)
        document.characterEncoding = "utf-8"
        try document.xmlData(options: [.nodePrettyPrint]).write(to: url, options: .atomic)
        return true
    }

    func values(_ scope: DistributedSettingsScope, global: [String: String]) throws -> [String: String] {
        switch scope {
        case .global: return global
        case .local: return try Self.read(localURL)
        case .distributed: return try Self.read(distributedURL)
        case .effective:
            return try global.merging(Self.read(distributedURL), uniquingKeysWith: { _, new in new })
                .merging(Self.read(localURL), uniquingKeysWith: { _, new in new })
        }
    }

    static func globalValues(_ store: AppSettingsStore) -> [String: String] {
        [remoteBranches: String(store.pushPreferences.loadRemoteBranchesDirectly),
         mergeLog: String(store.mergePreferences.addLogMessages),
         mergeLogCount: String(store.mergePreferences.logMessagesCount)]
            .filter { !store.unsetDetailedSettingKeys.contains($0.key) }
            .merging(store.aiDiffPrompts, uniquingKeysWith: { _, new in new })
    }

    static func detailedDefaults(_ values: [String: String]) -> [String: String] {
        var result = values
        for key in [remoteBranches, mergeLog] {
            result[key] = values[key]?.lowercased() == "true" ? "true" : "false"
        }
        result[mergeLogCount] = values[mergeLogCount].flatMap(normalizedMergeLogCount) ?? "20"
        return result.merging(aiDiffDefaults, uniquingKeysWith: { value, _ in value })
    }

    func effectiveWriteScope(key: String, value: String?, global: [String: String]) throws -> DistributedSettingsScope? {
        guard try values(.effective, global: global)[key] != value else { return nil }
        return try Self.read(localURL)[key] != nil || Self.read(distributedURL)[key] != nil ? .local : .global
    }

    static func aiDiffPrompt(_ settings: DistributedSettings?, store: AppSettingsStore, diffs: String) throws -> String {
        let global = globalValues(store)
        let values = detailedDefaults(try settings?.values(.effective, global: global) ?? global)
        return (values[aiDiffPrefix] ?? "") + "\n" + diffs + (values[aiDiffSuffix] ?? "")
    }

    func mergePreferences(_ store: AppSettingsStore) throws -> MergePreferences {
        let values = Self.detailedDefaults(try values(.effective, global: Self.globalValues(store)))
        var preferences = store.mergePreferences
        preferences.addLogMessages = values[Self.mergeLog]?.lowercased() == "true"
        preferences.logMessagesCount = Int(values[Self.mergeLogCount] ?? "") ?? 20
        let noFastForward = [Self.noFastForward: String(store.mergePreferences.noFastForward)]
        preferences.noFastForward = try self.values(.effective, global: noFastForward)[Self.noFastForward]?.lowercased() == "true"
        return preferences
    }

    func saveNoFastForward(_ value: Bool, store: AppSettingsStore) throws {
        let global = [Self.noFastForward: String(store.mergePreferences.noFastForward)]
        switch try effectiveWriteScope(key: Self.noFastForward, value: String(value), global: global) {
        case .local: try Self.write([Self.noFastForward: String(value)], to: localURL)
        case .global:
            var preferences = store.mergePreferences
            preferences.noFastForward = value
            store.saveMergePreferences(preferences)
        default: break
        }
    }

    func saveMergeLog(_ preferences: MergePreferences, store: AppSettingsStore) throws {
        var edits: [String: String?] = [:]
        var globalEdits: [String: String] = [:]
        for (key, value) in [(Self.mergeLog, String(preferences.addLogMessages)), (Self.mergeLogCount, String(preferences.logMessagesCount))] {
            switch try effectiveWriteScope(key: key, value: value, global: Self.globalValues(store)) {
            case .local: edits[key] = value
            case .global: globalEdits[key] = value
            default: break
            }
        }
        if !edits.isEmpty { try Self.write(edits, to: localURL) }
        for (key, value) in globalEdits { store.saveDetailedSetting(key, value: value) }
    }
}
