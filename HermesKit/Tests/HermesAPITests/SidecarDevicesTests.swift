import Foundation
import Testing

@testable import HermesAPI

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A scripted reply for `DevicesURLProtocol`.
struct DevicesReply: Sendable {
    var status = 204
    var body = Data()
    var failure: URLError?
    /// The final URL of the response, when it differs from the request URL (for example after a redirect).
    var responseURL: URL?
}

/// Intercepts the requests of the devices suite only. It has its own state, so that it does not race with
/// the suites that use the other URL protocols.
final class DevicesURLProtocol: URLProtocol {
    nonisolated(unsafe) static var responder: (@Sendable (URLRequest) -> DevicesReply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []

    static func reset() {
        responder = nil
        requests = []
        bodies = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(Self.readBody(request))
        let reply = Self.responder?(request) ?? DevicesReply(status: 500)
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: reply.responseURL ?? url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// On Darwin, URLSession hands the body to a URLProtocol as a stream, not as `httpBody`.
    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

@Suite("SidecarClient devices", .serialized)
struct SidecarDevicesTests {
    private static let token = "a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90"

    init() {
        DevicesURLProtocol.reset()
    }

    private func makeSidecar() -> SidecarClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DevicesURLProtocol.self]
        let base = URL(string: "https://hermes.example.test/sidecar") ?? URL(filePath: "/")
        return SidecarClient(
            configuration: HermesClientConfiguration(baseURL: base, apiKey: "test-key-123"),
            session: URLSession(configuration: config)
        )
    }

    private static func errorBody(_ code: String, _ message: String = "message") -> Data {
        Data(#"{"error":{"code":"\#(code)","message":"\#(message)"}}"#.utf8)
    }

    private func onlyRequest() throws -> URLRequest {
        #expect(DevicesURLProtocol.requests.count == 1)
        return try #require(DevicesURLProtocol.requests.first)
    }

    @Test("the device path is /devices/{token}")
    func path() {
        #expect(SidecarPaths.device(token: "ab12") == "/devices/ab12")
    }

    @Test("registering is an authenticated JSON PUT to {sidecar}/devices/{token} with the platform and environment")
    func register() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: 204) }

        try await makeSidecar().registerDevice(token: Self.token, platform: .ios, environment: .sandbox)

        let request = try onlyRequest()
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://hermes.example.test/sidecar/devices/\(Self.token)")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-123")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(DevicesURLProtocol.bodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["platform": "ios", "environment": "sandbox"])
    }

    @Test("the macOS platform and the production environment are sent as the sidecar spells them")
    func registerMacProduction() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: 204) }

        try await makeSidecar().registerDevice(token: Self.token, platform: .macos, environment: .production)

        let body = try #require(DevicesURLProtocol.bodies.first)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["platform": "macos", "environment": "production"])
    }

    @Test("unregistering is an authenticated DELETE to {sidecar}/devices/{token} without a body")
    func unregister() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: 204) }

        try await makeSidecar().unregisterDevice(token: Self.token)

        let request = try onlyRequest()
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.absoluteString == "https://hermes.example.test/sidecar/devices/\(Self.token)")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-123")
        #expect(DevicesURLProtocol.bodies.first?.isEmpty == true)
    }

    @Test("a sidecar without APNs configuration answers 503 push_not_configured")
    func pushNotConfigured() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: 503, body: Self.errorBody("push_not_configured")) }

        await #expect(throws: DeviceError.pushNotConfigured) {
            try await makeSidecar().registerDevice(token: Self.token, platform: .ios, environment: .sandbox)
        }
        await #expect(throws: DeviceError.pushNotConfigured) {
            try await makeSidecar().unregisterDevice(token: Self.token)
        }
    }

    @Test("a token the sidecar refuses is invalid_device_token")
    func invalidToken() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: 422, body: Self.errorBody("invalid_device_token")) }

        await #expect(throws: DeviceError.invalidDeviceToken) {
            try await makeSidecar().registerDevice(token: Self.token, platform: .ios, environment: .sandbox)
        }
    }

    @Test("a refused body carries the sidecar's explanation")
    func invalidBody() async throws {
        DevicesURLProtocol.responder = { _ in
            DevicesReply(status: 422, body: Self.errorBody("invalid_body", "unknown variant `visionos`"))
        }

        await #expect(throws: DeviceError.invalidBody("unknown variant `visionos`")) {
            try await makeSidecar().registerDevice(token: Self.token, platform: .ios, environment: .sandbox)
        }
    }

    @Test("a token that is not hex is refused without a request")
    func notHex() async throws {
        await #expect(throws: DeviceError.invalidDeviceToken) {
            try await makeSidecar().registerDevice(token: "../status", platform: .ios, environment: .sandbox)
        }
        await #expect(throws: DeviceError.invalidDeviceToken) {
            try await makeSidecar().unregisterDevice(token: "")
        }
        // Fullwidth digits are hex digits for `Character`, not for the sidecar.
        await #expect(throws: DeviceError.invalidDeviceToken) {
            try await makeSidecar().unregisterDevice(token: "\u{FF10}\u{FF11}ab")
        }
        #expect(DevicesURLProtocol.requests.isEmpty)
    }

    @Test("other failures map to HermesAPIError", arguments: [
        (401, HermesAPIError.unauthorized),
        (404, HermesAPIError.notFound),
        (500, HermesAPIError.http(status: 500)),
        (503, HermesAPIError.http(status: 503)),
    ])
    func otherStatuses(status: Int, expected: HermesAPIError) async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(status: status, body: Self.errorBody("something_else")) }

        await #expect(throws: DeviceError.api(expected)) {
            try await makeSidecar().unregisterDevice(token: Self.token)
        }
    }

    @Test("a redirected answer is not a success")
    func redirect() async throws {
        DevicesURLProtocol.responder = { _ in
            DevicesReply(status: 200, responseURL: URL(string: "https://hermes.example.test/login"))
        }

        await #expect(throws: DeviceError.api(.invalidResponse)) {
            try await makeSidecar().registerDevice(token: Self.token, platform: .ios, environment: .sandbox)
        }
    }

    @Test("a network failure maps to HermesAPIError.network")
    func network() async throws {
        DevicesURLProtocol.responder = { _ in DevicesReply(failure: URLError(.notConnectedToInternet)) }

        await #expect(throws: DeviceError.api(.network)) {
            try await makeSidecar().unregisterDevice(token: Self.token)
        }
    }

    @Test("errors have a message for the settings")
    func messages() {
        #expect(DeviceError.pushNotConfigured.errorDescription?.contains("APNS_") == true)
        #expect(DeviceError.api(.notFound).errorDescription?.contains("Update hermes-sidecar") == true)
    }
}
