import GitExtensionsCore
import Darwin
import Foundation

package struct GitCommand: Sendable, Equatable {
    package enum ExecutionClass: Sendable, Equatable {
        case local
        case remote
    }

    package let arguments: [String]
    package let accessesRemote: Bool
    package let changesRepositoryState: Bool
    package var decodesLogOutput = false

    package init(arguments: [String], accessesRemote: Bool, changesRepositoryState: Bool) {
        self.arguments = arguments
        self.accessesRemote = accessesRemote
        self.changesRepositoryState = changesRepositoryState
    }

    package func logMetadata() -> GitCommand {
        var command = self
        command.decodesLogOutput = true
        return command
    }

    package var executionClass: ExecutionClass { accessesRemote ? .remote : .local }

    package var processArguments: [String] { GitCommandConfiguration.default.apply(to: arguments) }
}

package struct GitCommandResult: Sendable {
    package let arguments: [String]
    package let standardOutput: Data
    package let standardError: Data
    package let exitStatus: Int32
    package let executionClass: GitCommand.ExecutionClass

    package init(
        arguments: [String],
        standardOutput: Data,
        standardError: Data,
        exitStatus: Int32,
        executionClass: GitCommand.ExecutionClass = .local
    ) {
        self.arguments = arguments
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.exitStatus = exitStatus
        self.executionClass = executionClass
    }

    package var succeeded: Bool { exitStatus == 0 }
    package var standardOutputString: String { String(decoding: standardOutput, as: UTF8.self) }
    package var standardErrorString: String { String(decoding: standardError, as: UTF8.self) }
}

package enum GitOutputStream: Sendable {
    case standardOutput
    case standardError
}

package struct GitOutputEvent: Sendable {
    package let stream: GitOutputStream
    package let data: Data

    package var text: String { String(decoding: data, as: UTF8.self) }
}

package typealias GitOutputHandler = @Sendable (GitOutputEvent) -> Void

package enum GitError: LocalizedError, Sendable {
    case executableUnavailable(String)
    case invalidRepository(String)
    case launchFailed(String)
    case commandFailed(arguments: [String], status: Int32, stderr: String)
    case malformedOutput(command: String, detail: String)
    case fileUnavailable(String)

    package var errorDescription: String? {
        switch self {
        case .executableUnavailable(let path):
            "Git executable is unavailable at \(path)."
        case .invalidRepository(let path):
            "The selected directory is not a Git repository: \(path)"
        case .launchFailed(let message):
            "Git could not be launched: \(message)"
        case .commandFailed(let arguments, let status, let stderr):
            "git \(arguments.joined(separator: " ")) failed (exit \(status)): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .malformedOutput(let command, let detail):
            "Git returned malformed output for \(command): \(detail)"
        case .fileUnavailable(let path):
            "The file is unavailable: \(path)"
        }
    }
}

package protocol GitCommandRunning: Sendable {
    func run(
        arguments: [String],
        in directory: URL,
        standardInput: Data?,
        environment: [String: String]
    ) async throws -> GitCommandResult

    func runStreaming(
        arguments: [String],
        in directory: URL,
        standardInput: Data?,
        environment: [String: String],
        output: @escaping GitOutputHandler
    ) async throws -> GitCommandResult
}

package enum GitLogOutputEncoding {
    package static let configPattern = "^i18n\\.(logoutputencoding|commitencoding)$"

    package static func resolve(fromGetRegexp output: String) -> String.Encoding {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            values[parts[0].lowercased()] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        guard let name = values["i18n.logoutputencoding"] ?? values["i18n.commitencoding"], !name.isEmpty else { return .utf8 }
        return encoding(named: name) ?? .utf8
    }

    package static func encoding(named name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name.lowercased() as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    package static func decode(_ data: Data, encoding: String.Encoding) -> String {
        guard encoding != .utf8, let text = String(data: data, encoding: encoding) else { return String(decoding: data, as: UTF8.self) }
        return text
    }

    package static func transcode(_ data: Data, from encoding: String.Encoding) -> Data {
        guard encoding != .utf8, let text = String(data: data, encoding: encoding) else { return data }
        return Data(text.utf8)
    }
}

package extension GitCommandRunning {
    func logOutputEncoding(in directory: URL) async -> String.Encoding {
        guard let result = try? await run(arguments: ["config", "--get-regexp", GitLogOutputEncoding.configPattern],
                                          in: directory, standardInput: nil, environment: [:]) else { return .utf8 }
        return GitLogOutputEncoding.resolve(fromGetRegexp: String(decoding: result.standardOutput, as: UTF8.self))
    }

    func run(
        _ command: GitCommand,
        in directory: URL,
        standardInput: Data? = nil,
        environment: [String: String] = [:]
    ) async throws -> GitCommandResult {
        if command.changesRepositoryState, let output = ProcessOutputHistory.presentedOutput.wrappedValue {
            return try await runStreaming(command, in: directory, standardInput: standardInput, environment: environment, output: output)
        }
        let logID = CommandLog.shared.start(command, directory: directory,
            recordsOutput: ProcessOutputHistory.recordsOutput && command.changesRepositoryState, environment: environment)
        do {
            let result = try await CommandLogContext.entryID.withValue(logID) { try await run(
                arguments: command.processArguments,
                in: directory,
                standardInput: standardInput,
                environment: environment
            ) }
            CommandLog.shared.finish(logID, result: result)
            let output = command.decodesLogOutput
                ? GitLogOutputEncoding.transcode(result.standardOutput, from: await logOutputEncoding(in: directory))
                : result.standardOutput
            return GitCommandResult(
                arguments: command.arguments,
                standardOutput: output,
                standardError: result.standardError,
                exitStatus: result.exitStatus,
                executionClass: command.executionClass
            )
        } catch {
            CommandLog.shared.finish(logID, cancelled: error is CancellationError, errorDescription: error.localizedDescription)
            throw error
        }
    }

    func runStreaming(
        _ command: GitCommand,
        in directory: URL,
        standardInput: Data? = nil,
        environment: [String: String] = [:],
        output: @escaping GitOutputHandler
    ) async throws -> GitCommandResult {
        let logID = CommandLog.shared.start(command, directory: directory, recordsOutput: ProcessOutputHistory.recordsOutput, environment: environment)
        if ProcessOutputHistory.presentsCommands.wrappedValue,
           var entry = CommandLog.shared.snapshot().first(where: { $0.id == logID }) {
            entry.executable = (self as? GitProcess)?.commandExecutablePath ?? entry.executable
            output(GitOutputEvent(stream: .standardOutput, data: Data((entry.commandLine + "\n").utf8)))
        }
        do {
            let result = try await CommandLogContext.entryID.withValue(logID) { try await runStreaming(
                arguments: command.processArguments,
                in: directory,
                standardInput: standardInput,
                environment: environment,
                output: { event in
                    CommandLog.shared.appendOutput(logID, event: event)
                    output(event)
                }
            ) }
            CommandLog.shared.finish(logID, result: result)
            return GitCommandResult(
                arguments: command.arguments,
                standardOutput: result.standardOutput,
                standardError: result.standardError,
                exitStatus: result.exitStatus,
                executionClass: command.executionClass
            )
        } catch {
            CommandLog.shared.finish(logID, cancelled: error is CancellationError, errorDescription: error.localizedDescription)
            throw error
        }
    }
    func runStreaming(
        arguments: [String],
        in directory: URL,
        standardInput: Data? = nil,
        environment: [String: String] = [:],
        output: @escaping GitOutputHandler
    ) async throws -> GitCommandResult {
        let result = try await run(
            arguments: arguments,
            in: directory,
            standardInput: standardInput,
            environment: environment
        )
        if !result.standardOutput.isEmpty {
            output(GitOutputEvent(stream: .standardOutput, data: result.standardOutput))
        }
        if !result.standardError.isEmpty {
            output(GitOutputEvent(stream: .standardError, data: result.standardError))
        }
        return result
    }
}

package final class GitProcess: GitCommandRunning, @unchecked Sendable {
    private let executableURL: URL
    fileprivate var commandExecutablePath: String { executableURL.path }
    private let executionQueue = DispatchQueue(label: "io.github.norgera.gitextensionsmac.git-process", qos: .userInitiated, attributes: .concurrent)
    private let ioQueue = DispatchQueue(label: "io.github.norgera.gitextensionsmac.git-process-io", qos: .userInitiated, attributes: .concurrent)

    package init(executableURL: URL = URL(fileURLWithPath: "/usr/bin/git")) {
        self.executableURL = executableURL
    }

    package func run(
        arguments: [String],
        in directory: URL,
        standardInput: Data? = nil,
        environment: [String: String] = [:]
    ) async throws -> GitCommandResult {
        try await run(arguments: arguments, in: directory, standardInput: standardInput, environment: environment, output: nil)
    }

    package func runStreaming(
        arguments: [String],
        in directory: URL,
        standardInput: Data? = nil,
        environment: [String: String] = [:],
        output: @escaping GitOutputHandler
    ) async throws -> GitCommandResult {
        try await run(arguments: arguments, in: directory, standardInput: standardInput, environment: environment, output: output)
    }

    package func startBackground(arguments: [String], in directory: URL,
                                 environment: [String: String] = [:]) async throws -> Int32 {
        let launch = BackgroundProcessLaunch()
        Task.detached { [self] in
            do {
                _ = try await run(arguments: arguments, in: directory, standardInput: nil,
                    environment: environment, output: nil, started: { launch.complete(.success($0)) })
            } catch { launch.complete(.failure(error)) }
        }
        return try await launch.wait()
    }

    private func run(
        arguments: [String],
        in directory: URL,
        standardInput: Data?,
        environment: [String: String],
        output: GitOutputHandler?,
        started: (@Sendable (Int32) -> Void)? = nil
    ) async throws -> GitCommandResult {
        CommandLog.shared.processStarted(CommandLogContext.entryID.wrappedValue, executable: executableURL)
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw GitError.executableUnavailable(executableURL.path)
        }

        let execution = GitProcessExecution(
            executableURL: executableURL,
            arguments: arguments,
            directory: directory,
            standardInput: standardInput,
            environmentOverrides: environment,
            executionQueue: executionQueue,
            ioQueue: ioQueue,
            logID: CommandLogContext.entryID.wrappedValue,
            outputHandler: output,
            interaction: started == nil ? GitInteractiveSession.current.wrappedValue : nil,
            started: started
        )

        return try await withTaskCancellationHandler {
            try await execution.result()
        } onCancel: {
            execution.cancel()
        }
    }
}

private final class BackgroundProcessLaunch: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Int32, Error>?
    private var continuation: CheckedContinuation<Int32, Error>?

    func complete(_ value: Result<Int32, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = value
        let pending = continuation; continuation = nil
        lock.unlock()
        pending?.resume(with: value)
    }

    func wait() async throws -> Int32 {
        try await withCheckedThrowingContinuation { pending in
            lock.lock()
            if let result { lock.unlock(); pending.resume(with: result) }
            else { continuation = pending; lock.unlock() }
        }
    }
}

package enum GitSshEnvironment {
    package static func apply(_ path: String) {
        if path.isEmpty { unsetenv("GIT_SSH") } else { setenv("GIT_SSH", path, 1) }
    }
}

enum GitProcessEnvironment {
    private static let packageManagerPaths = [
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/local/bin",
        "/usr/local/sbin",
        "/opt/local/bin",
        "/opt/local/sbin"
    ]

    static func executableSearchPaths(inherited: String? = ProcessInfo.processInfo.environment["PATH"]) -> [String] {
        let inheritedPaths = (inherited ?? "")
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
        return (packageManagerPaths + inheritedPaths).reduce(into: [String]()) { paths, path in
            guard !paths.contains(path) else { return }
            paths.append(path)
        }
    }

    static func make(overrides: [String: String], interaction: GitInteractiveSession? = nil) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executableSearchPaths(inherited: environment["PATH"]).joined(separator: ":")
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        interaction?.environment(inherited: environment).forEach { environment[$0.key] = $0.value }
        overrides.forEach { environment[$0.key] = $0.value }
        return environment
    }
}

private final class GitProcessExecution: @unchecked Sendable {
    private let started: (@Sendable (Int32) -> Void)?
    private let logID: UUID?
    private let executableURL: URL
    private let arguments: [String]
    private let directory: URL
    private let standardInput: Data?
    private let environmentOverrides: [String: String]
    private let executionQueue: DispatchQueue
    private let ioQueue: DispatchQueue
    private let outputHandler: GitOutputHandler?
    private let interaction: GitInteractiveSession?
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    init(
        executableURL: URL,
        arguments: [String],
        directory: URL,
        standardInput: Data?,
        environmentOverrides: [String: String],
        executionQueue: DispatchQueue,
        ioQueue: DispatchQueue,
        logID: UUID?,
        outputHandler: GitOutputHandler?,
        interaction: GitInteractiveSession? = nil,
        started: (@Sendable (Int32) -> Void)? = nil
    ) {
        self.interaction = interaction
        self.executableURL = executableURL
        self.arguments = arguments
        self.directory = directory
        self.standardInput = standardInput
        self.environmentOverrides = environmentOverrides
        self.executionQueue = executionQueue
        self.ioQueue = ioQueue
        self.logID = logID
        self.outputHandler = outputHandler
        self.started = started
    }

    func result() async throws -> GitCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            executionQueue.async { [self] in
                do {
                    continuation.resume(returning: try execute())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let runningProcess = process
        lock.unlock()

        if runningProcess?.isRunning == true {
            Self.terminateProcessTree(runningProcess!)
        }
    }

    private func execute() throws -> GitCommandResult {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = standardInput == nil && interaction == nil ? nil : Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if started != nil {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
        } else {
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = stdinPipe
        }

        process.environment = GitProcessEnvironment.make(overrides: environmentOverrides, interaction: interaction)

        lock.lock()
        if isCancelled {
            lock.unlock()
            throw CancellationError()
        }
        self.process = process
        lock.unlock()

        do {
            try process.run()
            started?(process.processIdentifier)
            CommandLog.shared.processStarted(logID, executable: executableURL, pid: process.processIdentifier)
        } catch {
            clearProcess()
            throw GitError.launchFailed(error.localizedDescription)
        }
        lock.lock()
        let cancelledImmediatelyAfterLaunch = isCancelled
        lock.unlock()
        if cancelledImmediatelyAfterLaunch, process.isRunning {
            Self.terminateProcessTree(process)
        }

        var interactiveInput: UUID?
        if standardInput == nil, let interaction, let stdinPipe {
            interactiveInput = interaction.attachInput(stdinPipe.fileHandleForWriting.fileDescriptor)
        }

        let outputGroup = DispatchGroup()
        let dataLock = NSLock()
        var stdout = Data()
        var stderr = Data()

        if let standardInput, let stdinPipe {
            outputGroup.enter()
            ioQueue.async {
                stdinPipe.fileHandleForWriting.write(standardInput)
                try? stdinPipe.fileHandleForWriting.close()
                outputGroup.leave()
            }
        }

        outputGroup.enter()
        ioQueue.async { [outputHandler] in
            let data = Self.read(
                from: stdoutPipe.fileHandleForReading,
                stream: .standardOutput,
                outputHandler: outputHandler
            )
            dataLock.lock()
            stdout = data
            dataLock.unlock()
            outputGroup.leave()
        }

        outputGroup.enter()
        ioQueue.async { [outputHandler] in
            let data = Self.read(
                from: stderrPipe.fileHandleForReading,
                stream: .standardError,
                outputHandler: outputHandler
            )
            dataLock.lock()
            stderr = data
            dataLock.unlock()
            outputGroup.leave()
        }

        process.waitUntilExit()
        if let interactiveInput, let interaction, let stdinPipe {
            interaction.detachInput(interactiveInput)
            try? stdinPipe.fileHandleForWriting.close()
        }
        outputGroup.wait()
        clearProcess()

        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        if cancelled {
            throw CancellationError()
        }

        return GitCommandResult(
            arguments: arguments,
            standardOutput: stdout,
            standardError: stderr,
            exitStatus: process.terminationStatus
        )
    }

    private func clearProcess() {
        lock.lock()
        process = nil
        lock.unlock()
    }

    private static func terminateProcessTree(_ process: Process) {
        let root = process.processIdentifier
        guard process.isRunning else { return }
        let ownsGroup = getpgid(root) == root
        var signalled = Set<pid_t>()
        let members = descendantProcessIDs(of: root).reversed() + (ownsGroup ? processIDs("proc_listpgrppids", root) : []) + [root]
        for member in members where signalled.insert(member).inserted { _ = Darwin.kill(member, SIGTERM) }
        guard ownsGroup else { return }
        DispatchQueue.global(qos: .userInitiated).async { [signalled] in
            var signalled = signalled
            for _ in 0..<400 {
                let late = processIDs("proc_listpgrppids", root)
                if late.isEmpty { return }
                for member in late where signalled.insert(member).inserted { _ = Darwin.kill(member, SIGTERM) }
                usleep(5_000)
            }
        }
    }

    private static func descendantProcessIDs(of root: pid_t) -> [pid_t] {
        var descendants: [pid_t] = []
        var pending = [root]
        var visited = Set<pid_t>([root])
        while let parent = pending.popLast() {
            for child in processIDs("proc_listchildpids", parent) where visited.insert(child).inserted {
                descendants.append(child)
                pending.append(child)
            }
        }
        return descendants
    }

    private static func processIDs(_ listing: String, _ id: pid_t) -> [pid_t] {
        typealias ListProcesses = @convention(c) (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32
        guard let library = dlopen("/usr/lib/libproc.dylib", RTLD_LAZY) else { return [] }
        defer { dlclose(library) }
        guard let symbol = dlsym(library, listing) else { return [] }
        let list = unsafeBitCast(symbol, to: ListProcesses.self)
        var ids = [pid_t](repeating: 0, count: 4096)
        let returned = ids.withUnsafeMutableBytes { list(id, $0.baseAddress, Int32($0.count)) }
        guard returned > 0 else { return [] }
        return ids.prefix(min(Int(returned), ids.count)).filter { $0 > 0 }
    }

    private static func read(
        from handle: FileHandle,
        stream: GitOutputStream,
        outputHandler: GitOutputHandler?
    ) -> Data {
        var collected = Data()
        while true {
            let chunk = handle.availableData
            guard !chunk.isEmpty else { break }
            collected.append(chunk)
            outputHandler?(GitOutputEvent(stream: stream, data: chunk))
        }
        return collected
    }
}
