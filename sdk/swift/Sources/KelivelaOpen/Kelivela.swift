import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public let protocolVersion = "0.1.0"

public struct Controls: Codable, Sendable {
    public var network: String
    public var isolation: String
    public init(network: String, isolation: String) {
        self.network = network
        self.isolation = isolation
    }
}

public struct Limits: Codable, Sendable {
    public var maxFileBytes: Int64?
    public var maxOutputBytes: Int64?
    public var commandTimeoutMs: Int64?
}

public struct Sandbox: Codable, Sendable {
    public var id: String
    public var state: String
    public var revision: Int64?
    public var templateId: String?
    public var templateVersion: String?
    public var createdAt: String?
    public var expiresAt: String?
    public var closedAt: String?
    public var capabilities: [String]?
    public var limits: Limits?
    public var controls: Controls?
}

public struct FileEntry: Codable, Sendable {
    public var path: String
    public var name: String
    public var isDir: Bool?
    public var size: Int64?
    public var version: String?
}

public struct Operation: Codable, Sendable {
    public var id: String
    public var sandboxId: String?
    public var kind: String?
    public var state: String
    public var revision: Int64?
    public var stopEvidence: String?
    public var exitCode: Int?
    public var stdout: String?
    public var stderr: String?
    public var truncated: Bool?
    public var createdAt: String?
    public var updatedAt: String?
    public var error: APIErrorPayload?

    public var terminal: Bool {
        ["succeeded", "failed", "canceled", "outcome_unknown"].contains(state)
    }
}

public struct APIErrorPayload: Codable, Sendable {
    public var code: String?
    public var message: String?
    public var requestId: String?
    public var operationId: String?
}

public struct Info: Codable, Sendable {
    public var protocolVersion: String
    public var capabilities: [String]?
}

public struct CreateSandboxRequest: Encodable, Sendable {
    public var templateId: String
    public var templateVersion: String
    public var ttlSeconds: Int64
    public var capabilities: [String]
    public var requirements: Controls
    public init(templateId: String, templateVersion: String, ttlSeconds: Int64 = 60,
                capabilities: [String], requirements: Controls) {
        self.templateId = templateId
        self.templateVersion = templateVersion
        self.ttlSeconds = ttlSeconds
        self.capabilities = capabilities
        self.requirements = requirements
    }
}

public struct SubmitOperationRequest: Encodable, Sendable {
    public var kind: String
    public var argv: [String]
    public var dir: String?
    public var timeoutMs: Int64?
    public var maxOutputBytes: Int64?
    public init(kind: String = "command", argv: [String], dir: String? = nil,
                timeoutMs: Int64? = nil, maxOutputBytes: Int64? = nil) {
        self.kind = kind
        self.argv = argv
        self.dir = dir
        self.timeoutMs = timeoutMs
        self.maxOutputBytes = maxOutputBytes
    }
}

public struct APIError: Error, CustomStringConvertible, Sendable {
    public let status: Int
    public let code: String
    public let message: String
    public let requestId: String
    public let operationId: String
    public var description: String { "kelivela: \(code): \(message)" }
}

public typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

public final class Client: @unchecked Sendable {
    private let base: String
    private let token: String
    private let transport: Transport

    public init(baseURL: String, token: String, transport: Transport? = nil) {
        self.base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/sandbox/v1"
        self.token = token
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw APIError(status: 0, code: "UNAVAILABLE", message: "no HTTP response",
                               requestId: "", operationId: "")
            }
            return (data, http)
        }
    }

    public func info() async throws -> Info {
        try await decode(request("GET", "/info"), as: Info.self)
    }

    public func createSandbox(_ key: String, _ body: CreateSandboxRequest) async throws -> Sandbox {
        try requireKey(key)
        let data = try encoder.encode(body)
        return try await decode(request("POST", "/sandboxes", body: data, key: key), as: Sandbox.self)
    }

    public func getSandbox(_ id: String) async throws -> Sandbox {
        try await decode(request("GET", "/sandboxes/\(quote(id))"), as: Sandbox.self)
    }

    public func attachSandbox(_ id: String) async throws -> Sandbox {
        try await decode(request("POST", "/sandboxes/\(quote(id))/attach"), as: Sandbox.self)
    }

    public func closeSandbox(_ id: String, _ key: String) async throws -> Sandbox {
        try requireKey(key)
        return try await decode(request("POST", "/sandboxes/\(quote(id))/close", key: key), as: Sandbox.self)
    }

    public func waitSandbox(_ id: String, timeout: TimeInterval, closed: Bool = false) async throws -> Sandbox {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let value = try await getSandbox(id)
            let states = closed ? ["closed", "failed", "cleanup_unknown"]
                : ["ready", "closed", "failed", "cleanup_unknown"]
            if states.contains(value.state) { return value }
            if Date() >= deadline {
                throw APIError(status: 504, code: "DEADLINE_EXCEEDED",
                               message: "sandbox \(id) remained \(value.state)",
                               requestId: "", operationId: "")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    public func readFile(_ id: String, _ path: String) async throws -> (Data, FileEntry) {
        let value = try await request("GET", "/sandboxes/\(quote(id))/files?path=\(quote(path))")
        let content = try JSONDecoder().decode(FileContent.self, from: value)
        guard let data = Data(base64Encoded: content.contentBase64) else {
            throw APIError(status: 502, code: "UNAVAILABLE", message: "invalid base64",
                           requestId: "", operationId: "")
        }
        return (data, FileEntry(path: content.path, name: content.name, isDir: false,
                                size: content.size, version: content.version))
    }

    public func writeFile(_ id: String, _ path: String, _ data: Data) async throws -> FileEntry {
        let body = try JSONSerialization.data(withJSONObject: ["contentBase64": data.base64EncodedString()])
        let value = try await request("PUT", "/sandboxes/\(quote(id))/files?path=\(quote(path))", body: body)
        return try JSONDecoder().decode(FileEntry.self, from: value)
    }

    public func listEntries(_ id: String, _ path: String = "") async throws -> [FileEntry] {
        let value = try await request("GET", "/sandboxes/\(quote(id))/entries?path=\(quote(path))")
        struct Entries: Decodable { let entries: [FileEntry] }
        return try JSONDecoder().decode(Entries.self, from: value).entries
    }

    public func deleteFile(_ id: String, _ path: String, recursive: Bool = false) async throws {
        let suffix = recursive ? "&recursive=true" : ""
        _ = try await request("DELETE", "/sandboxes/\(quote(id))/files?path=\(quote(path))\(suffix)")
    }

    public func submitOperation(_ id: String, _ key: String, _ body: SubmitOperationRequest) async throws -> Operation {
        try requireKey(key)
        let data = try encoder.encode(body)
        return try await decode(request("POST", "/sandboxes/\(quote(id))/operations", body: data, key: key), as: Operation.self)
    }

    public func getOperation(_ id: String) async throws -> Operation {
        try await decode(request("GET", "/operations/\(quote(id))"), as: Operation.self)
    }

    public func waitOperation(_ id: String, timeout: TimeInterval) async throws -> Operation {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let value = try await getOperation(id)
            if value.terminal { return value }
            if Date() >= deadline {
                throw APIError(status: 504, code: "DEADLINE_EXCEEDED",
                               message: "operation \(id) remained \(value.state)",
                               requestId: "", operationId: id)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private var encoder: JSONEncoder { JSONEncoder() }

    private func request(_ method: String, _ path: String, body: Data? = nil, key: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func decode<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let data = try await self.request(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func request(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        if !(200..<300).contains(response.statusCode) {
            let payload = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
            throw APIError(status: response.statusCode,
                           code: payload?.error.code ?? "UNAVAILABLE",
                           message: payload?.error.message ?? "unexpected status \(response.statusCode)",
                           requestId: payload?.error.requestId ?? "",
                           operationId: payload?.error.operationId ?? "")
        }
        return data
    }

    private func requireKey(_ key: String) throws {
        if key.isEmpty { throw APIError(status: 400, code: "INVALID_ARGUMENT", message: "idempotencyKey is required", requestId: "", operationId: "") }
    }

    private func quote(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}

private struct FileContent: Decodable {
    let path: String
    let name: String
    let size: Int64
    let version: String?
    let contentBase64: String
}

private struct ErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let code: String?
        let message: String?
        let requestId: String?
        let operationId: String?
    }
    let error: Detail
}
