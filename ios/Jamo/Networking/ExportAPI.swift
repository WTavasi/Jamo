import Foundation

// The gateway's export route (backend/src/common/contracts/export.ts; threat model
// phase-2-export-data). Everything Jamo holds about the user, in one answer, held in memory
// only until it is saved (ADR-0031, ADR-0032).

nonisolated struct ExportedProfile: Codable, Equatable, Sendable {
    let email: String
    let preferredName: String
    let country: String
    let locale: String
    let displayCurrency: String
    let memberSince: Date
}

nonisolated struct ExportedDevice: Codable, Equatable, Sendable {
    let name: String
    let addedAt: Date
    let lastSeenAt: Date
    let lastCountry: String?
}

nonisolated struct ExportedData: Equatable, Sendable {
    let exportedAt: Date
    let profile: ExportedProfile
    let devices: [ExportedDevice]
    let accounts: [Account]
    let transactions: [Transaction]
    let goals: [Goal]
}

/// Exactly as the server sends it; anything unexpected fails the whole export (ADR-0010).
nonisolated struct ExportPayload: Decodable, Sendable {
    let exportedAt: Date
    let profile: ExportedProfile
    let devices: [ExportedDevice]
    let accounts: [AccountPayload]
    let transactions: [TransactionPayload]
    let goals: [GoalPayload]

    func exportedData() throws(GatewayError) -> ExportedData {
        ExportedData(
            exportedAt: exportedAt,
            profile: profile,
            devices: devices,
            accounts: try accounts.map { payload throws(GatewayError) in try payload.account() },
            transactions: try transactions.map { payload throws(GatewayError) in try payload.transaction() },
            goals: try goals.map { payload throws(GatewayError) in try payload.goal() }
        )
    }
}

/// The route takes no choices: whose data it is comes from the session.
nonisolated struct ExportRequest: Encodable, Sendable {}

extension AuthAPI {
    func exportData(token: String) async throws(GatewayError) -> ExportedData {
        let payload: ExportPayload = try await client.post("/v1/export", body: ExportRequest(), auth: .session(token: token))
        return try payload.exportedData()
    }
}
