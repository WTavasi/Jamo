import Foundation
import Testing
@testable import Jamo

/// An unlocked AppSession whose gateway is GatewayStub. `GatewayStub.freshToken` is a live session.
@MainActor
func unlockedSession(_ keychain: Keychain, token: String) throws -> AppSession {
    try CryptoLayer.createDeviceKey(keychain: keychain)
    try keychain.write(.sessionToken, Data(token.utf8))
    try CryptoLayer.setPin("246813", keychain: keychain)
    let client = GatewayClient(
        baseURL: try #require(URL(string: "https://gateway.test")),
        keychain: keychain,
        session: GatewayClient.makeSession(protocolClasses: [GatewayStub.self])
    )
    let defaults = try #require(UserDefaults(suiteName: "test.\(UUID().uuidString)"))
    let session = AppSession(api: AuthAPI(client: client), keychain: keychain, defaults: defaults)
    _ = session.unlock(pin: "246813")
    return session
}
