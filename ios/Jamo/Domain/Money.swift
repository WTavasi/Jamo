import Foundation

/// ADR-0014: an amount is a whole number of minor units (cents, for example) plus an ISO 4217
/// code. Never `Double`. Adding two currencies is an error, and so is overflow.
nonisolated struct Money: Equatable, Hashable, Sendable {
    let minorUnits: Int64
    let currency: String

    enum Problem: Error, Equatable {
        case currencyMismatch
        case overflow
    }

    static func zero(_ currency: String) -> Money { Money(minorUnits: 0, currency: currency) }

    func adding(_ other: Money) throws(Problem) -> Money {
        guard other.currency == currency else { throw .currencyMismatch }
        let (sum, overflow) = minorUnits.addingReportingOverflow(other.minorUnits)
        guard !overflow else { throw .overflow }
        return Money(minorUnits: sum, currency: currency)
    }

    /// Digits after the decimal point for this currency (KES 2, JPY 0, KWD 3), from the
    /// platform's ISO 4217 data.
    static func fractionDigits(for currency: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.maximumFractionDigits
    }

    /// The exact value in major units, for the platform's currency formatter. `Decimal` is
    /// base 10, so this never rounds.
    var decimalValue: Decimal {
        Decimal(minorUnits) / pow(10, Self.fractionDigits(for: currency))
    }

    func formatted(locale: Locale = .current) -> String {
        decimalValue.formatted(.currency(code: currency).locale(locale))
    }

    // MARK: Wire format

    /// The server's form: a decimal string of minor units (ADR-0014), so nothing rounds it.
    var wireMinorUnits: String { String(minorUnits) }

    /// Exactly the server's form, or nil (the response then fails as a whole).
    init?(wireMinorUnits text: String, currency: String) {
        guard text.range(of: #"^-?\d{1,18}$"#, options: .regularExpression) != nil,
              currency.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil,
              let value = Int64(text) else { return nil }
        self.init(minorUnits: value, currency: currency)
    }

    init(minorUnits: Int64, currency: String) {
        self.minorUnits = minorUnits
        self.currency = currency
    }

    // MARK: Typing an amount

    /// What a person typed, such as "12,500.50" or "-300", in their locale's separators. Nil if
    /// it is not a plain number, has more decimals than the currency allows, or exceeds 18 digits.
    static func parse(_ text: String, currency: String, locale: Locale = .current) -> Money? {
        let decimalSeparator = locale.decimalSeparator ?? "."
        let groupingSeparator = locale.groupingSeparator ?? ","
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for separator in [groupingSeparator, " ", "\u{00A0}", "\u{202F}"] where separator != decimalSeparator {
            cleaned = cleaned.replacingOccurrences(of: separator, with: "")
        }
        cleaned = cleaned.replacingOccurrences(of: "\u{2212}", with: "-")
        let parts = cleaned.split(separator: Character(decimalSeparator), omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first else { return nil }

        let negative = whole.hasPrefix("-")
        let wholeDigits = negative ? whole.dropFirst() : whole[...]
        let fraction = parts.count == 2 ? parts[1] : ""
        let digits = fractionDigits(for: currency)
        guard !wholeDigits.isEmpty || !fraction.isEmpty,
              wholeDigits.allSatisfy(\.isASCIIDigit), fraction.allSatisfy(\.isASCIIDigit),
              fraction.count <= digits else { return nil }

        let padded = String(fraction) + String(repeating: "0", count: digits - fraction.count)
        let minor = (String(wholeDigits) + padded).drop { $0 == "0" }
        guard minor.count <= 18 else { return nil }
        guard let value = Int64(minor.isEmpty ? "0" : String(minor)) else { return nil }
        return Money(minorUnits: negative ? -value : value, currency: currency)
    }

    /// The amount as someone would type it back in: digits and the locale's decimal separator,
    /// no grouping or symbol. For pre-filling an edit field.
    func editableText(locale: Locale = .current) -> String {
        let digits = Self.fractionDigits(for: currency)
        let magnitude = minorUnits.magnitude
        var divisor: UInt64 = 1
        for _ in 0..<digits { divisor *= 10 }
        let whole = String(magnitude / divisor)
        let sign = minorUnits < 0 ? "-" : ""
        guard digits > 0 else { return sign + whole }
        let fraction = String(magnitude % divisor)
        let paddedFraction = String(repeating: "0", count: digits - fraction.count) + fraction
        return sign + whole + (locale.decimalSeparator ?? ".") + paddedFraction
    }
}

nonisolated extension Character {
    /// 0–9 only: `isNumber` would also accept other scripts' digits and fractions.
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
