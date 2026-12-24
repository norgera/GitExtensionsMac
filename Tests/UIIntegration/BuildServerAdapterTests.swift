import AppKit
import Foundation
import Testing

@testable import GitCommands
@testable import GitExtensionsCore
@testable import GitUI

extension UIIntegrationTests {
    @Suite("Build server adapter")
    enum BuildServerAdapterTests {
        actor Fixture {
            struct Response: Sendable {
                var status = 200
                var body: String
                var headers: [String: String] = [:]
            }
            var requests: [URLRequest] = []
            var handler: @Sendable (URLRequest, Int) -> Response
            init(_ handler: @escaping @Sendable (URLRequest, Int) -> Response) { self.handler = handler }
            func send(_ request: URLRequest) -> (Data, HTTPURLResponse) {
                requests.append(request)
                let result = handler(request, requests.count)
                return (Data(result.body.utf8), HTTPURLResponse(url: request.url!, statusCode: result.status, httpVersion: nil, headerFields: result.headers)!)
            }
        }
        static let sha = String(repeating: "a", count: 40)
        static let sha2 = String(repeating: "b", count: 40)
        @Test("Scenarios") static func run() async throws {
            try configuration()
            for (name, test) in [
                ("Gitlab", gitLab), ("AppVeyor", appVeyor), ("Jenkins", jenkins), ("TeamCity", teamCity), ("Credentials", credentialsAndErrors),
            ] {
                do { try await test() } catch {
                    throw NSError(domain: "CI adapter tests", code: 1, userInfo: [NSLocalizedDescriptionKey: name + ": " + error.localizedDescription])
                }
            }
            try await settingsAndUI()
        }
        static func configuration() throws {
            #expect(
                BuildServerType.allCases.map(\.rawValue) == [
                    "GitHub Actions", "Jenkins", "TeamCity", "Gitlab", "Azure DevOps and Team Foundation Server (since TFS2015)", "AppVeyor",
                ])
            #expect(CIConfiguration.serverURL("jenkins", jenkins: true)?.absoluteString == "http://jenkins:8080/")
            #expect(CIConfiguration.serverURL("https://host/context")?.absoluteString == "https://host/context/")
            #expect(CIConfiguration.serverURL("https://u:secret@host") == nil)
            #expect(CIConfiguration.gitLabRemote("git@self-hosted.test:owner/repo.git")?.instance == "https://self-hosted.test")
            #expect(CIConfiguration.gitLabRemote("https://host/group/nested/repo.git")?.namespace == "group/nested")
            #expect(CIConfiguration.gitLabRemote("https://host/group/nested/repo.git")?.repository == "repo")
            #expect(CIConfiguration.gitLabRemote("local/path") == nil)
            let url = CIConfiguration.teamCityBuildURL("https://tc:8443/viewLog.html?buildId=3&buildTypeId=Build%20A")
            #expect(url?.server.absoluteString == "https://tc:8443" && url?.buildType == "Build A")
            #expect(CIConfiguration.teamCityBuildURL("https://tc/viewLog.html?buildId=3") == nil)
            #expect(!CIConfiguration.regexValid("["))
            let credentials = BuildServerCredentials(kind: .usernameAndPassword, username: "λ", password: "not-real")
            #expect(credentials.authorization == "Basic " + Data("λ:not-real".utf8).base64EncodedString())
            #expect(try JSONDecoder().decode(BuildServerCredentials.self, from: JSONEncoder().encode(credentials)) == credentials)
            #expect(BuildServerCredentials().authorization == nil)
            #expect(BuildServerCredentials(kind: .bearerToken, bearerToken: "fixture").authorization == "Bearer fixture")
        }
        static func pipeline(_ id: Int, _ object: String, status: String, updated: String = "2026-01-02T00:02:00Z") -> String {
            #"{"id":\#(id),"sha":"\#(object)","status":"\#(status)","created_at":"2026-01-02T00:00:00Z","updated_at":"\#(updated)","web_url":"https://gitlab.test/pipelines/\#(id)"}"#
        }
        static func gitLab() async throws {
            let fixture = Fixture { request, _ in
                let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "page" }!.value!
                return .init(
                    body: page == "1" ? "[" + pipeline(2, sha, status: "success") + "]" : "[" + pipeline(1, sha2, status: "running") + "]",
                    headers: ["X-Total-Pages": "2"])
            }
            let adapter = GitLabBuildAdapter(instanceURL: "https://gitlab.test", projectID: 42, token: "fixture", transport: { await fixture.send($0) })!
            let since = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
            let builds = try await adapter.finishedBuilds(since: since)
            #expect(builds.map(\.status) == [.success, .inProgress] && builds.map(\.id) == ["2", "1"])
            #expect(builds[0].revisions == [.object(try ObjectID(parsing: sha))] && builds[0].duration == 1_200_000_000)
            #expect(builds[0].startDate == .distantPast && !builds[0].showInBuildReportTab)
            #expect(try await adapter.runningBuilds().isEmpty)
            let requests = await fixture.requests
            #expect(requests.count == 4 && requests.allSatisfy { $0.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "fixture" })
            #expect(requests[0].url!.absoluteString.contains("scope=finished") && requests[0].url!.absoluteString.contains("per_page=100"))
            #expect(
                URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "updated_after" }!.value
                    == "2026-01-01 00:00:00Z")
            let limited = GitLabBuildAdapter(instanceURL: "https://gitlab.test", projectID: 42, pagesLimit: 1, transport: { await fixture.send($0) })!
            #expect(try await limited.finishedBuilds(since: nil).count == 1)
            let nextOnly = Fixture { request, _ in
                let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "page" }!.value!
                return .init(
                    body: "[" + pipeline(Int(page)!, page == "1" ? sha : sha2, status: page == "1" ? "canceled" : "pending") + "]",
                    headers: ["X-Next-Page": page == "1" ? "2" : ""])
            }
            let next = GitLabBuildAdapter(instanceURL: "https://gitlab.test", projectID: 1, transport: { await nextOnly.send($0) })!
            #expect(try await next.runningBuilds().map(\.status) == [.stopped, .unknown])
            let project = Fixture { _, _ in .init(body: #"{"id":42}"#) }
            #expect(
                try await GitLabBuildAdapter.projectID(
                    instanceURL: "https://gitlab.test", namespace: "group/sub", repository: "repo", token: "fixture", transport: { await project.send($0) })
                    == 42)
            #expect(await project.requests.first?.url?.absoluteString == "https://gitlab.test/api/v4/projects/group%2Fsub%2Frepo")
        }
        static func appHistory(status: String = "success") -> String {
            #"{"project":{"repositoryName":"owner/repo","repositoryType":"github"},"builds":[{"version":"2","buildId":12,"commitId":"\#(sha2)","pullRequestHeadCommitId":"\#(sha)","pullRequestId":7,"pullRequestName":"Fix","status":"\#(status)","started":"2026-01-02T00:00:00Z","updated":"2026-01-02T00:02:00Z"},{"version":"1","commitId":"\#(sha)","status":"failed","started":"2026-01-01T00:00:00Z"}]}"#
        }
        static func appVeyor() async throws {
            let fixture = Fixture { request, _ in
                switch request.url!.path {
                case "/api/account/account/projects": return .init(body: #"[{"slug":"repo"}]"#)
                case "/api/projects/account/repo/history": return .init(body: appHistory())
                case "/api/projects/account/repo/build/2":
                    return .init(
                        body:
                            #"{"build":{"started":"2026-01-02T00:00:00Z","updated":"2026-01-02T00:02:00Z","jobs":[{"status":"success","testsCount":8,"failedTestsCount":1,"passedTestsCount":6}]}}"#
                    )
                default: return .init(status: 404, body: "")
                }
            }
            let adapter = AppVeyorBuildAdapter(account: "account", projects: "", token: "v2.fixture", loadTests: true, transport: { await fixture.send($0) })
            #expect(try await adapter.finishedBuilds(since: nil).isEmpty)
            let result = try await adapter.runningBuilds()
            #expect(result.count == 1 && result[0].id == "2" && result[0].status == .success && result[0].duration == 120_000)
            #expect(result[0].revisions == [.object(try ObjectID(parsing: sha))] && result[0].showInBuildReportTab)
            #expect(result[0].description!.contains("8 tests ( 1 failed, 2 skipped )") && result[0].tooltip!.contains("PR#7: Fix"))
            #expect(result[0].pullRequestURL?.absoluteString == "https://github.com/owner/repo/pull/7")
            #expect(try await adapter.runningBuilds().isEmpty)
            let requests = await fixture.requests
            #expect(requests.count == 3 && requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer v2.fixture" })
            let excluded = AppVeyorBuildAdapter(account: "account", projects: "repo", transport: { await fixture.send($0) }, isCommitVisible: { _ in false })
            #expect(try await excluded.runningBuilds().isEmpty)
            let running = Fixture { request, count in
                if request.url!.path.hasSuffix("history") { return .init(body: appHistory(status: "running")) }
                return .init(
                    body:
                        #"{"build":{"started":"2026-01-02T00:00:00Z","updated":"2026-01-02T00:02:00Z","jobs":[{"status":"\#(count <= 2 ? "running" : "failed")","testsCount":0}]}}"#
                )
            }
            let active = AppVeyorBuildAdapter(account: "account", projects: "repo", transport: { await running.send($0) })
            #expect(try await active.runningBuilds().first?.status == .inProgress)
            #expect(try await active.runningBuilds().first?.status == .failure)
            #expect(try await active.runningBuilds().isEmpty)
            let versionChanged = Fixture { request, _ in
                if request.url!.path.hasSuffix("history") {
                    return .init(
                        body: request.url!.query?.contains("startBuildId") == true
                            ? #"{"builds":[{"version":"renamed"}]}"# : appHistory(status: "running"))
                }
                if request.url!.path.hasSuffix("/2") { return .init(status: 404, body: "") }
                return .init(
                    body: #"{"build":{"started":"2026-01-02T00:00:00Z","updated":"2026-01-02T00:02:00Z","jobs":[{"status":"cancelled","testsCount":0}]}}"#)
            }
            let renamed = AppVeyorBuildAdapter(account: "account", projects: "repo", transport: { await versionChanged.send($0) })
            let updated = try await renamed.runningBuilds()
            #expect(updated.first?.id == "renamed" && updated.first?.url?.absoluteString.hasSuffix("/renamed") == true && updated.first?.status == .stopped)
            let nullHead = Fixture { _, _ in
                .init(
                    body:
                        #"{"builds":[{"commitId":"\#(sha)","pullRequestHeadCommitId":null,"version":"1","status":"success","started":null,"created":"2026-01-02T00:00:00Z","updated":"2026-01-02T00:02:00Z"}]}"#
                )
            }
            let regular = AppVeyorBuildAdapter(account: "account", projects: "repo", transport: { await nullHead.send($0) })
            #expect(try await regular.runningBuilds().first?.duration == 120_000)
        }
        static func jenkinsBuild(_ id: Int = 7, status: String = "SUCCESS", running: Bool = false, branch: String = "origin/main") -> String {
            #"{"number":\#(id),"result":"\#(status)","timestamp":1767312000000,"url":"https://jenkins.test/job/project/\#(id)/","building":\#(running),"duration":120000,"actions":[{"lastBuiltRevision":{"SHA1":"\#(sha)","branch":[{"name":"\#(branch)"}]}},{"totalCount":8,"failCount":1,"skipCount":2}]}"#
        }
        static func jenkins() async throws {
            let fixture = Fixture { request, _ in
                let tree = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "tree" }!.value!
                if tree == "lastBuild[timestamp]" { return .init(body: #"{"lastBuild":{"timestamp":1767312000000}}"#) }
                return .init(body: #"{"lastBuild":{"timestamp":1767312000000},"builds":[\#(jenkinsBuild())]}"#)
            }
            let adapter = JenkinsBuildAdapter(
                server: "https://jenkins.test", projects: "project", credentials: .init(kind: .usernameAndPassword, username: "user", password: "fixture"),
                transport: { await fixture.send($0) })!
            #expect(try await adapter.finishedBuilds(since: nil).isEmpty)
            let result = try await adapter.runningBuilds()
            #expect(result.count == 1 && result[0].status == .success && result[0].duration == 120_000)
            #expect(try result[0].description == "#7 02:00 8 tests (1 failed, 2 skipped) Success" && result[0].revisions == [.object(ObjectID(parsing: sha))])
            #expect(try await adapter.runningBuilds().isEmpty)
            let requests = await fixture.requests
            #expect(requests.count == 2 && requests[0].value(forHTTPHeaderField: "Authorization") == "Basic " + Data("user:fixture".utf8).base64EncodedString())
            let branches = Fixture { _, _ in
                .init(
                    body:
                        #"{"jobs":[{"lastBuild":{"timestamp":1767312000000},"builds":[\#(jenkinsBuild(status: "ABORTED")),\#(jenkinsBuild(6,status: "UNSTABLE")),\#(jenkinsBuild(5,status: "FAILURE"))]}]}"#
                )
            }
            let multi = JenkinsBuildAdapter(
                server: "https://jenkins.test", projects: "pipeline?m", credentials: .init(), transport: { await branches.send($0) })!
            #expect(try await multi.runningBuilds().map(\.status) == [.stopped, .unstable])
            let query = URLComponents(string: "https://host/" + JenkinsBuildAdapter.queryPath(project: "pipeline?m", full: true))!
            #expect(query.queryItems!.first { $0.name == "depth" }!.value == "2" && query.queryItems!.last!.value!.hasPrefix("jobs["))
            let ignored = JenkinsBuildAdapter(
                server: "https://jenkins.test", projects: "project", ignoreBranch: "origin/main", credentials: .init(), transport: { await fixture.send($0) })!
            #expect(try await ignored.runningBuilds().isEmpty)
            #expect(JenkinsBuildAdapter(server: "host", projects: "p", ignoreBranch: "[") == nil)
        }
        static func teamCity() async throws {
            let fixture = Fixture { request, _ in
                switch request.url!.path {
                case "/guestAuth/app/rest/projects":
                    return .init(
                        body:
                            #"<projects><project id="root" name="Root"/><project id="P" name="Project" parentProjectId="root"/><project id="old" name="Old" archived="true"/></projects>"#
                    )
                case "/guestAuth/app/rest/projects/P":
                    return .init(
                        body:
                            #"<project><buildTypes><buildType id="B" name="Build" projectId="P"/><buildType id="Skip" name="Skip" projectId="P"/></buildTypes></project>"#
                    )
                case "/guestAuth/app/rest/buildTypes/id:B": return .init(body: #"<buildType id="B" name="Build" projectId="P"/>"#)
                case "/guestAuth/app/rest/buildTypes/id:B/builds": return .init(body: #"<builds><build id="2"/><build id="3"/></builds>"#)
                default:
                    return .init(
                        body:
                            #"<build id="\#(request.url!.path.hasSuffix("3") ? "3" : "2")" status="SUCCESS" running="true" webUrl="https://tc.test/viewLog.html?buildId=3"><startDate>20260102T030405+0230</startDate><statusText>Success</statusText><running-info currentStageText="Testing"/><revisions><revision version="\#(sha)"/><revision version="\#(sha2)"/></revisions></build>"#
                    )
                }
            }
            let adapter = TeamCityBuildAdapter(
                server: "https://tc.test", projects: "P", buildFilter: "^B$", logAsGuest: true, transport: { await fixture.send($0) })!
            #expect(try await adapter.availableProjects().count == 2)
            #expect(try await adapter.projectBuilds("P").map(\.id) == ["B", "Skip"])
            #expect(try await adapter.buildType("B").projectID == "P")
            let date = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
            let builds = try await adapter.finishedBuilds(since: date)
            #expect(builds.map(\.id) == ["3", "2"] && builds[0].status == .success && builds[0].description == "Testing")
            #expect(builds[0].revisions == [.object(try ObjectID(parsing: sha)), .object(try ObjectID(parsing: sha2))])
            #expect(builds[0].startDate == ISO8601DateFormatter().date(from: "2026-01-02T05:34:05Z") && builds[0].url!.absoluteString.hasSuffix("&guest=1"))
            let requests = await fixture.requests
            #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept") == "application/xml" })
            let locator = URLComponents(url: requests.first { $0.url!.path.hasSuffix("builds") }!.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!
                .value!
            #expect(locator == "branch:(default:any),sinceDate:20260101T000000-0000,running:False")
            let _ = try await adapter.runningBuilds()
            let after = await fixture.requests
            #expect(after.filter { $0.url!.path == "/guestAuth/app/rest/projects/P" }.count == 2)
            #expect(TeamCityBuildAdapter(server: "host", projects: "P", buildFilter: "[") == nil)
            actor BatchFixture {
                var active = 0
                var maximum = 0
                var completed = 0
                func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                    let path = request.url!.path
                    let body: String
                    if path.contains("projects/") {
                        body = "<project><buildTypes><buildType id=\"B\"/></buildTypes></project>"
                    } else if path.hasSuffix("builds") {
                        body = "<builds>" + (1...17).map { "<build id=\"\($0)\"/>" }.joined() + "</builds>"
                    } else {
                        active += 1
                        maximum = max(maximum, active)
                        defer { active -= 1 }
                        try await Task.sleep(for: .milliseconds(20))
                        completed += 1
                        let id = path.split(separator: ":").last!
                        body = "<build id=\"\(id)\" status=\"SUCCESS\"><revisions><revision version=\"\(BuildServerAdapterTests.sha)\"/></revisions></build>"
                    }
                    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
            }
            let batches = BatchFixture()
            let batched = TeamCityBuildAdapter(server: "https://tc.test", projects: "P", transport: { try await batches.send($0) })!
            #expect(try await batched.runningBuilds().map(\.id) == (1...17).reversed().map(String.init))
            let maximum = await batches.maximum
            let completed = await batches.completed
            #expect(maximum == 8 && completed == 17)
        }
        static func credentialsAndErrors() async throws {
            let fixture = Fixture { request, _ in
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" { return .init(body: "<projects/>") }
                return .init(body: "<html>login</html>", headers: ["Content-Type": "text/html"])
            }
            let adapter = TeamCityBuildAdapter(
                server: "https://tc.test", projects: "", credentialProvider: { _, _ in .init(kind: .bearerToken, bearerToken: "fixture") },
                transport: { await fixture.send($0) })!
            #expect(try await adapter.availableProjects().isEmpty)
            let requests = await fixture.requests
            #expect(requests.map { $0.url!.path } == ["/guestAuth/app/rest/projects", "/app/rest/projects"])
            let canceled = TeamCityBuildAdapter(
                server: "https://tc.test", projects: "", credentialProvider: { _, _ in nil }, transport: { await fixture.send($0) })!
            do {
                _ = try await canceled.availableProjects()
                Issue.record("guest rejection")
            } catch BuildServerError.unauthorized {}
            let basic = Fixture { request, _ in
                if request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true { return .init(body: "<projects/>") }
                return .init(status: 401, body: "")
            }
            let basicAdapter = TeamCityBuildAdapter(
                server: "https://tc.test", projects: "", credentialProvider: { _, _ in .init(kind: .usernameAndPassword, username: "u", password: "fixture") },
                transport: { await basic.send($0) })!
            #expect(try await basicAdapter.availableProjects().isEmpty)
            #expect(await basic.requests.last?.url?.path == "/httpAuth/app/rest/projects")
            let jenkinAuth = Fixture { request, _ in
                if request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true {
                    return .init(body: #"{"lastBuild":{"timestamp":1767312000000},"builds":[\#(jenkinsBuild())]}"#)
                }
                return .init(status: 403, body: "")
            }
            actor Credentials {
                var calls: [Bool] = []
                func request(_ useStored: Bool) -> BuildServerCredentials {
                    calls.append(useStored)
                    return useStored ? .init() : .init(kind: .usernameAndPassword, username: "u", password: "fixture")
                }
            }
            let credentials = Credentials()
            let jenkins = JenkinsBuildAdapter(
                server: "https://j.test", projects: "p", credentialProvider: { _, stored in await credentials.request(stored) },
                transport: { await jenkinAuth.send($0) })!
            #expect(try await jenkins.runningBuilds().first?.status == .success)
            #expect(await credentials.calls == [true, false])
            let missing = Fixture { _, _ in .init(status: 404, body: "") }
            let missingJenkins = JenkinsBuildAdapter(server: "https://j.test", projects: "gone", credentials: .init(), transport: { await missing.send($0) })!
            #expect(try await missingJenkins.runningBuilds().isEmpty)
            for status in [401, 403, 404, 500] {
                let failed = Fixture { _, _ in .init(status: status, body: "{}") }
                let gitlab = GitLabBuildAdapter(instanceURL: "https://gl.test", projectID: 1, transport: { await failed.send($0) })!
                do {
                    _ = try await gitlab.runningBuilds()
                    Issue.record("HTTP \(status)")
                } catch is BuildServerError {}
            }
            let malformed = Fixture { _, _ in .init(body: "not json") }
            let invalid = GitLabBuildAdapter(instanceURL: "https://gl.test", projectID: 1, transport: { await malformed.send($0) })!
            do {
                _ = try await invalid.runningBuilds()
                Issue.record("bad JSON")
            } catch BuildServerError.invalidResponse {}
            let task = Task {
                let slow = GitLabBuildAdapter(
                    instanceURL: "https://gl.test", projectID: 1,
                    transport: { request in
                        try await Task.sleep(for: .seconds(10))
                        return await malformed.send(request)
                    })!
                return try await slow.runningBuilds()
            }
            task.cancel()
            do {
                _ = try await task.value
                Issue.record("cancellation")
            } catch is CancellationError {}
        }
        @MainActor
        static func settingsAndUI() async throws {
            let suite = "GitExtensionsMac.tests.CI.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = BuildServerSettingsStore(locations: nil, defaults: defaults)
            for type in [BuildServerType.appVeyor, .gitLab, .jenkins, .teamCity] {
                var values = [BuildServerSettingKeys.type: type.rawValue, BuildServerSettingKeys.enabled: "true"]
                values[BuildServerSettingKeys.adapter(type.rawValue, "BuildServerUrl")] = "https://ci.test"
                values[BuildServerSettingKeys.adapter(type.rawValue, "ProjectName")] = "repo"
                if type == .appVeyor { values[BuildServerSettingKeys.adapter(type.rawValue, "AppVeyorProjectName")] = "owner/repo" }
                if type == .teamCity { values[BuildServerSettingKeys.adapter(type.rawValue, "LogAsGuest")] = "false" }
                if type == .gitLab {
                    values[BuildServerSettingKeys.adapter(type.rawValue, "InstanceUrl")] = "https://ci.test"
                    values[BuildServerSettingKeys.adapter(type.rawValue, "ProjectId")] = "42"
                    values[BuildServerSettingKeys.adapter(type.rawValue, "PagesLimit")] = "0"
                }
                let edits = values.mapValues { Optional($0) }
                try store.write(edits, scope: .global)
                let page = BuildServerSettingsPageController(
                    store: store, remoteURLs: [], workingDirectoryName: "repo",
                    transport: { request in (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) })
                let window = NSWindow(contentViewController: page)
                window.setContentSize(NSSize(width: 820, height: 560))
                window.makeKeyAndOrderFront(nil)
                _ = page.view
                #expect(try! page.save() == false)
                #expect(try! store.values(.global)[BuildServerSettingKeys.type] == type.rawValue)
                window.close()
                let resolved = await BuildServerAdapterResolver.resolve(
                    settings: values, remotes: [], currentRemote: nil, credential: { _ in nil }, token: { _ in nil }, buildCredentials: { _, _ in .init() })
                #expect(resolved.adapter != nil)
            }
            let credentials = BuildServerCredentialsController(key: "ci.test", value: .init(kind: .usernameAndPassword, username: "user", password: "fixture"))
            let window = NSWindow(contentViewController: credentials)
            window.setContentSize(NSSize(width: 580, height: 310))
            window.makeKeyAndOrderFront(nil)
            _ = credentials.view
            #expect(credentials.enabledFields.username && credentials.enabledFields.password && !credentials.enabledFields.token)
            #expect(credentials.value.username == "user" && credentials.value.password == "fixture")
            window.close()
            let bearer = BuildServerCredentialsController(key: "ci.test", value: .init(kind: .bearerToken, bearerToken: "fixture"))
            _ = bearer.view
            #expect(!bearer.enabledFields.username && bearer.enabledFields.token && bearer.value.bearerToken == "fixture")
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let buttons = descendants(bearer.view).compactMap { $0 as? NSButton }
            buttons.first { $0.title == "Guest access" }!.performClick(nil)
            #expect(!bearer.enabledFields.username && !bearer.enabledFields.password && !bearer.enabledFields.token && bearer.value.kind == .guest)
            buttons.first { $0.title == "Authenticated user" }!.performClick(nil)
            #expect(bearer.enabledFields.username && bearer.enabledFields.password && !bearer.enabledFields.token)
            var completed = false
            bearer.onComplete = { completed = $0 == nil }
            buttons.first { $0.title == "Cancel" }!.performClick(nil)
            #expect(completed && buttons.first { $0.title == "OK" }!.keyEquivalent == "\r")
            let projectFixture = Fixture { request, _ in
                if request.url!.path.hasSuffix("/projects") {
                    return .init(body: #"<projects><project id="root" name="Root"/><project id="P" name="Project" parentProjectId="root"/></projects>"#)
                }
                if request.url!.path.hasSuffix("/root") { return .init(body: "<project><buildTypes/></project>") }
                return .init(body: #"<project><buildTypes><buildType id="B" name="Build" projectId="P"/></buildTypes></project>"#)
            }
            let adapter = TeamCityBuildAdapter(server: "https://tc.test", projects: "", transport: { await projectFixture.send($0) })!
            let chooser = TeamCityBuildChooserController(adapter: adapter, project: "P", build: "B")
            let chooserWindow = NSWindow(contentViewController: chooser)
            chooserWindow.setContentSize(NSSize(width: 460, height: 420))
            chooserWindow.makeKeyAndOrderFront(nil)
            let tree = descendants(chooser.view).compactMap { $0 as? NSOutlineView }.first!
            for _ in 0..<100 where (tree.item(atRow: tree.selectedRow) as? TeamCityBuildChooserController.Node)?.build?.id != "B" {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(
                (tree.item(atRow: tree.selectedRow) as? TeamCityBuildChooserController.Node)?.build?.id == "B",
                "selected=\(tree.selectedRow), rows=\((0..<tree.numberOfRows).map { (tree.item(atRow: $0) as? TeamCityBuildChooserController.Node)?.title ?? "?" })"
            )
            var chosen: TeamCityBuildType?
            chooser.onComplete = { chosen = $0 }
            descendants(chooser.view).compactMap { $0 as? NSButton }.first { $0.title == "OK" }!.performClick(nil)
            #expect(chosen?.id == "B" && chosen?.projectID == "P")
            chooserWindow.close()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("GitExtensionsMac-CIScope-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let scoped = BuildServerSettingsStore(
                locations: .init(localURL: root.appendingPathComponent("local"), distributedURL: root.appendingPathComponent("distributed")), defaults: defaults
            )
            let key = BuildServerSettingKeys.adapter("TeamCity", "ProjectName")
            try scoped.write([key: "global"], scope: .global)
            try scoped.write([key: "shared"], scope: .distributed)
            try scoped.write([key: "local"], scope: .local)
            #expect(try scoped.values(.effective)[key] == "local")
            try scoped.write([key: nil], scope: .local)
            #expect(try scoped.values(.effective)[key] == "shared")
            try scoped.write([key: nil], scope: .distributed)
            #expect(try scoped.values(.effective)[key] == "global")
            let report = BuildReportViewController()
            report.show(
                BuildInfo(status: .success, revisions: [.object(try ObjectID(parsing: sha))], url: URL(string: "about:blank"), showInBuildReportTab: false))
            _ = report.view
            #expect(!report.embedsReport && report.url?.absoluteString == "about:blank")
            report.show(BuildInfo(status: .success, revisions: [], url: URL(string: "about:blank")))
            #expect(report.embedsReport && descendants(report.view).contains { String(describing: type(of: $0)) == "WKWebView" })
            report.show(nil)
            #expect(!report.embedsReport && report.url == nil)
        }

        @MainActor
        static func settingsPage(
            _ settings: [String: String], remotes: [String] = [],
            transport: @escaping HostTransport = { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            },
            _ body: (BuildServerSettingsPageController, NSWindow, (String) -> NSButton) async throws -> Void
        ) async throws {
            let suite = "GitExtensionsMac.tests.CI.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = BuildServerSettingsStore(locations: nil, defaults: defaults)
            try store.write(settings.mapValues { Optional($0) }, scope: .global)
            let page = BuildServerSettingsPageController(
                store: store, remoteURLs: remotes, workingDirectoryName: "repo", transport: transport)
            let window = NSWindow(contentViewController: page)
            window.setContentSize(NSSize(width: 820, height: 560))
            window.orderFront(nil)
            defer { window.close() }
            func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
            try await body(page, window) { title in buttons(page.view).first { $0.title == title }! }
        }

        @MainActor
        static func teamCityPage(server: String, _ body: (BuildServerSettingsPageController, NSWindow, (String) -> NSButton) async throws -> Void) async throws {
            try await settingsPage(
                [BuildServerSettingKeys.type: "TeamCity", BuildServerSettingKeys.adapter("TeamCity", "BuildServerUrl"): server], body)
        }

        @MainActor
        static func visibleTexts(_ view: NSView) -> [String] {
            view.isHidden ? [] : ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(visibleTexts)
        }

        @Test("The AppVeyor page explains its fields in upstream's words")
        @MainActor
        static func appVeyorNotes() async throws {
            try await settingsPage([BuildServerSettingKeys.type: "AppVeyor"]) { page, _, button in
                let texts = visibleTexts(page.view)
                #expect(texts.contains("Token used to be able to query AppVeyor rest Api. You will find out in the user account menu."))
                #expect(
                    texts.contains(
                        "If you want to use the result of different projects, separate your different projects names by a '|'."))
                _ = button("Display test results in build status summary for each build result (network intensive!)")
            }
        }

        @Test("Build server hints and links line up with the text fields")
        @MainActor
        static func hintAlignment() async throws {
            let hints: [(BuildServerType, String, [String])] = [
                (.teamCity, "BuildServerUrl", ["Several names splitted by | char", "Regexp", "Extract the data from the build url copied in the clipboard", "Log as guest to display the build report"]),
                (.appVeyor, "AppVeyorProjectName", ["Token used to be able", "If you want to use", "Display test results"]),
                (.azureDevOps, BuildServerSettingKeys.azureProjectURL, ["Examples:", "If needed, use the", "You need to create", "Go to token management page"]),
                (.gitLab, "InstanceUrl", ["Get Project ID from server", "Go to token management page"]),
                (.gitHubActions, BuildServerSettingKeys.gitHubOwner, ["Create a GitHub personal access token"])
            ]
            for (type, key, prefixes) in hints {
                try await settingsPage([BuildServerSettingKeys.type: type.rawValue, BuildServerSettingKeys.adapter(type.rawValue, key): "https://ci.test"]) { page, _, _ in
                    page.view.layoutSubtreeIfNeeded()
                    func controls(_ view: NSView) -> [NSControl] { ((view as? NSControl).map { [$0] } ?? []) + view.subviews.flatMap(controls) }
                    func minX(_ control: NSControl) -> CGFloat { control.convert(control.alignmentRect(forFrame: control.bounds), to: page.view).minX }
                    let all = controls(page.view)
                    let field = all.first { ($0 as? NSTextField)?.isEditable == true && $0.stringValue == "https://ci.test" }
                    let fieldX = field.map(minX) ?? -1
                    for prefix in prefixes {
                        let hint = all.first { ($0 as? NSButton)?.title.hasPrefix(prefix) == true || ($0 as? NSTextField)?.stringValue.hasPrefix(prefix) == true }
                        let hintX = hint.map(minX) ?? -100
                        #expect(abs(hintX - fieldX) <= 4, "\(type.rawValue): \(prefix)")
                    }
                }
            }
        }

        @Test("The GitLab page reports a failed lookup only after its link is clicked")
        @MainActor
        static func gitLabLookupFailure() async throws {
            let requests = Fixture { _, _ in .init(status: 404, body: "") }
            let failure = "Failed to obtain project from server. Try to specify valid API token or check instance URL"
            try await settingsPage(
                [BuildServerSettingKeys.type: "Gitlab"], remotes: ["https://gitlab.test/group/project.git"], transport: { await requests.send($0) }
            ) { page, _, button in
                for _ in 0..<200 {
                    if await !requests.requests.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try await Task.sleep(for: .milliseconds(200))
                #expect(await requests.requests.count == 1)
                #expect(!visibleTexts(page.view).contains(failure))
                button("Get Project ID from server").performClick(nil)
                for _ in 0..<200 where !visibleTexts(page.view).contains(failure) { try await Task.sleep(for: .milliseconds(10)) }
                #expect(visibleTexts(page.view).contains(failure))
            }
        }

        @Test("Extracting an Azure DevOps build url uses the token saved for that project")
        @MainActor
        static func azureClipboardUsesSavedToken() async throws {
            let present = HostingMessages.present
            defer { HostingMessages.present = present }
            var shown: [String] = []
            HostingMessages.present = { message, _, _ in shown.append(message) }
            let requests = Fixture { _, _ in .init(body: #"{"definition":{"name":"Nightly"}}"#) }
            try await settingsPage(
                [BuildServerSettingKeys.type: BuildServerType.azureDevOps.rawValue], transport: { await requests.send($0) }
            ) { page, _, button in
                var accounts: [String] = []
                page.savedToken = { accounts.append($0); return $0.hasSuffix("/") ? nil : "fixture" }
                page.clipboardText = { "https://dev.azure.com/org/project/_build/results?buildId=7" }
                button("Extract data from a build result url copied in the clipboard").performClick(nil)
                for _ in 0..<200 where !visibleTexts(page.view).contains("Nightly") && shown.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                #expect(visibleTexts(page.view).contains("Nightly"))
                #expect(accounts.last == BuildServerSettingsStore.azureTokenKey(projectURL: "https://dev.azure.com/org/project"))
            }
            #expect(shown.isEmpty)
            #expect(await requests.requests.first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        }

        @Test("The TeamCity build picker reports a server it cannot read")
        @MainActor
        static func teamCityPickerFailure() async throws {
            let present = HostingMessages.present
            defer { HostingMessages.present = present }
            for server in ["not a server", "https://tc.test"] {
                var shown: [(String, String, NSAlert.Style)] = []
                HostingMessages.present = { shown.append(($0, $1, $2)) }
                try await teamCityPage(server: server) { _, window, button in
                    #expect(button("...").isEnabled)
                    button("...").performClick(nil)
                    for _ in 0..<200 where shown.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                    #expect(window.attachedSheet == nil)
                }
                #expect(shown.count == 1)
                #expect(shown.first?.0 == "Failed to load the projects and build list.\nPlease verify the server url.")
                #expect(shown.first?.1 == "Error when loading the projects and build list")
                #expect(shown.first?.2 == .critical)
            }
        }

        @Test("A clipboard without a TeamCity build url shows upstream's warning")
        @MainActor
        static func teamCityClipboardWarning() async throws {
            let present = HostingMessages.present
            defer { HostingMessages.present = present }
            var shown: [(String, String, NSAlert.Style)] = []
            HostingMessages.present = { shown.append(($0, $1, $2)) }
            try await teamCityPage(server: "https://tc.test") { page, _, button in
                page.clipboardText = { "https://tc.test/viewLog.html?buildId=3" }
                button("Extract the data from the build url copied in the clipboard").performClick(nil)
            }
            #expect(shown.count == 1)
            #expect(
                shown.first?.0
                    == "The clipboard doesn't contain a valid build url.\n\nPlease copy in the clipboard the url of the build before retrying.\n(Should contain at least the \"buildTypeId\" parameter)"
            )
            #expect(shown.first?.1 == "Build url not valid")
            #expect(shown.first?.2 == .warning)
        }

        @Test("Double-clicking a project in the TeamCity picker opens and closes it")
        @MainActor
        static func teamCityPickerDoubleClick() async throws {
            let projects = Fixture { request, _ in
                request.url!.path.hasSuffix("/projects")
                    ? .init(body: #"<projects><project id="root" name="Root"/><project id="P" name="Project" parentProjectId="root"/></projects>"#)
                    : .init(body: "<project><buildTypes/></project>")
            }
            let adapter = TeamCityBuildAdapter(server: "https://tc.test", projects: "", transport: { await projects.send($0) })!
            let chooser = TeamCityBuildChooserController(adapter: adapter, project: "", build: "")
            var completed = false
            chooser.onComplete = { _ in completed = true }
            func tree(_ view: NSView) -> NSOutlineView? { view as? NSOutlineView ?? view.subviews.lazy.compactMap(tree).first }
            let outline = tree(chooser.view)!
            for _ in 0..<200 where outline.numberOfRows < 2 { try await Task.sleep(for: .milliseconds(10)) }
            let root = outline.item(atRow: 0)
            outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            #expect(outline.isItemExpanded(root))
            outline.sendAction(outline.doubleAction, to: outline.target)
            #expect(!outline.isItemExpanded(root))
            outline.sendAction(outline.doubleAction, to: outline.target)
            #expect(outline.isItemExpanded(root) && !completed)
        }

        @MainActor
        private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

        @Test("The credentials prompt has OK and Cancel at its bottom right")
        @MainActor
        static func credentialsLayout() throws {
            let controller = BuildServerCredentialsController(key: "ci.test", value: .init())
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 580, height: 251))
            window.layoutIfNeeded()
            let buttons = views(controller.view).compactMap { $0 as? NSButton }
            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: controller.view) }
            let ok = frame(buttons.first { $0.title == "OK" }!), cancel = frame(buttons.first { $0.title == "Cancel" }!)
            #expect(ok.maxX <= cancel.minX && cancel.maxX > 580 - 24, "\(ok) \(cancel)")
            #expect((controller.view.isFlipped ? 251 - cancel.maxY : cancel.minY) < 24, "\(cancel)")
            let fields = views(controller.view).compactMap { $0 as? NSTextField }.filter(\.isBezeled)
            #expect(fields.count == 3 && fields.allSatisfy { frame($0).width > 420 }, "\(fields.map(frame))")
        }

        @Test("The selected build stays readable in the TeamCity picker")
        @MainActor
        static func teamCityPickerSelectionColour() throws {
            let cell = TeamCityBuildCellView(title: "Build (B)")
            let normal = cell.textField!.textColor
            cell.backgroundStyle = .emphasized
            #expect(cell.textField!.textColor == .alternateSelectedControlTextColor && normal != .alternateSelectedControlTextColor)
            cell.backgroundStyle = .normal
            #expect(cell.textField!.textColor == normal)
        }

        @Test("The build report tab takes the report page's shortcut icon")
        @MainActor
        static func buildReportFavicon() async throws {
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let png = bitmap.representation(using: .png, properties: [:])!.base64EncodedString()
            func page(_ links: String) -> URL {
                URL(string: "data:text/html;base64," + Data("<html><head>\(links)</head><body>report</body></html>".utf8).base64EncodedString())!
            }
            let link = "<link rel='Shortcut Icon' href='data:image/png;base64,\(png)'>"
            let first = BuildReportViewController()
            var firstIcon: NSImage?
            first.onFavicon = { firstIcon = $0 }
            first.show(BuildInfo(status: .success, revisions: [], url: page(link)))
            for _ in 0..<500 where firstIcon == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(firstIcon != nil, "the first report supplies the icon before its tab is opened")
            let report = BuildReportViewController()
            var icons: [NSImage] = []
            var loads = 0
            report.onFavicon = { icons.append($0) }
            report.onLoad = { _ in loads += 1 }
            report.show(BuildInfo(status: .success, revisions: [], url: page("")))
            for _ in 0..<100 where loads < 1 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(loads == 1 && icons.isEmpty)
            report.show(BuildInfo(status: .success, revisions: [], url: page(link)))
            for _ in 0..<500 where icons.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(icons.count == 1 && icons.first?.size == NSSize(width: 16, height: 16) && report.favicon != nil)
            #expect(loads == 2)
            report.show(BuildInfo(status: .failure, revisions: [], url: page(link)))
            #expect(loads == 2, "an unselected tab that has its icon does not load the report")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = report
            window.orderFront(nil)
            for _ in 0..<200 where loads < 3 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(loads == 3, "selecting the tab loads it")
            window.close()
        }

        @Test("The build report tab comes last")
        @MainActor
        static func buildReportTabOrder() {
            let titles = RepositoryBrowserViewController.detailTabTitles(commit: true, gpg: true, console: true, output: true, buildReport: true)
            #expect(titles == ["Commit", "Diff", "File tree", "GPG", "Console", "Output", "Build Report"])
        }
    }
}

typealias BuildServerAdapterTests = UIIntegrationTests.BuildServerAdapterTests
