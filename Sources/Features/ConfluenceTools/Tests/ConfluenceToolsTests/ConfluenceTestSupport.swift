import Dispatch
import FeatureKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
import ToolCore
@testable import confluence_tools_feature

/// A UUID-named support directory with a synthetic Jira-shaped configuration.
/// Nothing here touches `~/.zencode` or the process environment: tools receive
/// the directory through `FeatureContext.environment`.
struct TemporarySupportDirectory {
    static let site = "https://example-docs.atlassian.net"
    static let email = "Reader.Name+docs@example.com"
    static let token = "synthetic-token-0123456789"

    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("confluence-tools-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var environment: [String: String] {
        ["ZENCODE_SUPPORT_DIRECTORY": url.path, "HOME": url.appendingPathComponent("unused-home").path]
    }

    var context: FeatureContext {
        FeatureContext(workingDirectory: url, environment: environment)
    }

    var credentialsDirectory: URL {
        url.appendingPathComponent("jira/credentials", isDirectory: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func writeConfiguration(raw: String) throws {
        try Data(raw.utf8).write(to: url.appendingPathComponent("jira.json"))
    }

    func writeConfiguration(site: String = TemporarySupportDirectory.site, email: String = TemporarySupportDirectory.email) throws {
        let object = ["siteURLString": site, "email": email]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: url.appendingPathComponent("jira.json"))
    }

    /// File name as the Jira tools derive it; written out here independently
    /// of the feature code so the two can be compared.
    static func jiraTokenFileName(host: String, email: String) -> String {
        let account = "\(host)|\(email.lowercased())"
        return (account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") + ".token"
    }

    func writeToken(
        _ token: String = TemporarySupportDirectory.token,
        host: String = "example-docs.atlassian.net",
        email: String = TemporarySupportDirectory.email
    ) throws {
        try FileManager.default.createDirectory(at: credentialsDirectory, withIntermediateDirectories: true)
        let file = credentialsDirectory.appendingPathComponent(Self.jiraTokenFileName(host: host, email: email))
        try Data(token.utf8).write(to: file)
    }

    func configured() throws -> TemporarySupportDirectory {
        try writeConfiguration()
        try writeToken()
        return self
    }

    /// Every entry below the directory with its size and modification date.
    func snapshot() throws -> [String: String] {
        var result: [String: String] = [:]
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
            return result
        }
        for case let entry as URL in enumerator {
            let values = try entry.resourceValues(forKeys: keys)
            let relative = String(entry.standardizedFileURL.path.dropFirst(url.standardizedFileURL.path.count))
            result[relative] = "\(values.isDirectory == true)|\(values.fileSize ?? -1)|"
                + "\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)"
        }
        return result
    }
}

/// Simulated HTTP transport: records every request and answers from a closure.
final class SimulatedTransport: ConfluenceHTTPTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> ConfluenceHTTPResponse

    private let recorded = Mutex<[URLRequest]>([])
    private let handler: Handler

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    /// Answers by path; an unexpected path is a 404 so a test fails loudly.
    convenience init(routes: [String: ConfluenceHTTPResponse]) {
        self.init { request in
            routes[request.url?.path ?? ""] ?? ConfluenceHTTPResponse(statusCode: 404, body: Data(#"{"message":"unrouted"}"#.utf8))
        }
    }

    var requests: [URLRequest] {
        recorded.withLock { $0 }
    }

    func send(_ request: URLRequest) async throws -> ConfluenceHTTPResponse {
        recorded.withLock { $0.append(request) }
        return try await handler(request)
    }
}

func jsonValue(_ text: String) throws -> JSONValue {
    try #require(ConfluenceJSON.decode(Data(text.utf8)), "fixture is not valid JSON")
}

/// Runs `body` on a thread with the 512 KB stack of the threads tools run on,
/// so a stack-depth regression fails deterministically instead of depending on
/// which thread happens to run the test.
func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
    let result = Mutex<T?>(nil)
    let finished = DispatchSemaphore(value: 0)
    let thread = Thread {
        let value = body()
        result.withLock { $0 = value }
        finished.signal()
    }
    thread.stackSize = 512 * 1_024
    thread.start()
    finished.wait()
    return result.withLock { $0 }!
}

/// `depth` blockquotes around one paragraph, built without decoding JSON.
func nestedQuotes(depth: Int, text: String = "bottom") -> JSONValue {
    var node = JSONValue.object([
        "type": .string("paragraph"),
        "content": .array([.object(["type": .string("text"), "text": .string(text)])])
    ])
    for _ in 0..<depth {
        node = .object(["type": .string("blockquote"), "content": .array([node])])
    }
    return .object(["type": .string("doc"), "version": .number(1), "content": .array([node])])
}

func jsonResponse(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> ConfluenceHTTPResponse {
    ConfluenceHTTPResponse(statusCode: status, headers: headers, body: Data(text.utf8))
}

func makeConfiguration() throws -> AtlassianSiteConfiguration {
    try AtlassianSiteConfiguration(siteURLString: TemporarySupportDirectory.site, email: TemporarySupportDirectory.email)
}

func makeService(_ transport: SimulatedTransport) throws -> ConfluenceRESTService {
    ConfluenceRESTService(
        configuration: try makeConfiguration(),
        apiToken: TemporarySupportDirectory.token,
        transport: transport
    )
}

/// The decoded value of one query parameter of a recorded request. `+` is
/// kept literal, exactly as a server that does not form-decode would see it.
func queryValue(_ name: String, in request: URLRequest) -> String? {
    guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return nil
    }
    return components.percentEncodedQueryItems?.first { $0.name == name }?.value?.removingPercentEncoding
}

func expectError(
    _ expected: ConfluenceToolsError,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: () async throws -> some Sendable
) async {
    do {
        _ = try await operation()
        Issue.record("Expected \(expected), but no error was thrown.", sourceLocation: sourceLocation)
    } catch let error as ConfluenceToolsError {
        #expect(error == expected, sourceLocation: sourceLocation)
    } catch {
        Issue.record("Expected \(expected), got \(error).", sourceLocation: sourceLocation)
    }
}

func thrownError(_ operation: () async throws -> some Sendable) async -> ConfluenceToolsError? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error as? ConfluenceToolsError
    }
}

/// Runs a tool through the same type-erased path the feature runner uses and
/// returns its string output.
func invoke(_ tool: AnyFeatureTool, _ arguments: String, context: FeatureContext) async throws -> String {
    let data = try await tool.invoke(inputData: Data(arguments.utf8), context: context)
    return try JSONDecoder().decode(String.self, from: data)
}

func tool(_ name: String, transport: SimulatedTransport) throws -> AnyFeatureTool {
    let runtime = ConfluenceToolRuntime { _ in transport }
    return try #require(ConfluenceToolCatalog.tools(runtime: runtime).first { $0.descriptor.name == name })
}
