import Foundation
import Testing
@testable import Jamo

// ADR-0014 and threat model phase-2-display-currency: exact per-currency sums converted once
// with Decimal and banker's rounding; missing, bad or too-large conversions leave that currency
// out and say so; rates older than a day are flagged; rates from the server must be exact.

@MainActor
@Suite("Display currency and exchange rates")
struct CurrencyTests {
    private let asOf = Date(timeIntervalSince1970: 1_797_141_600) // 2026-12-13T06:00Z
    private var rates: ExchangeRates {
        ExchangeRates(rates: [
            "KES": ExchangeRate(perUsd: dec("129.25"), source: "fixture", asOf: asOf),
            "EUR": ExchangeRate(perUsd: dec("0.95"), source: "fixture", asOf: asOf),
            "JPY": ExchangeRate(perUsd: 150, source: "fixture", asOf: asOf),
            "KWD": ExchangeRate(perUsd: dec("0.307"), source: "fixture", asOf: asOf)
        ])
    }

    private func money(_ minor: Int64, _ currency: String) -> Money { Money(minorUnits: minor, currency: currency) }

    /// A test rate; an unreadable one would be 0, which converts nothing.
    private func dec(_ text: String) -> Decimal { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) ?? 0 }

    @Test("Converts through USD with banker's rounding, across minor-unit sizes")
    func conversion() {
        #expect(money(10_000, "USD").converted(to: "KES", rates: rates) == money(1_292_500, "KES"))
        #expect(money(1_292_500, "KES").converted(to: "USD", rates: rates) == money(10_000, "USD"))
        // JPY has no minor units; KWD has three.
        #expect(money(100, "USD").converted(to: "JPY", rates: rates) == money(150, "JPY"))
        #expect(money(150, "JPY").converted(to: "USD", rates: rates) == money(100, "USD"))
        #expect(money(100, "USD").converted(to: "KWD", rates: rates) == money(307, "KWD"))
        // 1 cent in KES is 0.0077 US cents: rounds to 0. Half-way rounds to even.
        #expect(money(1, "KES").converted(to: "USD", rates: rates) == money(0, "USD"))
        let half = ExchangeRates(rates: ["GBP": ExchangeRate(perUsd: dec("0.5"), source: "fixture", asOf: asOf)])
        #expect(money(1, "USD").converted(to: "GBP", rates: half)?.minorUnits == 0, "0.5 pence to even, 0")
        #expect(money(-3, "USD").converted(to: "GBP", rates: half)?.minorUnits == -2, "-1.5 pence to even, -2")
        #expect(money(5, "KES").converted(to: "KES", rates: .none) == money(5, "KES"))
    }

    @Test("No rate or too large to convert gives nothing, never a guess", .tags(.failClosed))
    func conversionFailsClosed() {
        #expect(money(100, "TZS").converted(to: "KES", rates: rates) == nil)
        #expect(money(100, "USD").converted(to: "KES", rates: .none) == nil)
        #expect(money(999_999_999_999_999_999, "USD").converted(to: "KES", rates: rates) == nil)
    }

    @Test("Totals add each currency exactly, convert it once, and name what was left out")
    func totals() throws {
        let accounts = [
            Account(id: "a", kind: .bank, name: "a", balance: money(100_000, "KES"), balanceAt: .now),
            Account(id: "b", kind: .bank, name: "b", balance: money(10_000, "USD"), balanceAt: .now),
            Account(id: "c", kind: .bank, name: "c", balance: money(5_000, "TZS"), balanceAt: .now)
        ]
        guard case let .total(total) = AccountsSummary.make(accounts, displayCurrency: "KES", rates: rates) else {
            Issue.record("expected a total")
            return
        }
        #expect(total.total == money(1_392_500, "KES"))
        #expect(total.converted == ["USD"] && total.excluded == ["TZS"])
        #expect(total.isApproximate && total.formattedTotal.hasPrefix("≈"))
        #expect(total.rates.map(\.source) == ["fixture"])
        let note = try #require(total.note(now: asOf.addingTimeInterval(3600)))
        #expect(note.contains("USD") && note.contains("test rates") && note.contains("TZS"))
        #expect(!note.contains("over a day old"))
    }

    @Test("Rates older than 24 hours are flagged")
    func staleRates() throws {
        let total = try ConvertedTotal.make(["USD": money(100, "USD")], into: "KES", rates: rates)
        #expect(!total.isStale(now: asOf.addingTimeInterval(23 * 3600)))
        #expect(total.isStale(now: asOf.addingTimeInterval(25 * 3600)))
        #expect(try #require(total.note(now: asOf.addingTimeInterval(25 * 3600))).contains("over a day old"))
        let plain = try ConvertedTotal.make(["KES": money(100, "KES")], into: "KES", rates: rates)
        #expect(plain.note() == nil && !plain.formattedTotal.hasPrefix("≈"))
    }

    @Test("Spending converts per currency, and its chart matches its total")
    func spending() throws {
        let start = asOf.addingTimeInterval(-86_400)
        func spend(_ minor: Int64, _ currency: String, _ category: TransactionCategory) -> Transaction {
            Transaction(
                id: UUID().uuidString, accountId: "a", amount: money(minor, currency),
                description: "x", counterparty: nil, category: category, postedAt: asOf
            )
        }
        let items = [spend(-1_000, "USD", .food), spend(-100_000, "KES", .food), spend(-500, "TZS", .transport)]
        let summary = try #require(SpendingSummary.make(items, since: start, displayCurrency: "KES", rates: rates))
        #expect(summary.total == money(229_250, "KES"))
        #expect(summary.byCategory.map(\.category) == [.food])
        #expect(summary.byCategory.first?.amount == money(229_250, "KES"))
        #expect(summary.excluded == ["TZS"])
    }

    @Test("Rates from the server must be exact; anything odd fails the response", .tags(.failClosed))
    func decoding() throws {
        func decode(_ json: String) -> ExchangeRates? {
            guard let payload = try? GatewayClient.decoder.decode(ExchangeRatesPayload.self, from: Data(json.utf8)) else { return nil }
            return try? payload.exchangeRates()
        }
        let good = try #require(decode(GatewayStub.ratesJSON))
        #expect(good.perUsd("KES") == Decimal(string: "129.25") && good.perUsd("USD") == 1)
        for (bad, why) in [
            ("129.25", "1.29e2"), ("129.25", "-129.25"), ("129.25", "0"), ("129.25", " 129.25"),
            ("\"KES\"", "\"kes\""), ("\"KES\"", "\"USD\""), ("\"base\":\"USD\"", "\"base\":\"EUR\""), ("\"EUR\"", "\"KES\"")
        ] {
            #expect(decode(GatewayStub.ratesJSON.replacingOccurrences(of: bad, with: why)) == nil, "\(why)")
        }
    }

    @Test("Changing the display currency updates the profile; lock forgets the rates")
    func changeAndClear() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        #expect(await session.setDisplayCurrency("USD") == nil)
        #expect(session.profile?.displayCurrency == "USD")
        #expect(await session.setDisplayCurrency("ABC") != nil)
        #expect(session.profile?.displayCurrency == "USD")

        await session.rates.loadIfNeeded()
        #expect(session.rates.rates.perUsd("KES") != nil)
        session.lock()
        #expect(session.rates.rates == .none && session.rates.state == .idle)
    }
}
