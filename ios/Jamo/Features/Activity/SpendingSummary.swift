import Foundation

/// Home's "Spent" and Activity's chart: money out this month in the display currency, by
/// category. Transfers between the user's own accounts are not spending. Exact sums per
/// currency, each converted once (ADR-0014); a currency without a rate is left out and named.
/// An overflow is unavailable.
nonisolated struct SpendingSummary: Equatable {
    /// Positive amount spent, in the display currency.
    let total: Money
    /// Largest first; only categories with spending.
    let byCategory: [CategorySpend]
    /// How the total was reached: converted currencies, left-out currencies, rates used.
    let basis: ConvertedTotal
    var excluded: [String] { basis.excluded }

    struct CategorySpend: Equatable, Identifiable {
        let category: TransactionCategory
        let amount: Money
        var id: TransactionCategory { category }
    }

    static func make(
        _ transactions: [Transaction], since start: Date, displayCurrency: String, rates: ExchangeRates
    ) -> SpendingSummary? {
        var sums: [String: Money] = [:]
        var byCurrency: [TransactionCategory: [String: Money]] = [:]
        for transaction in transactions where transaction.postedAt >= start && transaction.amount.minorUnits < 0 {
            guard transaction.category != .transfer else { continue }
            // Negating Int64.min overflows; Money's own check covers the sums.
            guard transaction.amount.minorUnits != .min else { return nil }
            let currency = transaction.amount.currency
            let spent = Money(minorUnits: -transaction.amount.minorUnits, currency: currency)
            do {
                sums[currency] = try (sums[currency] ?? .zero(currency)).adding(spent)
                byCurrency[transaction.category, default: [:]][currency] =
                    try (byCurrency[transaction.category]?[currency] ?? .zero(currency)).adding(spent)
            } catch {
                return nil
            }
        }
        guard let basis = try? ConvertedTotal.make(sums, into: displayCurrency, rates: rates) else { return nil }
        var totals: [TransactionCategory: Money] = [:]
        for (category, amounts) in byCurrency {
            // Only the currencies the total included, so the chart and the total agree.
            let included = amounts.filter { !basis.excluded.contains($0.key) }
            guard !included.isEmpty else { continue }
            guard let converted = try? ConvertedTotal.make(included, into: displayCurrency, rates: rates),
                  converted.excluded.isEmpty else { return nil }
            totals[category] = converted.total
        }
        let byCategory = totals
            .map { CategorySpend(category: $0.key, amount: $0.value) }
            .sorted { lhs, rhs in
                lhs.amount.minorUnits != rhs.amount.minorUnits
                    ? lhs.amount.minorUnits > rhs.amount.minorUnits
                    : lhs.category.rawValue < rhs.category.rawValue
            }
        return SpendingSummary(total: basis.total, byCategory: byCategory, basis: basis)
    }
}

extension TransactionCategory {
    var title: LocalizedStringResource {
        switch self {
        case .food: "Food and drink"
        case .transport: "Transport"
        case .housing: "Rent and housing"
        case .bills: "Bills and utilities"
        case .shopping: "Shopping"
        case .health: "Health"
        case .education: "Education"
        case .entertainment: "Entertainment"
        case .family: "Family and support"
        case .savings: "Savings and investing"
        case .income: "Income"
        case .transfer: "Transfer between my accounts"
        case .fees: "Fees and charges"
        case .other: "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .food: "fork.knife"
        case .transport: "bus"
        case .housing: "house"
        case .bills: "bolt"
        case .shopping: "bag"
        case .health: "cross.case"
        case .education: "book"
        case .entertainment: "film"
        case .family: "figure.2.and.child.holdinghands"
        case .savings: "banknote"
        case .income: "arrow.down.circle"
        case .transfer: "arrow.left.arrow.right"
        case .fees: "percent"
        case .other: "square.grid.2x2"
        }
    }
}
