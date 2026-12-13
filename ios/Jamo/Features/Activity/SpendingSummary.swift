import Foundation

/// Home's "Spent" and Activity's chart: money out this month in the display currency, by
/// category. Transfers between the user's own accounts are not spending. Other currencies are
/// left out and named (ADR-0014, no rates yet). Exact integer sums; an overflow is unavailable.
nonisolated struct SpendingSummary: Equatable {
    /// Positive amount spent, in the display currency.
    let total: Money
    /// Largest first; only categories with spending.
    let byCategory: [CategorySpend]
    let excluded: [String]

    struct CategorySpend: Equatable, Identifiable {
        let category: TransactionCategory
        let amount: Money
        var id: TransactionCategory { category }
    }

    static func make(_ transactions: [Transaction], since start: Date, displayCurrency: String) -> SpendingSummary? {
        var totals: [TransactionCategory: Money] = [:]
        var total = Money.zero(displayCurrency)
        var excluded = Set<String>()
        for transaction in transactions where transaction.postedAt >= start && transaction.amount.minorUnits < 0 {
            guard transaction.category != .transfer else { continue }
            guard transaction.amount.currency == displayCurrency else {
                excluded.insert(transaction.amount.currency)
                continue
            }
            // Negating Int64.min overflows; Money's own check covers the sums.
            guard transaction.amount.minorUnits != .min else { return nil }
            let spent = Money(minorUnits: -transaction.amount.minorUnits, currency: displayCurrency)
            do {
                total = try total.adding(spent)
                totals[transaction.category] = try (totals[transaction.category] ?? .zero(displayCurrency)).adding(spent)
            } catch {
                return nil
            }
        }
        let byCategory = totals
            .map { CategorySpend(category: $0.key, amount: $0.value) }
            .sorted { lhs, rhs in
                lhs.amount.minorUnits != rhs.amount.minorUnits
                    ? lhs.amount.minorUnits > rhs.amount.minorUnits
                    : lhs.category.rawValue < rhs.category.rawValue
            }
        return SpendingSummary(total: total, byCategory: byCategory, excluded: excluded.sorted())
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
