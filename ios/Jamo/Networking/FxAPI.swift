import Foundation

// The gateway's exchange rates (backend/src/common/contracts/fx.ts; threat model
// phase-2-display-currency). Rates are against USD: `perUsd` is how many units of the currency
// one US dollar buys. Not personal data; held in memory with the rest (ADR-0031).

nonisolated struct ExchangeRate: Equatable, Sendable {
    let perUsd: Decimal
    let source: String
    let asOf: Date
}

nonisolated struct ExchangeRates: Equatable, Sendable {
    /// Every currency with a rate except USD, which is always 1.
    let rates: [String: ExchangeRate]

    static let none = ExchangeRates(rates: [:])

    func perUsd(_ currency: String) -> Decimal? {
        currency == "USD" ? 1 : rates[currency]?.perUsd
    }
}

/// Exactly the server's form; anything unexpected fails the whole response (ADR-0010).
nonisolated struct ExchangeRatesPayload: Decodable, Sendable {
    let base: String
    let rates: [Entry]

    struct Entry: Decodable, Sendable {
        let currency: String
        let perUsd: String
        let source: String
        let asOf: Date
    }

    /// A plain positive decimal, as the server sends it.
    static let rate = #"^(?!0+(\.0+)?$)\d{1,16}(\.\d{1,12})?$"#

    func exchangeRates() throws(GatewayError) -> ExchangeRates {
        guard base == "USD" else { throw .unexpected }
        var rates: [String: ExchangeRate] = [:]
        for entry in self.rates {
            guard entry.currency.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil, entry.currency != "USD",
                  rates[entry.currency] == nil,
                  entry.perUsd.range(of: Self.rate, options: .regularExpression) != nil,
                  let perUsd = Decimal(string: entry.perUsd, locale: Locale(identifier: "en_US_POSIX")),
                  perUsd > 0,
                  entry.source.range(of: "^[a-z][a-z0-9-]{1,31}$", options: .regularExpression) != nil else { throw .unexpected }
            rates[entry.currency] = ExchangeRate(perUsd: perUsd, source: entry.source, asOf: entry.asOf)
        }
        return ExchangeRates(rates: rates)
    }
}

nonisolated struct DisplayCurrencyRequest: Encodable, Sendable { let displayCurrency: String }

extension AuthAPI {
    func exchangeRates(token: String) async throws(GatewayError) -> ExchangeRates {
        let payload: ExchangeRatesPayload = try await client.get("/v1/fx", auth: .session(token: token))
        return try payload.exchangeRates()
    }

    func setDisplayCurrency(token: String, _ code: String) async throws(GatewayError) -> Profile {
        try await client.post("/v1/me/display-currency", body: DisplayCurrencyRequest(displayCurrency: code), auth: .session(token: token))
    }
}
