import Foundation
import Testing
@testable import Jamo

// Manual accounts on the phone: Money (ADR-0014), the Home total, the in-memory store and its
// clearing on lock and sign-out (ADR-0031), against GatewayStub.

@Suite("Money")
struct MoneyTests {
    private let english = Locale(identifier: "en_KE")
    private let french = Locale(identifier: "fr_FR")

    @Test("Parses what people type, in their own separators")
    func parsing() {
        #expect(Money.parse("12,500.50", currency: "KES", locale: english) == Money(minorUnits: 1_250_050, currency: "KES"))
        #expect(Money.parse("12500", currency: "KES", locale: english)?.minorUnits == 1_250_000)
        #expect(Money.parse("-300.5", currency: "KES", locale: english)?.minorUnits == -30_050)
        #expect(Money.parse(".75", currency: "USD", locale: english)?.minorUnits == 75)
        #expect(Money.parse("12 500,50", currency: "EUR", locale: french)?.minorUnits == 1_250_050)
        #expect(Money.parse("1500", currency: "JPY", locale: english)?.minorUnits == 1500)
        #expect(Money.parse("1.234", currency: "KWD", locale: english)?.minorUnits == 1234)
        #expect(Money.parse("0", currency: "KES", locale: english)?.minorUnits == 0)
    }

    @Test("Refuses anything that is not an exact amount", .tags(.failClosed))
    func refusals() {
        for text in ["", "-", ".", "1.234", "12a", "1e3", "1..2", "--5", "1.2.3", "١٢٣", "½", "9999999999999999999"] {
            #expect(Money.parse(text, currency: "KES", locale: english) == nil, "\(text)")
        }
        #expect(Money.parse("10.5", currency: "JPY", locale: english) == nil, "Yen has no decimals")
    }

    @Test("Adds only the same currency, and never overflows silently", .tags(.failClosed))
    func adding() throws {
        let kes = Money(minorUnits: 100, currency: "KES")
        #expect(try kes.adding(Money(minorUnits: -30, currency: "KES")).minorUnits == 70)
        #expect(throws: Money.Problem.currencyMismatch) { try kes.adding(Money(minorUnits: 1, currency: "USD")) }
        #expect(throws: Money.Problem.overflow) { try Money(minorUnits: .max, currency: "KES").adding(kes) }
    }

    @Test("Wire format is exact; anything else is refused", .tags(.failClosed))
    func wire() {
        #expect(Money(wireMinorUnits: "-999999999999999999", currency: "KES")?.minorUnits == -999_999_999_999_999_999)
        #expect(Money(minorUnits: 125_005_000, currency: "KES").wireMinorUnits == "125005000")
        for text in ["1.5", "1e3", "", " 1", "1234567890123456789", "+1"] {
            #expect(Money(wireMinorUnits: text, currency: "KES") == nil, "\(text)")
        }
        #expect(Money(wireMinorUnits: "1", currency: "kes") == nil)
    }

    @Test("Formats exactly, and round-trips through the edit field")
    func formatting() {
        let money = Money(minorUnits: 125_005_050, currency: "KES")
        #expect(money.formatted(locale: english).contains("1,250,050.50"))
        #expect(money.editableText(locale: english) == "1250050.50")
        #expect(Money(minorUnits: -5, currency: "KES").editableText(locale: english) == "-0.05")
        #expect(Money(minorUnits: 1500, currency: "JPY").editableText(locale: english) == "1500")
        for value: Int64 in [0, 1, -1, 99, 100, 123_456_789, -987_654_321] {
            let original = Money(minorUnits: value, currency: "KES")
            #expect(Money.parse(original.editableText(locale: french), currency: "KES", locale: french) == original)
        }
    }
}

@MainActor
@Suite("Accounts")
struct AccountsTests {
    private func account(_ id: String, _ minor: Int64, _ currency: String) -> Account {
        Account(id: id, kind: .bank, name: id, balance: Money(minorUnits: minor, currency: currency), balanceAt: .now)
    }

    @Test("Home adds only the display currency and names the others")
    func summary() {
        #expect(AccountsSummary.make([], displayCurrency: "KES") == .empty)
        let mixed = [account("a", 1000, "KES"), account("b", -250, "KES"), account("c", 5, "USD"), account("d", 7, "EUR")]
        let expected = AccountsSummary.total(Money(minorUnits: 750, currency: "KES"), excluded: ["EUR", "USD"])
        #expect(AccountsSummary.make(mixed, displayCurrency: "KES") == expected)
        #expect(AccountsSummary.make([account("c", 5, "USD")], displayCurrency: "KES") == .total(.zero("KES"), excluded: ["USD"]))
    }

    @Test("A total too large to add up is unavailable, not wrong", .tags(.failClosed))
    func overflowTotal() {
        let huge = [account("a", .max, "KES"), account("b", 1, "KES")]
        #expect(AccountsSummary.make(huge, displayCurrency: "KES") == .unavailable)
    }

    @Test("Names give two-letter tiles")
    func initials() {
        #expect(AccountRow.initials("M-Pesa") == "MP")
        #expect(AccountRow.initials("Equity Bank") == "EB")
        #expect(AccountRow.initials("KCB") == "KC")
    }

    @Test("Account names follow the server's rule")
    func names() {
        for name in ["M-Pesa", "Mama's Chama", "KCB 1234", "Stanbic (USD)"] { #expect(AccountForm.isValidName(name)) }
        for name in ["", " lead", "<script>", String(repeating: "x", count: 61), "tab\there"] { #expect(!AccountForm.isValidName(name)) }
    }

    // MARK: Store

    private func makeSession(_ keychain: Keychain, token: String) throws -> AppSession {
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

    @Test("Loads, adds, changes and removes through the gateway")
    func storeRoundTrip() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain, token: GatewayStub.freshToken)

        await session.accounts.loadIfNeeded()
        #expect(session.accounts.state == .loaded)
        #expect(session.accounts.accounts.map(\.balance) == [Money(minorUnits: 125_005_000, currency: "KES")])

        #expect(await session.accounts.add(NewAccountRequest(kind: .bank, name: "KCB", currency: "USD", balanceMinor: "-50")) == nil)
        #expect(session.accounts.accounts.last?.balance == Money(minorUnits: -50, currency: "USD"))

        #expect(await session.accounts.change(AccountChangeRequest(id: "a1", balanceMinor: "99")) == nil)
        #expect(session.accounts.accounts.first?.balance.minorUnits == 99)

        #expect(await session.accounts.remove(id: "a1") == nil)
        #expect(session.accounts.accounts.map(\.id) == ["a2"])
    }

    @Test("An account removed elsewhere says so and refreshes the list")
    func removedElsewhere() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain, token: GatewayStub.freshToken)

        let message = await session.accounts.remove(id: "gone")
        #expect(message == AccountsStore.message(for: .server("not_found")))
        #expect(session.accounts.state == .loaded)
    }

    @Test("Locking and signing out forget every account (ADR-0031)")
    func clearedOnLockAndSignOut() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain, token: GatewayStub.freshToken)

        await session.accounts.loadIfNeeded()
        #expect(!session.accounts.accounts.isEmpty)
        session.lock()
        #expect(session.phase == .locked)
        #expect(session.accounts.accounts.isEmpty)
        #expect(session.accounts.state == .idle)

        _ = session.unlock(pin: "246813")
        await session.accounts.loadIfNeeded()
        #expect(!session.accounts.accounts.isEmpty)
        await session.signOut()
        #expect(session.accounts.accounts.isEmpty)
    }

    @Test("A session the server has ended signs out and clears accounts", .tags(.failClosed))
    func endedSession() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try makeSession(keychain, token: "ended-token")

        await session.accounts.loadIfNeeded()
        #expect(session.phase == .signedOut)
        #expect(session.accounts.accounts.isEmpty)
    }
}
