import Foundation
import Testing
@testable import Jamo

// Manual transactions on the phone: the "Spent" sum, wire formats that fail closed, the store
// keeping account balances in step, and clearing on lock and sign-out (ADR-0031).

@MainActor
@Suite("Transactions")
struct TransactionsTests {
    private let monthStart = Date(timeIntervalSince1970: 1_764_547_200) // 2025-12-01T00:00:00Z

    private func spend(
        _ minor: Int64, _ currency: String = "KES", _ category: TransactionCategory = .food, daysIn: Double = 3
    ) -> Transaction {
        Transaction(
            id: UUID().uuidString, accountId: "a1", amount: Money(minorUnits: minor, currency: currency),
            description: "x", counterparty: nil, category: category, postedAt: monthStart.addingTimeInterval(daysIn * 86_400)
        )
    }

    @Test("Spent counts money out this month in the display currency, by category")
    func spending() throws {
        let items = [
            spend(-2500), spend(-1000, "KES", .transport), spend(-500), spend(10_000, "KES", .income),
            spend(-7000, "KES", .transfer), spend(-300, "USD"), spend(-9999, daysIn: -2)
        ]
        let summary = try #require(SpendingSummary.make(items, since: monthStart, displayCurrency: "KES", rates: .none))
        #expect(summary.total == Money(minorUnits: 4000, currency: "KES"))
        #expect(summary.byCategory.map(\.category) == [.food, .transport])
        #expect(summary.byCategory.first?.amount.minorUnits == 3000)
        #expect(summary.excluded == ["USD"])
    }

    @Test("A spending total too large to add up is unavailable, not wrong", .tags(.failClosed))
    func spendingOverflow() {
        // Ten of the largest amounts pass Int64.max.
        let items = (0..<10).map { _ in spend(-999_999_999_999_999_999) }
        #expect(SpendingSummary.make(items, since: monthStart, displayCurrency: "KES", rates: .none) == nil)
    }

    @Test("A transaction the server sends must be exact and known", .tags(.failClosed))
    func decoding() throws {
        func decode(_ json: String) -> Transaction? {
            guard let payload = try? GatewayClient.decoder.decode(TransactionPayload.self, from: Data(json.utf8)) else { return nil }
            return try? payload.transaction()
        }
        #expect(decode(GatewayStub.lunchJSON)?.amount == Money(minorUnits: -2500, currency: "KES"))
        #expect(decode(GatewayStub.lunchJSON.replacingOccurrences(of: "\"-2500\"", with: "-2500")) == nil, "a JSON number")
        #expect(decode(GatewayStub.lunchJSON.replacingOccurrences(of: "\"-2500\"", with: "\"0\"")) == nil, "zero")
        #expect(decode(GatewayStub.lunchJSON.replacingOccurrences(of: "\"-2500\"", with: "\"-25.00\"")) == nil, "a decimal")
        #expect(decode(GatewayStub.lunchJSON.replacingOccurrences(of: "food", with: "crypto")) == nil, "an unknown category")
    }

    @Test("A change sends only what changed, and an explicit null to clear the counterparty")
    func changeEncoding() throws {
        var change = TransactionChangeRequest(id: "t1")
        #expect(change.isEmpty)
        change.clearCounterparty = true
        let json = try #require(String(bytes: JSONEncoder().encode(change), encoding: .utf8))
        #expect(json.contains(#""counterparty":null"#))
        #expect(!json.contains("amountMinor"))
        let new = NewTransactionRequest(
            accountId: "a1", amountMinor: "-1", description: "x", counterparty: nil, category: .fees, postedAt: "p"
        )
        #expect(try #require(String(bytes: JSONEncoder().encode(new), encoding: .utf8)).contains("counterparty") == false)
    }

    @Test("Text follows the server's rules, counted as the server counts")
    func textRules() {
        #expect(TransactionForm.isValidText("Lunch @ Java – 2 people 🍛", max: 100))
        #expect(!TransactionForm.isValidText("Fare\u{0000}", max: 100))
        #expect(!TransactionForm.isValidText("Fare\u{202E}gnp", max: 100))
        // 50 flags are 50 characters to Swift but 200 UTF-16 units to the server.
        #expect(!TransactionForm.isValidText(String(repeating: "🇰🇪", count: 50), max: 100))
    }

    @Test("Adding, changing and removing keep the account's balance in step")
    func storeRoundTrip() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        await session.accounts.loadIfNeeded()
        await session.transactions.loadIfNeeded()
        #expect(session.transactions.transactions.map(\.description) == ["Lunch"])

        let new = NewTransactionRequest(
            accountId: "a1", amountMinor: "-2500", description: "Fare", counterparty: nil,
            category: .transport, postedAt: "2026-12-12T18:00:00Z"
        )
        #expect(await session.transactions.add(new) == nil)
        #expect(session.transactions.transactions.map(\.description) == ["Fare", "Lunch"], "newest first")
        #expect(session.accounts.accounts.first?.balance.minorUnits == 124_980_000)

        var change = TransactionChangeRequest(id: "t1")
        change.clearCounterparty = true
        #expect(await session.transactions.change(change) == nil)
        #expect(session.transactions.transactions.first { $0.id == "t1" }?.category == .entertainment)

        #expect(await session.transactions.remove(id: "t1") == nil)
        #expect(session.transactions.transactions.map(\.id) == ["t2"])
        #expect(session.accounts.accounts.first?.balance.minorUnits == 125_005_000)
    }

    @Test("Removing an account drops its transactions")
    func accountRemoval() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        await session.accounts.loadIfNeeded()
        await session.transactions.loadIfNeeded()
        #expect(await session.accounts.remove(id: "a1") == nil)
        #expect(session.transactions.transactions.isEmpty)
    }

    @Test("Locking and signing out forget every transaction (ADR-0031)")
    func clearedOnLockAndSignOut() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        await session.transactions.loadIfNeeded()
        #expect(!session.transactions.transactions.isEmpty)
        session.lock()
        #expect(session.transactions.transactions.isEmpty)
        #expect(session.transactions.state == .idle)

        _ = session.unlock(pin: "246813")
        await session.transactions.loadIfNeeded()
        #expect(!session.transactions.transactions.isEmpty)
        await session.signOut()
        #expect(session.transactions.transactions.isEmpty)
    }
}
