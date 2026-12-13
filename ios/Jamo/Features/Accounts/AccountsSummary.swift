import Foundation

/// The Home total (ADR-0014, no exchange rates yet): accounts in the display currency are added
/// up exactly; accounts in other currencies are left out and named, never converted or guessed.
nonisolated enum AccountsSummary: Equatable {
    /// No accounts at all.
    case empty
    /// The sum in the display currency, and the other currencies held, alphabetically.
    case total(Money, excluded: [String])
    /// The sum does not fit in 64 bits; shown as unavailable rather than wrong (fail closed).
    case unavailable

    static func make(_ accounts: [Account], displayCurrency: String) -> AccountsSummary {
        guard !accounts.isEmpty else { return .empty }
        var total = Money.zero(displayCurrency)
        var excluded = Set<String>()
        for account in accounts {
            guard account.balance.currency == displayCurrency else {
                excluded.insert(account.balance.currency)
                continue
            }
            do {
                total = try total.adding(account.balance)
            } catch {
                return .unavailable
            }
        }
        return .total(total, excluded: excluded.sorted())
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
