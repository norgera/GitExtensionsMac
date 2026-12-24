import AppKit
import Dispatch
import Foundation
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

@Suite(.tags(.unit))
struct UnitTests {}

@Suite(.gitConcurrency, .tags(.git))
struct GitIntegrationTests {}

@Suite(.serialized, .appEnvironment, .tags(.ui))
struct UIIntegrationTests {}

extension Testing.Tag {
    @Tag static var unit: Self
    @Tag static var git: Self
    @Tag static var ui: Self
}

actor IntegrationTestSlots {
    static let shared = IntegrationTestSlots()
    static let capacity = max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
    private var available = capacity
    private var waiters: [(slots: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func acquire(_ slots: Int) async {
        if waiters.isEmpty && available >= slots {
            available -= slots
        } else {
            await withCheckedContinuation { waiters.append((slots, $0)) }
        }
    }

    func release(_ slots: Int) {
        available += slots
        while let first = waiters.first, first.slots <= available {
            available -= first.slots
            waiters.removeFirst().continuation.resume()
        }
    }
}

struct GitConcurrencyTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard !test.isSuite else {
            try await function()
            return
        }
        await IntegrationTestSlots.shared.acquire(1)
        TestGitEnvironment.install()
        do { try await function() } catch {
            await IntegrationTestSlots.shared.release(1)
            throw error
        }
        await IntegrationTestSlots.shared.release(1)
    }
}

struct AppEnvironmentTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard !test.isSuite else {
            try await function()
            return
        }
        await IntegrationTestSlots.shared.acquire(IntegrationTestSlots.capacity)
        await TestEnvironment.prepare()
        await TestEnvironment.startCase()
        do { try await function() } catch {
            await TestEnvironment.finishCase()
            await IntegrationTestSlots.shared.release(IntegrationTestSlots.capacity)
            throw error
        }
        await TestEnvironment.finishCase()
        await IntegrationTestSlots.shared.release(IntegrationTestSlots.capacity)
    }
}

extension Trait where Self == AppEnvironmentTrait {
    static var appEnvironment: AppEnvironmentTrait { AppEnvironmentTrait() }
}

extension Trait where Self == GitConcurrencyTrait {
    static var gitConcurrency: GitConcurrencyTrait { GitConcurrencyTrait() }
}

private final class TestBundleMarker: NSObject {}

enum TestResources {
    static let root = Bundle(for: TestBundleMarker.self).resourceURL!
    static let fixtures = root.appendingPathComponent("Fixtures", isDirectory: true)
    static let themes = root.appendingPathComponent("Themes", isDirectory: true)
    static let images = root.appendingPathComponent("Resources", isDirectory: true)
}

@MainActor
enum TestEnvironment {
    private static var isPrepared = false
    private static let lifecycle = TestApplicationDelegate()
    private static var activity: NSObjectProtocol?

    static func prepare() {
        guard !isPrepared else { return }
        isPrepared = true
        TestGitEnvironment.install()
        IsolatedTestServices.install()
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "AppKit integration tests")
        let application = NSApplication.shared
        let showsWindows = ProcessInfo.processInfo.environment["GITEXTENSIONS_TEST_SHOW_WINDOWS"] == "1"
        application.setActivationPolicy(showsWindows ? .accessory : .prohibited)
        application.delegate = lifecycle
        if !showsWindows {
            HiddenTestWindows.install()
            BackgroundTestApplication.install()
        }
        AvatarService.shared.store = AvatarImageStore(transport: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        })
    }

    static func startCase() {
        var preferences = AppSettingsStore.shared.pullPreferences
        guard !preferences.closeProcessOnSuccess else { return }
        preferences.closeProcessOnSuccess = true
        AppSettingsStore.shared.savePullPreferences(preferences)
    }

    static func finishCase() {
        autoreleasepool {
            for window in NSApplication.shared.windows {
                if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
                window.close()
            }
            CommandCache.shared.clear()
            CommandLog.shared.clear()
        }
    }
}

enum HiddenTestWindows {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let selector = #selector(NSWindow.order(_:relativeTo:))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Order = @convention(c) (NSWindow, Selector, NSWindow.OrderingMode, Int) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Order.self)
        let replacement: @convention(block) (NSWindow, NSWindow.OrderingMode, Int) -> Void = { window, mode, other in
            if mode != .out {
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.hasShadow = false
            }
            original(window, selector, mode, other)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}

enum TestGitEnvironment {
    private static let installed: Void = {
        let templates = FileManager.default.temporaryDirectory.appendingPathComponent("GitExtensionsMacTests-templates")
        for directory in ["hooks", "info"] {
            try? FileManager.default.createDirectory(at: templates.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        setenv("GIT_TEMPLATE_DIR", templates.path, 1)
        let configuration = templates.appendingPathComponent("gitconfig-\(ProcessInfo.processInfo.environment["GITEXTENSIONS_TEST_SHARD"] ?? "default")")
        let contents = "[maintenance]\n\tauto = false\n[gc]\n\tauto = 0\n[core]\n\tfsync = none\n"
        if getenv("GIT_CONFIG_GLOBAL").map({ String(cString: $0) }) == "/dev/null",
            (try? contents.write(to: configuration, atomically: true, encoding: .utf8)) != nil
        {
            setenv("GIT_CONFIG_GLOBAL", configuration.path, 1)
        }
        bypassShim()
    }()

    private static let executable: URL? = {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "git"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }()

    private static func bypassShim() {
        let selector = NSSelectorFromString("setExecutableURL:")
        guard let git = executable, let method = class_getInstanceMethod(type(of: Process()), selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, NSURL?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        let replacement: @convention(block) (AnyObject, NSURL?) -> Void = { process, url in
            original(process, selector, url?.path == "/usr/bin/git" ? git as NSURL : url)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    static func install() { _ = installed }
}

enum IsolatedTestServices {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let shard = ProcessInfo.processInfo.environment["GITEXTENSIONS_TEST_SHARD"] ?? "default"
        let suite = "GitExtensionsMacTests.\(shard)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in defaults }
        replace(UserDefaults.self, "standardUserDefaults", with: standard)
        let pasteboard = NSPasteboard.withUniqueName()
        let general: @convention(block) (AnyObject) -> NSPasteboard = { _ in pasteboard }
        replace(NSPasteboard.self, "generalPasteboard", with: general)
    }

    private static func replace(_ type: AnyClass, _ selector: String, with block: Any) {
        guard let method = class_getClassMethod(type, NSSelectorFromString(selector)) else { return }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

enum BackgroundTestApplication {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let ignoringOthers: @convention(block) (NSApplication, Bool) -> Void = { _, _ in }
        replace(NSApplication.self, "activateIgnoringOtherApps:", with: ignoringOthers)
        let cooperative: @convention(block) (NSApplication) -> Void = { _ in }
        replace(NSApplication.self, "activate", with: cooperative)
        let withOptions: @convention(block) (NSRunningApplication, UInt) -> Bool = { _, _ in false }
        replace(NSRunningApplication.self, "activateWithOptions:", with: withOptions)
    }

    private static func replace(_ type: AnyClass, _ selector: String, with block: Any) {
        guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)) else { return }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

private final class TestApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateCancel }
}

final class FixtureProcess: @unchecked Sendable {
    private let process = Process()
    private let completed = DispatchSemaphore(value: 0)

    init() {
        let completed = completed
        process.terminationHandler = { _ in completed.signal() }
    }

    var executableURL: URL? {
        get { process.executableURL }
        set { process.executableURL = newValue }
    }
    var arguments: [String]? {
        get { process.arguments }
        set { process.arguments = newValue }
    }
    var currentDirectoryURL: URL? {
        get { process.currentDirectoryURL }
        set { process.currentDirectoryURL = newValue }
    }
    var environment: [String: String]? {
        get { process.environment }
        set { process.environment = newValue }
    }
    var standardInput: Any? {
        get { process.standardInput }
        set { process.standardInput = newValue }
    }
    var standardOutput: Any? {
        get { process.standardOutput }
        set { process.standardOutput = newValue }
    }
    var standardError: Any? {
        get { process.standardError }
        set { process.standardError = newValue }
    }
    var terminationStatus: Int32 { process.terminationStatus }
    var isRunning: Bool { process.isRunning }

    func run() throws { try process.run() }
    func waitUntilExit() {
        completed.wait()
        completed.signal()
    }
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func testObjectID(_ label: String) -> ObjectID {
    var words: [UInt32] = [2_166_136_261, 2_166_136_263, 2_166_136_269, 2_166_136_283, 2_166_136_301]
    for byte in label.utf8 {
        for index in words.indices {
            words[index] ^= UInt32(byte) &+ UInt32(index)
            words[index] &*= 16_777_619
        }
    }
    return try! ObjectID.parse(words.map { String(format: "%08x", $0) }.joined())
}

func testRevisionID(_ label: String) -> RevisionID { .object(testObjectID(label)) }

@MainActor
func waitUntil(
    _ message: @autoclosure () -> String, timeout: Duration = .seconds(60), sourceLocation: SourceLocation = #_sourceLocation, _ condition: () throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while try !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record(Comment(rawValue: "timed out waiting for \(message())"), sourceLocation: sourceLocation)
            throw TestFailure(description: "timed out waiting for \(message())")
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}
