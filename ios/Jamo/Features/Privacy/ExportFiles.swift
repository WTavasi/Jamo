import Foundation

nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv, json

    var id: Self { self }
}

/// Turns an export into file contents. Amounts are exact decimals in the currency's own scale,
/// the one the person typed them in (ADR-0014); never `Double`.
nonisolated enum ExportFiles {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func amount(_ money: Money) -> String { money.editableText(locale: posix) }

    /// Named with the day where the person is, not the UTC day.
    static func baseName(_ data: ExportedData, timeZone: TimeZone = .current) -> String {
        "Jamo export \(data.exportedAt.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()))"
    }

    // MARK: JSON

    static func json(_ data: ExportedData) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(JSONExport(data))
    }

    // MARK: CSV

    /// One table per file, by file name.
    static func csv(_ data: ExportedData) -> [String: Data] {
        let accountNames = Dictionary(data.accounts.map { ($0.id, $0.name) }) { first, _ in first }
        let profile = data.profile
        return [
            "profile.csv": table(
                ["Email", "Name", "Country", "Language", "Display currency", "Member since"],
                [[
                    text(profile.email), text(profile.preferredName), text(profile.country), text(profile.locale),
                    text(profile.displayCurrency), date(profile.memberSince)
                ]]
            ),
            "devices.csv": table(
                ["Name", "Added", "Last active", "Last country"],
                data.devices.map { [text($0.name), date($0.addedAt), date($0.lastSeenAt), text($0.lastCountry ?? "")] }
            ),
            "accounts.csv": table(
                ["Name", "Kind", "Balance", "Currency", "Balance updated"],
                data.accounts.map {
                    [text($0.name), text($0.kind.rawValue), amount($0.balance), text($0.balance.currency), date($0.balanceAt)]
                }
            ),
            "transactions.csv": table(
                ["Date", "Account", "Description", "Paid to or from", "Category", "Amount", "Currency"],
                data.transactions.map {
                    [
                        date($0.postedAt), text(accountNames[$0.accountId] ?? ""), text($0.description),
                        text($0.counterparty ?? ""), text($0.category.rawValue), amount($0.amount), text($0.amount.currency)
                    ]
                }
            ),
            "goals.csv": table(
                ["Name", "Target", "Saved", "Currency", "Linked account", "Due date"],
                data.goals.map {
                    [
                        text($0.name), amount($0.target), amount($0.saved), text($0.target.currency),
                        text($0.linkedAccountId.flatMap { accountNames[$0] } ?? ""), $0.dueDate?.wire ?? ""
                    ]
                }
            )
        ]
    }

    /// A quoted cell. A leading `=`, `+`, `-` or `@` would run as a formula in a spreadsheet, so
    /// it gets an apostrophe in front (threat model phase-2-export-data).
    static func text(_ value: String) -> String {
        let first = value.first { !$0.isWhitespace }
        let safe = first.map { "=+-@＝＋－＠".contains($0) } == true ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func date(_ date: Date) -> String { date.formatted(.iso8601) }

    /// RFC 4180 lines, with a byte-order mark so spreadsheets read the text as UTF-8.
    private static func table(_ header: [String], _ rows: [[String]]) -> Data {
        let lines = [header.map(text)] + rows
        return Data(("\u{FEFF}" + lines.map { $0.joined(separator: ",") + "\r\n" }.joined()).utf8)
    }
}

/// The JSON file's shape. `formatVersion` changes if a field is renamed or removed.
private nonisolated struct JSONExport: Encodable {
    struct AccountEntry: Encodable {
        let id: String, name: String, kind: String, balance: String, currency: String, balanceAt: Date
    }
    struct TransactionEntry: Encodable {
        let id: String, accountId: String, description: String, counterparty: String?
        let category: String, amount: String, currency: String, postedAt: Date
    }
    struct GoalEntry: Encodable {
        let id: String, name: String, target: String, saved: String, currency: String
        let linkedAccountId: String?, dueDate: String?
    }

    let formatVersion = 1
    let exportedAt: Date
    let profile: ExportedProfile
    let devices: [ExportedDevice]
    let accounts: [AccountEntry]
    let transactions: [TransactionEntry]
    let goals: [GoalEntry]

    init(_ data: ExportedData) {
        exportedAt = data.exportedAt
        profile = data.profile
        devices = data.devices
        accounts = data.accounts.map {
            AccountEntry(
                id: $0.id, name: $0.name, kind: $0.kind.rawValue, balance: ExportFiles.amount($0.balance),
                currency: $0.balance.currency, balanceAt: $0.balanceAt
            )
        }
        transactions = data.transactions.map {
            TransactionEntry(
                id: $0.id, accountId: $0.accountId, description: $0.description, counterparty: $0.counterparty,
                category: $0.category.rawValue, amount: ExportFiles.amount($0.amount), currency: $0.amount.currency, postedAt: $0.postedAt
            )
        }
        goals = data.goals.map {
            GoalEntry(
                id: $0.id, name: $0.name, target: ExportFiles.amount($0.target), saved: ExportFiles.amount($0.saved),
                currency: $0.target.currency, linkedAccountId: $0.linkedAccountId, dueDate: $0.dueDate?.wire
            )
        }
    }
}
