import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Jamo

// Export my data (threat model phase-2-export-data, ADR-0032).

@Suite("Export files")
struct ExportFilesTests {
    private static let moment = Date(timeIntervalSince1970: 1_798_448_400)

    private func data(
        amount: Money = Money(minorUnits: -2_550, currency: "KES"), description: String = "Lunch, \"Java\""
    ) -> ExportedData {
        ExportedData(
            exportedAt: Self.moment,
            profile: ExportedProfile(
                email: "amina@example.com", preferredName: "Amina", country: "KE", locale: "en-KE",
                displayCurrency: "KES", memberSince: Self.moment
            ),
            devices: [ExportedDevice(name: "Amina's iPhone", addedAt: Self.moment, lastSeenAt: Self.moment, lastCountry: nil)],
            accounts: [
                Account(id: "a1", kind: .mobileMoney, name: "M-Pesa", balance: Money(minorUnits: 5, currency: "KES"),
                        balanceAt: Self.moment)
            ],
            transactions: [
                Transaction(id: "t1", accountId: "a1", amount: amount, description: description, counterparty: nil,
                            category: .food, postedAt: Self.moment)
            ],
            goals: [
                Goal(id: "g1", name: "Laptop", target: Money(minorUnits: 400_000, currency: "KES"),
                     saved: Money(minorUnits: 0, currency: "KES"), linkedAccountId: "a1", dueDate: CalendarDate("2027-01-05"))
            ]
        )
    }

    private func csv(_ name: String, _ data: ExportedData) throws -> String {
        let file = try #require(ExportFiles.csv(data)[name])
        return try #require(String(data: file, encoding: .utf8))
    }

    @Test("Amounts are exact, in the currency's own decimals", arguments: [
        (Int64(-2_550), "KES", "-25.50"), (5, "KES", "0.05"), (1_500, "JPY", "1500"), (1_234, "KWD", "1.234"),
        (999_999_999_999_999_999, "KES", "9999999999999999.99")
    ])
    func amounts(minor: Int64, currency: String, expected: String) {
        #expect(ExportFiles.amount(Money(minorUnits: minor, currency: currency)) == expected)
    }

    @Test("What was typed is what is exported, for every currency")
    func sameScaleAsTyped() throws {
        for currency in Locale.commonISOCurrencyCodes {
            let typed = try #require(Money.parse("1250", currency: currency, locale: Locale(identifier: "en_US")))
            #expect(Decimal(string: ExportFiles.amount(typed)) == 1250, "\(currency)")
        }
    }

    @Test("A CSV row names the account and quotes commas and quotation marks")
    func csvRow() throws {
        let file = try csv("transactions.csv", data())
        // The byte-order mark, checked as bytes because decoding drops it.
        #expect(ExportFiles.csv(data())["transactions.csv"]?.starts(with: [0xEF, 0xBB, 0xBF]) == true)
        #expect(file.contains("\"Date\",\"Account\""))
        #expect(file.contains("\"M-Pesa\",\"Lunch, \"\"Java\"\"\",\"\",\"food\",-25.50,\"KES\"\r\n"))
        #expect(try csv("goals.csv", data()).contains("\"Laptop\",4000.00,0.00,\"KES\",\"M-Pesa\",2027-01-05\r\n"))
        #expect(Set(ExportFiles.csv(data()).keys)
            == ["profile.csv", "devices.csv", "accounts.csv", "transactions.csv", "goals.csv"])
    }

    @Test("Text a spreadsheet would run as a formula is disarmed", .tags(.failClosed), arguments: [
        "=HYPERLINK(\"https://evil.example\")", "+1", "-1", "@SUM(A1)", " =1+1", "＝1"
    ])
    func formulas(text: String) {
        #expect(ExportFiles.text(text).hasPrefix("\"'"))
    }

    @Test("Ordinary text is left alone")
    func ordinary() {
        #expect(ExportFiles.text("Naivas – Ngong Rd") == "\"Naivas – Ngong Rd\"")
    }

    @Test("The file is named with the local day")
    func localDay() throws {
        let west = try #require(TimeZone(secondsFromGMT: -11 * 3600))
        #expect(ExportFiles.baseName(data(), timeZone: .gmt) == "Jamo export 2026-12-28")
        #expect(ExportFiles.baseName(data(), timeZone: west) == "Jamo export 2026-12-27")
    }

    @Test("JSON carries everything, with amounts as text")
    func json() throws {
        let parsed = try JSONSerialization.jsonObject(with: ExportFiles.json(data()))
        let object = try #require(parsed as? [String: Any])
        #expect(object["formatVersion"] as? Int == 1)
        #expect((object["profile"] as? [String: Any])?["email"] as? String == "amina@example.com")
        let transaction = try #require((object["transactions"] as? [[String: Any]])?.first)
        #expect(transaction["amount"] as? String == "-25.50")
        #expect(transaction["currency"] as? String == "KES")
        for key in ["devices", "accounts", "goals"] { #expect((object[key] as? [Any])?.count == 1) }
    }
}

@MainActor
@Suite("Export my data")
struct DataExportTests {
    private func model(_ keychain: Keychain, token: String) throws -> DataExport {
        DataExport(session: try unlockedSession(keychain, token: token))
    }

    @Test("An export waits to be saved, and is dropped once the save sheet closes")
    func savedThenDropped() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let export = try model(keychain, token: GatewayStub.freshToken)

        await export.start()
        let document = try #require(export.document)
        #expect(document.contentType == .folder)
        #expect(document.name.hasPrefix("Jamo export 2026-12-2"))
        export.saveClosed(nil)
        #expect(export.document == nil)
        #expect(!export.isSaved)
    }

    @Test("Step-up is asked for, then the export runs with the new session")
    func stepUp() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let export = try model(keychain, token: GatewayStub.staleToken)
        export.format = .json

        await export.start()
        #expect(export.needsStepUp)
        #expect(export.document == nil)
        // Closing the sheet without a code does nothing.
        await export.stepUpClosed()
        #expect(export.document == nil)

        #expect(await export.confirmStepUp(code: "123456") == nil)
        await export.stepUpClosed()
        #expect(export.document?.contentType == .json)
    }

    @Test("A refusal is explained and nothing is kept", .tags(.failClosed))
    func dailyLimit() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let export = try model(keychain, token: GatewayStub.limitedToken)

        await export.start()
        #expect(export.message?.contains("3 times a day") == true)
        #expect(export.document == nil)
        #expect(!export.needsStepUp)
    }

    @Test("A session the server has ended signs out", .tags(.failClosed))
    func ended() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let export = try model(keychain, token: "ended-token")

        await export.start()
        #expect(export.document == nil)
        #expect(export.session.phase == .signedOut)
    }
}
