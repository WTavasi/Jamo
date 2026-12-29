import Foundation
import Testing
@testable import Jamo

@Suite("Gateway address (DESIGN.md §9.6)")
struct GatewayConfigTests {
    @Test("HTTPS origins are accepted")
    func https() {
        #expect(GatewayConfig.validated("https://api.jamo.example", allowLoopbackHTTP: false) != nil)
        #expect(GatewayConfig.validated("https://api.jamo.example/", allowLoopbackHTTP: false) != nil)
    }

    @Test("Plain HTTP only to this machine, and only in debug builds")
    func loopbackOnly() {
        // swiftlint:disable no_insecure_http
        // These strings are what the check must refuse; the app itself has no HTTP URL.
        #expect(GatewayConfig.validated("http://127.0.0.1:8080", allowLoopbackHTTP: true) != nil)
        #expect(GatewayConfig.validated("http://localhost:8080", allowLoopbackHTTP: true) != nil)
        #expect(GatewayConfig.validated("http://127.0.0.1:8080", allowLoopbackHTTP: false) == nil)
        #expect(GatewayConfig.validated("http://192.168.1.10:8080", allowLoopbackHTTP: true) == nil)
        #expect(GatewayConfig.validated("http://localhost.evil.example", allowLoopbackHTTP: true) == nil)
        // swiftlint:enable no_insecure_http
    }

    @Test("Anything but a bare origin is refused", arguments: [
        nil, "", "api.jamo.example", "ftp://api.jamo.example", "https://user:pass@api.jamo.example",
        "https://api.jamo.example/v1", "https://api.jamo.example?x=1", "https://api.jamo.example#x",
        "javascript:alert(1)"
    ])
    func refused(text: String?) {
        #expect(GatewayConfig.validated(text, allowLoopbackHTTP: true) == nil)
    }
}

/// Answers by path, with no shared state, so tests can run in parallel.
/// `/v1/echo` returns what the server would have seen.
final class GatewayStub: URLProtocol {
    struct Echo: Codable {
        let method: String
        let path: String
        let timestamp: String?
        let nonce: String?
        let signature: String?
        let deviceKey: String?
        let authorization: String?
        let contentType: String?
        let body: String
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path {
        case "/v1/echo":
            let echo = Echo(
                method: request.httpMethod ?? "",
                path: url.path,
                timestamp: request.value(forHTTPHeaderField: "x-jamo-timestamp"),
                nonce: request.value(forHTTPHeaderField: "x-jamo-nonce"),
                signature: request.value(forHTTPHeaderField: "x-jamo-signature"),
                deviceKey: request.value(forHTTPHeaderField: "x-jamo-device-key"),
                authorization: request.value(forHTTPHeaderField: "authorization"),
                contentType: request.value(forHTTPHeaderField: "content-type"),
                body: Self.body(of: request).base64URL
            )
            respond(200, (try? JSONEncoder().encode(echo)) ?? Data())
        case "/v1/rate-limited":
            respond(429, Data(#"{"error":{"code":"rate_limited"}}"#.utf8))
        case "/v1/signed-out":
            respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        case "/v1/odd-code":
            respond(400, Data(#"{"error":{"code":"x'); DROP TABLE users;--"}}"#.utf8))
        case "/v1/not-json":
            respond(502, Data("<html>bad gateway</html>".utf8))
        case "/v1/empty-ok":
            respond(204, Data())
        case "/v1/step-up", "/v1/security", "/v1/recovery-codes", "/v1/devices/remove", "/v1/approvals/approve",
             "/v1/approvals/decline":
            securityRoute(url.path)
        default:
            prefixRoute(url.path)
        }
    }

    /// Step-up and Security Centre routes. The session token picks the answer:
    /// `fresh-token` is a session the server accepts, anything else has ended.
    private func securityRoute(_ path: String) {
        let token = request.value(forHTTPHeaderField: "authorization")
        guard token == "Bearer \(Self.freshToken)" || (path == "/v1/step-up" && token == "Bearer \(Self.staleToken)") else {
            return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        switch path {
        case "/v1/step-up":
            respond(201, Data(#"{"sessionToken":"\#(Self.rotatedToken)","expiresAt":"2026-12-30T10:00:00.000Z"}"#.utf8))
        case "/v1/security":
            respond(200, Data(Self.overviewJSON.utf8))
        case "/v1/recovery-codes":
            respond(403, Data(#"{"error":{"code":"step_up_required"}}"#.utf8))
        case "/v1/approvals/approve", "/v1/approvals/decline":
            approvalRoute(path)
        default:
            respond(403, Data(#"{"error":{"code":"cooling_off"}}"#.utf8))
        }
    }

    /// Recovery routes (ADR-0027): signed with the device key, never a session. The stub accepts
    /// `rightPassword` and the authenticator code `123456`; anything else is refused.
    func recoveryRoute(_ path: String) {
        guard request.value(forHTTPHeaderField: "x-jamo-device-key") != nil,
              request.value(forHTTPHeaderField: "authorization") == nil
        else { return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8)) }
        let body = String(bytes: Self.body(of: request), encoding: .utf8) ?? ""
        let refused = Data(#"{"error":{"code":"unauthenticated"}}"#.utf8)
        let signedIn = Data(#"{"sessionToken":"\#(Self.recoveredToken)","expiresAt":"2026-12-30T10:00:00.000Z"}"#.utf8)
        switch path {
        case "/v1/recover/code/start":
            guard body.contains(#""password":"\#(Self.rightPassword)""#), body.contains(#""recoveryCode":"abcde-fghjk""#)
            else { return respond(401, refused) }
            let key = Self.placeholderAuthenticatorKey
            let uri = "otpauth://totp/Jamo:a?secret=\(key)&issuer=Jamo"
            respond(201, Data(#"{"recoveryId":"rid","secret":"\#(key)","uri":"\#(uri)"}"#.utf8))
        case "/v1/recover/email/start":
            respond(201, Data(#"{"recoveryId":"rid"}"#.utf8))
        case "/v1/recover/email/verify":
            if body.contains(#""totpCode":"123456""#) { respond(204, Data()) } else { respond(401, refused) }
        case "/v1/recover/code/complete", "/v1/recover/email/complete":
            respond(201, signedIn)
        default:
            deviceRecoveryRoute(path, body: body)
        }
    }

    /// Shaped like a 160-bit base32 authenticator key but plainly not one, so no secret-looking
    /// literal sits in the repository (the Semgrep secrets rule in CI).
    static let placeholderAuthenticatorKey = String(repeating: "A", count: 32)
    static let rightPassword = "right password phrase"
    static let recoveredToken = "recovered-token"
    static let freshToken = "fresh-token"
    static let rotatedToken = "rotated-token"
    /// This device is in cooling-off; the other one is older and settled.
    static let overviewJSON = #"""
    {"devices":[
      {"id":"11111111-1111-4111-8111-111111111111","name":"Old phone","addedAt":"2026-11-01T08:00:00.000Z",
       "lastSeenAt":"2026-12-07T08:00:00Z","current":false,"coolingOffUntil":null},
      {"id":"22222222-2222-4222-8222-222222222222","name":"New phone","addedAt":"2026-12-08T07:00:00.000Z",
       "lastSeenAt":"2026-12-08T07:00:00.000Z","current":true,"coolingOffUntil":"2099-12-09T07:00:00.000Z"}
    ],"recoveryCodesRemaining":9,
    "approvalRequest":{"deviceName":"Amina's new iPhone","requestedAt":"2026-12-09T08:00:00.000Z"}}
    """#

    func respond(_ status: Int, _ data: Data) {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

@Suite("Gateway client (ADR-0004)")
struct GatewayClientTests {
    private static let base = URL(string: "https://gateway.test")

    private func client(_ keychain: Keychain) throws -> GatewayClient {
        var client = GatewayClient(
            baseURL: try #require(Self.base), keychain: keychain, session: GatewayClient.makeSession(protocolClasses: [GatewayStub.self])
        )
        client.now = { Date(timeIntervalSince1970: 1_765_195_200) }
        return client
    }

    @Test("Before sign-in: the request carries the device key and a signature that verifies")
    func deviceKeyRequest() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        try CryptoLayer.createDeviceKey(keychain: keychain)

        let body = ["email": "amina@example.com"]
        let echo: GatewayStub.Echo = try await client(keychain).post("/v1/echo", body: body, auth: .deviceKey)

        let spki = try CryptoLayer.devicePublicKey(keychain: keychain)
        #expect(echo.deviceKey == spki)
        #expect(echo.authorization == nil)
        #expect(echo.timestamp == "1765195200")
        #expect(echo.contentType == "application/json")
        let nonce = try #require(echo.nonce)
        #expect((22...64).contains(nonce.count))

        let sentBody = try #require(Data(base64URL: echo.body))
        let input = CryptoLayer.requestSigningInput(method: "POST", path: "/v1/echo", timestamp: "1765195200", nonce: nonce, body: sentBody)
        let signature = try #require(echo.signature.flatMap { Data(base64URL: $0) })
        #expect(CryptoLayer.verifyDeviceSignature(signature, for: input, publicKeySPKI: spki))
    }

    @Test("After sign-in: a bearer token and no device key header")
    func sessionRequest() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        try CryptoLayer.createDeviceKey(keychain: keychain)

        let echo: GatewayStub.Echo = try await client(keychain).get("/v1/echo", auth: .session(token: "tok"))
        #expect(echo.method == "GET")
        #expect(echo.authorization == "Bearer tok")
        #expect(echo.deviceKey == nil)
        #expect(echo.contentType == nil)
        #expect(echo.body.isEmpty)
    }

    @Test("No device key: nothing is sent", .tags(.failClosed))
    func noKeyNoRequest() async throws {
        let keychain = Keychain.scratch()
        await #expect(throws: GatewayError.unexpected) {
            try await client(keychain).post("/v1/echo", auth: .deviceKey)
        }
    }

    @Test("Only /v1/ paths are signed")
    func pathGuard() throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        try CryptoLayer.createDeviceKey(keychain: keychain)
        for path in ["/health", "https://elsewhere.example/v1/x", "//elsewhere.example/v1/x", "v1/x"] {
            #expect(throws: GatewayError.unexpected) {
                try client(keychain).signedRequest("GET", path, body: Data(), auth: .deviceKey)
            }
        }
    }

    @Test("Server error codes map; anything odd is unexpected", arguments: [
        ("/v1/rate-limited", GatewayError.server("rate_limited")),
        ("/v1/signed-out", GatewayError.unauthenticated),
        ("/v1/odd-code", GatewayError.unexpected),
        ("/v1/not-json", GatewayError.unexpected),
        ("/v1/unreachable", GatewayError.offline)
    ])
    func errorMapping(path: String, expected: GatewayError) async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        try CryptoLayer.createDeviceKey(keychain: keychain)
        await #expect(throws: expected) {
            try await client(keychain).post(path, auth: .session(token: "tok"))
        }
    }

    @Test("A 204 with no body is success")
    func noContent() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        try CryptoLayer.createDeviceKey(keychain: keychain)
        try await client(keychain).post("/v1/empty-ok", auth: .session(token: "tok"))
    }
}

@Suite("Auth messages (no account enumeration)")
struct AuthMessagesTests {
    @Test("Every refusal on a screen reads the same, whatever the reason")
    func refusalsMatch() {
        for context in [AuthMessages.Context.signIn, .emailCode, .password, .authenticatorCode, .general] {
            let refused = AuthMessages.text(for: .unauthenticated, in: context)
            #expect(refused == AuthMessages.text(for: .server("validation_failed"), in: context))
        }
    }

    @Test("Offline and unavailable read the same")
    func offline() {
        #expect(AuthMessages.text(for: .offline, in: .signIn) == AuthMessages.text(for: .server("service_unavailable"), in: .signIn))
    }

    @Test("Unknown codes get a generic message, never the code itself")
    func unknownCode() {
        let text = AuthMessages.text(for: .server("internal_error"), in: .signIn)
        #expect(!text.contains("internal_error"))
        #expect(text == AuthMessages.text(for: .unexpected, in: .signIn))
    }
}

@Suite("App lock timing (DESIGN.md §5.3)")
struct AppLockPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_765_195_200)

    @Test("Under two minutes away: no PIN")
    func shortAbsence() {
        #expect(!AppLockPolicy.requiresUnlock(backgroundedAt: start, now: start.addingTimeInterval(119)))
    }

    @Test("Two minutes or more away: PIN")
    func longAbsence() {
        #expect(AppLockPolicy.requiresUnlock(backgroundedAt: start, now: start.addingTimeInterval(120)))
    }

    @Test("A clock moved backwards locks", .tags(.failClosed))
    func clockBackwards() {
        #expect(AppLockPolicy.requiresUnlock(backgroundedAt: start, now: start.addingTimeInterval(-1)))
    }

    @Test("Never backgrounded: no change")
    func neverBackgrounded() {
        #expect(!AppLockPolicy.requiresUnlock(backgroundedAt: nil, now: start))
    }
}

@MainActor
@Suite("App session states")
struct AppSessionTests {
    private func makeSession(_ keychain: Keychain) throws -> AppSession {
        let defaults = try #require(UserDefaults(suiteName: "test.\(UUID().uuidString)"))
        return AppSession(api: nil, keychain: keychain, defaults: defaults)
    }

    @Test("No token: signed out. Token without PIN: asks for one. Token with PIN: locked")
    func launchStates() throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        #expect(try makeSession(keychain).phase == .signedOut)
        try keychain.write(.sessionToken, Data("tok".utf8))
        #expect(try makeSession(keychain).phase == .needsPin)
        try CryptoLayer.setPin("482915", keychain: keychain)
        #expect(try makeSession(keychain).phase == .locked)
    }

    @Test("Sign-in, PIN, background for two minutes, unlock")
    func lockCycle() throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain)
        session.didSignIn(token: "tok")
        #expect(session.phase == .needsPin)
        try session.createPin("482915", enableFaceID: false)
        #expect(session.phase == .unlocked)

        let away = Date()
        session.didEnterBackground(at: away)
        session.didBecomeActive(at: away.addingTimeInterval(30))
        #expect(session.phase == .unlocked)
        session.didEnterBackground(at: away)
        session.didBecomeActive(at: away.addingTimeInterval(120))
        #expect(session.phase == .locked)

        #expect(session.unlock(pin: "000000") == .wrong(remaining: 4))
        #expect(session.phase == .locked)
        #expect(session.unlock(pin: "482915") == .correct)
        #expect(session.phase == .unlocked)
    }

    @Test("Too many wrong PINs sign out and wipe this phone", .tags(.failClosed))
    func lockoutWipes() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain)
        session.didSignIn(token: "tok")
        try session.createPin("482915", enableFaceID: false)
        try CryptoLayer.createDeviceKey(keychain: keychain)

        for _ in 1...5 { _ = session.unlock(pin: "000000") }
        for _ in 0..<100 where session.phase != .signedOut {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.phase == .signedOut)
        #expect(session.signedOutReason == .tooManyPinAttempts)
        #expect(session.sessionToken() == nil)
        #expect(!CryptoLayer.hasPin(keychain: keychain))
        #expect(!CryptoLayer.hasDeviceKey(keychain: keychain))
    }

    @Test("Sign-out removes every Keychain item")
    func signOutWipes() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain)
        session.didSignIn(token: "tok")
        try session.createPin("482915", enableFaceID: false)
        await session.signOut()
        #expect(session.phase == .signedOut)
        #expect(session.signedOutReason == .user)
        for item in Keychain.Item.allCases {
            #expect(try keychain.read(item) == nil)
        }
    }
}
