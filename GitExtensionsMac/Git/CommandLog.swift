import Foundation
import CoreFoundation

enum CommandLogContext {
    static let entryID = TaskLocal<UUID?>(wrappedValue: nil)
}

package enum ProcessOutputHistory {
    package static let recording = TaskLocal<Bool>(wrappedValue: false)
    package static let presentsCommands = TaskLocal<Bool>(wrappedValue: false)
    package static let presentedOutput = TaskLocal<GitOutputHandler?>(wrappedValue: nil)
    package static var presentedOutputHandler: GitOutputHandler {
        presentedOutput.wrappedValue ?? { _ in }
    }
    package static var recordsOutput: Bool { recording.wrappedValue }
}

package struct ProcessOutputRecord: Sendable, Equatable {
    package let command: CommandLogEntry
    package let finishedAt: Date
    package let output: String
}

package struct CommandLogEntry: Sendable, Identifiable, Equatable {
    package let id: UUID
    package let startedAt: Date
    package let arguments: [String]
    package let directory: String
    package let accessesRemote: Bool
    package let mayChangeRepository: Bool
    package var executable = "git"
    package var isGit = true
    package var processID: Int32?
    package var isOnMainThread = false
    fileprivate var startedUptime = ProcessInfo.processInfo.systemUptime
    package var duration: TimeInterval?
    package var exitStatus: Int32?
    package var cancelled = false
    package var failedToExecute = false
    package var stdoutBytes = 0
    package var stderrBytes = 0
    package var callStack: [String] = []

    package var commandLine: String {
        Self.quoted([executable] + arguments)
    }

    package var displayCommand: String {
        if !isGit { return commandLine }
        return Self.quoted(["git"] + Self.argumentsWithoutConfiguration(arguments))
    }

    package var columnLine: String {
        let time = Self.timeFormatter.string(from: startedAt)
        let elapsed = duration.map { (Self.durationFormatter.string(from: NSNumber(value: $0 * 1000)) ?? "") + " ms" } ?? "running"
        let exit = exitStatus.map(String.init) ?? (failedToExecute || cancelled ? "exc" : "")
        return [time, Self.padded(elapsed, 9), Self.padded(processID.map(String.init) ?? "", 7), isOnMainThread ? "UI" : "  ",
                Self.padded(exit, 3), displayCommand].joined(separator: " ") + (cancelled ? "  cancelled" : "")
    }

    package func fullLine(separator: String) -> String {
        let elapsed = duration.map { String(format: "%.0f", $0 * 1000) } ?? ""
        let exit = exitStatus.map(String.init) ?? (failedToExecute || cancelled ? "exc" : "")
        let fields = [
            startedAt.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .current)), elapsed, processID.map(String.init) ?? "",
            isOnMainThread ? "UI" : "", exit, executable, Self.quoted(arguments), directory
        ]
        let error = cancelled ? ["cancelled"] : failedToExecute ? ["could not be started"] : []
        return ([fields.joined(separator: separator)] + callStack + error).joined(separator: "\n")
    }

    package var detail: String {
        let error = cancelled ? "cancelled" : failedToExecute ? "could not be started" : "not captured"
        let elapsed = duration.map { (Self.detailFormatter.string(from: NSNumber(value: $0 * 1000)) ?? "") + " ms" } ?? "still running"
        return [
            "File name:   " + executable,
            "Arguments:   " + Self.quoted(arguments),
            "Working dir: " + directory,
            "Process ID:  " + (processID.map(String.init) ?? "unknown"),
            "Started at:  " + startedAt.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .current)),
            "UI Thread?:  " + (isOnMainThread ? "True" : "False"),
            "Duration:    " + elapsed,
            "Exit code:   " + (exitStatus.map(String.init) ?? "unknown"),
            "Error:       " + error,
            "Call stack:  " + (callStack.isEmpty ? "not captured" : "\n" + callStack.joined(separator: "\n"))
        ].joined(separator: "\n")
    }

    private static func padded(_ text: String, _ width: Int) -> String {
        String(repeating: " ", count: max(0, width - text.count)) + text
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static let durationFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumIntegerDigits = 2
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let detailFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.usesGroupingSeparator = false
        formatter.minimumIntegerDigits = 1
        formatter.maximumFractionDigits = 3
        return formatter
    }()

    static func argumentsWithoutConfiguration(_ arguments: [String]) -> [String] {
        var skip = false
        return arguments.filter {
            if skip { skip = false; return false }
            if $0 == "-c" { skip = true; return false }
            return $0 != "--no-optional-locks"
        }
    }

    static func quoted(_ arguments: [String]) -> String {
        arguments.map { value in
            value.isEmpty || value.contains(where: { $0.isWhitespace || "'\"\\;$`".contains($0) })
                ? "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" : value
        }.joined(separator: " ")
    }
}

package final class CommandLog: @unchecked Sendable {
    package static let shared = CommandLog()
    private let lock = NSLock()
    private var entries: [CommandLogEntry] = []
    private var captureStacks = false
    private var outputDepth = 20
    private var outputRecords: [ProcessOutputRecord] = []
    private var pendingOutput: [UUID: Data] = [:]
    private var outputCommands: [UUID: CommandLogEntry] = [:]
    private var outputSecrets: [UUID: [String]] = [:]
    private var outputObservers: [UUID: @Sendable () -> Void] = [:]

    package func setOutputHistoryDepth(_ depth: Int) {
        lock.lock()
        outputDepth = max(0, depth)
        let previousCount = outputRecords.count
        if outputRecords.count > outputDepth { outputRecords.removeFirst(outputRecords.count - outputDepth) }
        let observers = previousCount == outputRecords.count ? [] : Array(outputObservers.values)
        lock.unlock()
        observers.forEach { $0() }
    }

    package func outputHistorySnapshot() -> [ProcessOutputRecord] {
        lock.lock(); defer { lock.unlock() }; return outputRecords
    }
    package func clearOutputHistory() {
        lock.lock(); outputRecords.removeAll(); let observers = Array(outputObservers.values); lock.unlock()
        observers.forEach { $0() }
    }
    package func observeOutputHistory(_ changed: @escaping @Sendable () -> Void) -> UUID {
        lock.lock(); defer { lock.unlock() }; let id = UUID(); outputObservers[id] = changed; return id
    }
    package func removeOutputHistoryObserver(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }; outputObservers[id] = nil
    }
    private static func removingTransientProgress(_ output: String) -> String {
        output
            .replacingOccurrences(of: "\u{1b}[K", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"[^\r\n]*\r"#, with: "", options: .regularExpression)
    }
    func appendOutput(_ id: UUID, event: GitOutputEvent) {
        lock.lock(); defer { lock.unlock() }
        guard pendingOutput[id] != nil else { return }
        pendingOutput[id]?.append(event.data)
    }
    package var capturesCallStacks: Bool {
        get { lock.lock(); defer { lock.unlock() }; return captureStacks }
        set { lock.lock(); defer { lock.unlock() }; captureStacks = newValue }
    }

    package init() {}

    package func snapshot() -> [CommandLogEntry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    package func clear() {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll()
    }

    package func start(_ command: GitCommand, directory: URL, recordsOutput: Bool = false, environment: [String: String] = [:]) -> UUID {
        startEntry(arguments: command.arguments, directory: directory, executable: "git", isGit: true,
            accessesRemote: command.accessesRemote, mayChangeRepository: command.changesRepositoryState,
            recordsOutput: recordsOutput, environment: environment)
    }

    package func startProcess(executable: URL, arguments: [String], directory: URL, environment: [String: String]) -> UUID {
        startEntry(arguments: arguments, directory: directory, executable: executable.path, isGit: false,
            accessesRemote: false, mayChangeRepository: false, recordsOutput: true, environment: environment)
    }

    private func startEntry(arguments: [String], directory: URL, executable: String, isGit: Bool,
                            accessesRemote: Bool, mayChangeRepository: Bool, recordsOutput: Bool, environment: [String: String]) -> UUID {
        var entry = CommandLogEntry(id: UUID(), startedAt: Date(),
                                    arguments: Self.redacted(arguments),
                                    directory: directory.path,
                                    accessesRemote: accessesRemote,
                                    mayChangeRepository: mayChangeRepository)
        entry.executable = executable
        entry.isGit = isGit
        if capturesCallStacks { entry.callStack = Thread.callStackSymbols }
        entry.isOnMainThread = Thread.isMainThread
        lock.lock(); defer { lock.unlock() }
        entries.append(entry)
        if recordsOutput && outputDepth > 0 {
            pendingOutput[entry.id] = Data()
            outputCommands[entry.id] = entry
            var secrets = zip(arguments, entry.arguments).filter { $0 != $1 }.flatMap { original, _ -> [String] in
                var values = [original]
                if let equal = original.firstIndex(of: "=") { values.append(String(original[original.index(after: equal)...])) }
                if let url = URLComponents(string: original), original.contains("://") {
                    if let password = url.password { values.append(password) }
                    values += (url.queryItems ?? []).compactMap(\.value)
                }
                return values
            }
            secrets += environment.filter { key, _ in
                ["TOKEN", "PASSWORD", "SECRET", "AUTHORIZATION"].contains { key.uppercased().contains($0) }
            }.map(\.value)
            outputSecrets[entry.id] = secrets.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        }
        if entries.count >= 500 { entries.removeFirst(entries.count - 499) }
        return entry.id
    }

    package func finish(_ id: UUID, result: GitCommandResult? = nil, cancelled: Bool = false, errorDescription: String? = nil) {
        lock.lock()
        guard var entry = entries.first(where: { $0.id == id }) ?? outputCommands[id] else { lock.unlock(); return }
        entry.duration = ProcessInfo.processInfo.systemUptime - entry.startedUptime
        entry.exitStatus = result?.exitStatus
        entry.cancelled = cancelled
        entry.failedToExecute = result == nil && !cancelled
        entry.stdoutBytes = result?.standardOutput.count ?? 0
        entry.stderrBytes = result?.standardError.count ?? 0
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index] = entry }
        var observers: [@Sendable () -> Void] = []
        if let captured = pendingOutput.removeValue(forKey: id) {
            outputCommands[id] = nil
            let bytes = captured.isEmpty ? (result?.standardOutput ?? Data()) + (result?.standardError ?? Data()) : captured
            var text = Self.redactedOutput(Self.removingTransientProgress(String(decoding: bytes, as: UTF8.self)))
            if cancelled { text += "\nAborted\n" }
            else if result == nil { text += "\n" + Self.redactedOutput(errorDescription ?? "Process could not be started") + "\n" }
            for secret in outputSecrets.removeValue(forKey: id) ?? [] { text = text.replacingOccurrences(of: secret, with: "<redacted>") }
            if outputDepth > 0 {
                outputRecords.append(.init(command: entry, finishedAt: Date(), output: text))
                if outputRecords.count > outputDepth { outputRecords.removeFirst(outputRecords.count - outputDepth) }
                observers = Array(outputObservers.values)
            }
        }
        lock.unlock()
        observers.forEach { $0() }
    }

    func processStarted(_ id: UUID?, executable: URL, pid: Int32? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard let id, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].executable = executable.path
        entries[index].processID = pid
        if outputCommands[id] != nil { outputCommands[id] = entries[index] }
    }

    package static func redacted(_ arguments: [String]) -> [String] {
        var hideNext = false
        var previous = ""
        let isConfig = arguments.contains("config")
        return arguments.map { argument in
            if hideNext {
                hideNext = false
                defer { previous = argument }
                return previous == "-c" && isPlainSetting(argument) ? argument : "<redacted>"
            }
            previous = argument
            if ["-c", "--config-env", "--password", "--token", "--access-token", "--header", "--extcmd", "--exec"].contains(argument) {
                hideNext = true
                return argument
            }
            if isConfig && argument != "config" && !argument.hasPrefix("-") { return "<redacted>" }
            let lower = argument.lowercased()
            if argument.hasPrefix("-c") && argument.count > 2 { return "-c<redacted>" }
            if lower.contains("password=") || lower.contains("token=") || lower.contains("authorization") || lower.contains("extraheader") || lower.hasPrefix("--extcmd=") || lower.hasPrefix("--exec=") {
                return "<redacted>"
            }
            if argument.contains("://") {
                guard var url = URLComponents(string: argument) else { return "<redacted URL>" }
                url.user = nil; url.password = nil
                if url.query != nil { url.query = "redacted" }
                url.fragment = nil
                return url.string ?? "<redacted URL>"
            }
            return argument
        }
    }

    private static func isPlainSetting(_ argument: String) -> Bool {
        let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, let section = parts[0].split(separator: ".").first?.lowercased() else { return false }
        return ["color", "core", "diff", "fetch", "log", "merge", "pull", "push", "rebase", "submodule", "worktree"].contains(section)
            && (["true", "false"].contains(parts[1]) || Int(parts[1]) != nil)
    }

    package static func redactedOutput(_ value: String) -> String {
        var text = value
        for (pattern, replacement) in [
            (#"(?i)\b(https?|ssh|git)://[^\s/@]+(?::[^\s/@]*)?@"#, "$1://<redacted>@"),
            (#"(?i)([?&](?:access_token|token|password|key|signature)=)[^\s&#]+"#, "$1<redacted>"),
            (#"(?im)(authorization\s*[:=]\s*)[^\r\n]+"#, "$1<redacted>"),
            (#"(?i)((?:password|access[_-]?token|token)\s*[=:]\s*)[^\s]+"#, "$1<redacted>")
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }
}

package struct CommandCacheEntry: Sendable, Equatable {
    package let key: String
    package let arguments: [String]
    package let directory: String
    package let output: Data
    package let error: Data
    package var outputEncoding: String.Encoding? = .utf8

    package var displayString: String {
        let visible = CommandLogEntry.argumentsWithoutConfiguration(arguments)
        let prefix = CommandLogEntry.quoted(arguments)
        let suffix = key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : ""
        return CommandLogEntry.quoted(visible) + suffix
    }

    package var details: String {
        let text = outputEncoding.flatMap { String(data: output, encoding: $0) }
            ?? (outputEncoding == nil ? FileContentDecoder.decodedText(output, requestedEncoding: .automatic)?.text : nil)
            ?? String(decoding: output, as: UTF8.self)
        return key + "\n-------------------------------------\n\n" + Self.printable(text)
            + "\n-------------------------------------\n\n" + Self.printable(String(decoding: error, as: UTF8.self))
    }

    package static func printable(_ value: String) -> String {
        value.replacingOccurrences(of: "\0", with: "\\0").replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n\n").replacingOccurrences(of: "\t", with: "»")
            .replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\u{1b}", with: "\\x1b")
    }
}

package final class CommandCache: @unchecked Sendable {
    package static let shared = CommandCache()
    package let capacity: Int
    private let lock = NSLock()
    private var entries: [CommandCacheEntry] = []
    private var recency: [String] = []

    package init(capacity: Int = 50) { precondition(capacity > 0); self.capacity = capacity }
    package func snapshot() -> [CommandCacheEntry] { lock.lock(); defer { lock.unlock() }; return entries }
    package func value(for key: String?) -> CommandCacheEntry? {
        guard let key, !key.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries.first(where: { $0.key == key }) else { return nil }
        recency.removeAll { $0 == key }; recency.insert(key, at: 0)
        return entry
    }
    package func add(_ entry: CommandCacheEntry?) {
        guard let entry, !entry.key.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if let index = entries.firstIndex(where: { $0.key == entry.key }) { entries[index] = entry }
        else if entries.count == capacity, let evicted = recency.last, let index = entries.firstIndex(where: { $0.key == evicted }) {
            entries[index] = entry
            recency.removeLast()
        } else { entries.append(entry) }
        recency.removeAll { $0 == entry.key }; recency.insert(entry.key, at: 0)
    }
    package func clear() { lock.lock(); entries.removeAll(); recency.removeAll(); lock.unlock() }
}

package extension GitCommandRunning {
    func runCached(_ command: GitCommand, in directory: URL, cache: CommandCache = .shared, outputEncoding: String.Encoding? = .utf8) async throws -> GitCommandResult {
        guard !command.arguments.isEmpty, !command.accessesRemote, !command.changesRepositoryState else { return try await run(command, in: directory) }
        let arguments = command.processArguments
        let encodingName = outputEncoding.map {
            (CFStringConvertEncodingToIANACharSetName(CFStringConvertNSStringEncodingToEncoding($0.rawValue)) as String?)?.lowercased() ?? String($0.rawValue)
        } ?? "automatic"
        let key = CommandLogEntry.quoted(arguments) + " #" + directory.standardizedFileURL.path + "::plain::" + encodingName + "::" + (command.decodesLogOutput ? "log-output" : "")
        if let entry = cache.value(for: key) {
            return GitCommandResult(arguments: command.arguments, standardOutput: entry.output, standardError: entry.error, exitStatus: 0)
        }
        try Task.checkCancellation()
        let result = try await run(command, in: directory)
        if result.succeeded {
            cache.add(CommandCacheEntry(key: key, arguments: arguments, directory: directory.path, output: result.standardOutput, error: result.standardError, outputEncoding: outputEncoding))
        }
        return result
    }
}
