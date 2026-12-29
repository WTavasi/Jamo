import Foundation
import Testing
@testable import Jamo

// DESIGN.md §14.11 and threat model phase-2-hide-balances: the Home toggle lasts until the app
// locks, each unlock starts from the "hide when Jamo opens" setting, and signing out removes it.

@MainActor
@Suite("Hide balances")
struct HideBalancesTests {
    @Test("The toggle lasts until the app locks; each unlock starts from the setting")
    func togglePerUnlock() throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        #expect(!session.balancesHidden && !session.hideBalancesByDefault)

        session.balancesHidden = true
        session.lock()
        #expect(!session.balancesHidden, "Off by default, so the next unlock shows balances")
        _ = session.unlock(pin: "246813")

        session.setHideBalancesByDefault(true)
        #expect(session.balancesHidden)
        session.balancesHidden = false
        session.lock()
        _ = session.unlock(pin: "246813")
        #expect(session.balancesHidden, "Hidden again after unlocking")
    }

    @Test("The setting survives a restart and is removed on sign-out")
    func settingPersistsUntilSignOut() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let defaults = try #require(UserDefaults(suiteName: "test.\(UUID().uuidString)"))
        let first = AppSession(api: nil, keychain: keychain, defaults: defaults)
        first.setHideBalancesByDefault(true)

        let restarted = AppSession(api: nil, keychain: keychain, defaults: defaults)
        #expect(restarted.hideBalancesByDefault && restarted.balancesHidden)

        await restarted.signOut()
        #expect(!restarted.hideBalancesByDefault && !restarted.balancesHidden)
        #expect(defaults.object(forKey: "privacy.hideBalancesByDefault") == nil)
    }
}
