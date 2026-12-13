import Foundation

// ADR-0014: conversion uses `Decimal` with banker's rounding and a dated rate. Amounts are
// first added up exactly in their own currency, then each sum is converted once.

extension Money {
    /// This amount in `currency`, rounded half-to-even to its minor units, or nil if there is no
    /// rate or the result would not fit 18 digits (that currency is then left out, ADR-0010).
    func converted(to currency: String, rates: ExchangeRates) -> Money? {
        guard currency != self.currency else { return self }
        guard let source = rates.perUsd(self.currency), let target = rates.perUsd(currency), source > 0, target > 0 else { return nil }
        let shift = Self.fractionDigits(for: currency) - Self.fractionDigits(for: self.currency)
        var value = Decimal(minorUnits) * target / source
        if shift > 0 { value *= pow(10, shift) } else if shift < 0 { value /= pow(10, -shift) }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .bankers)
        let digits = NSDecimalNumber(decimal: rounded).stringValue
        guard digits.range(of: #"^-?\d{1,18}$"#, options: .regularExpression) != nil, let minor = Int64(digits) else { return nil }
        return Money(minorUnits: minor, currency: currency)
    }
}

/// A total in the display currency: amounts already in it, plus others converted where a rate
/// exists. Converted totals are approximate ("≈") and say which rates they used.
nonisolated struct ConvertedTotal: Equatable {
    let total: Money
    /// Other currencies included through a rate, alphabetically.
    let converted: [String]
    /// Currencies left out: no rate, or too large to convert.
    let excluded: [String]
    /// The rates used, for showing their source and age.
    let rates: [ExchangeRate]

    var isApproximate: Bool { !converted.isEmpty }

    var oldestRate: Date? { rates.map(\.asOf).min() }

    /// A rate older than 24 hours is flagged (ADR-0014).
    func isStale(now: Date = .now) -> Bool {
        guard let oldest = oldestRate else { return false }
        return now.timeIntervalSince(oldest) > 24 * 60 * 60
    }

    /// `sums` holds one exact sum per currency. Throws `.overflow` if the total does not fit.
    static func make(_ sums: [String: Money], into currency: String, rates: ExchangeRates) throws(Money.Problem) -> ConvertedTotal {
        var total = Money.zero(currency)
        var converted: [String] = []
        var excluded: [String] = []
        var used: [ExchangeRate] = []
        for (code, sum) in sums.sorted(by: { $0.key < $1.key }) {
            guard let value = sum.converted(to: currency, rates: rates) else {
                excluded.append(code)
                continue
            }
            total = try total.adding(value)
            guard code != currency else { continue }
            converted.append(code)
            for side in [code, currency] where side != "USD" {
                if let rate = rates.rates[side], !used.contains(rate) { used.append(rate) }
            }
        }
        return ConvertedTotal(total: total, converted: converted, excluded: excluded, rates: used)
    }

    /// "1 USD = 129.25 KES", for showing the rate next to a converted amount.
    static func rateText(from source: String, to target: String, rates: ExchangeRates) -> String? {
        guard source != target, let sourceRate = rates.perUsd(source), let targetRate = rates.perUsd(target) else { return nil }
        var value = targetRate / sourceRate
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 6, .bankers)
        let shown = rounded.formatted(.number.precision(.significantDigits(1...6)))
        return "1 \(source) = \(shown) \(target)"
    }
}

extension ExchangeRate {
    /// The source as shown to people; "fixture" marks local test rates.
    var sourceTitle: String {
        source == "fixture" ? String(localized: "test rates") : source
    }
}

extension ConvertedTotal {
    /// What a reader needs to trust the figure: which currencies were converted, at whose rates
    /// and how old, and which were left out. Nil when nothing was converted or left out.
    func note(now: Date = .now) -> String? {
        var parts: [String] = []
        if isApproximate, let oldest = oldestRate {
            let sources = Set(rates.map(\.sourceTitle)).sorted().formatted(.list(type: .and))
            let age = oldest.formatted(.relative(presentation: .named, unitsStyle: .wide))
            parts.append(String(localized: "Includes \(converted.formatted(.list(type: .and))) converted at \(sources) from \(age)."))
            if isStale(now: now) { parts.append(String(localized: "These rates are over a day old.")) }
        }
        if !excluded.isEmpty {
            parts.append(String(localized: "Not included: \(excluded.formatted(.list(type: .and))), no exchange rate yet."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The total as shown: "≈" in front when any part was converted.
    var formattedTotal: String {
        isApproximate ? "≈ \(total.formatted())" : total.formatted()
    }
}
