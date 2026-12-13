import Foundation

/// The Home total (ADR-0014): balances are added up exactly per currency, then each sum is
/// converted once into the display currency. A currency without a rate is left out and named,
/// never guessed.
nonisolated enum AccountsSummary: Equatable {
    /// No accounts at all.
    case empty
    case total(ConvertedTotal)
    /// A sum does not fit in 64 bits; shown as unavailable rather than wrong (fail closed).
    case unavailable

    static func make(_ accounts: [Account], displayCurrency: String, rates: ExchangeRates) -> AccountsSummary {
        guard !accounts.isEmpty else { return .empty }
        var sums: [String: Money] = [:]
        do {
            for account in accounts {
                let currency = account.balance.currency
                sums[currency] = try (sums[currency] ?? .zero(currency)).adding(account.balance)
            }
            return .total(try ConvertedTotal.make(sums, into: displayCurrency, rates: rates))
        } catch {
            return .unavailable
        }
    }
}

extension AccountKind {
    var title: LocalizedStringResource {
        switch self {
        case .bank: "Bank"
        case .mobileMoney: "Mobile money"
        case .sacco: "SACCO"
        case .chama: "Chama"
        case .investment: "Investment"
        case .other: "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .bank: "building.columns"
        case .mobileMoney: "iphone.gen3"
        case .sacco: "person.3"
        case .chama: "person.2.circle"
        case .investment: "chart.line.uptrend.xyaxis"
        case .other: "wallet.bifold"
        }
    }
}
