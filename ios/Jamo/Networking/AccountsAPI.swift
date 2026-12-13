import Foundation

// The gateway's manual-account routes (backend/src/common/contracts/accounts.ts). Field names
// match the server exactly; the server refuses unknown fields. Balances travel as decimal
// strings of minor units (ADR-0014).

nonisolated enum AccountKind: String, CaseIterable, Codable, Sendable {
    case bank
    case mobileMoney = "mobile_money"
    case sacco
    case chama
    case investment
    case other
}

nonisolated struct Account: Equatable, Identifiable, Sendable {
    let id: String
    let kind: AccountKind
    let name: String
    let balance: Money
    let balanceAt: Date
}

nonisolated struct NewAccountRequest: Encodable, Sendable {
    let kind: AccountKind
    let name: String
    let currency: String
    let balanceMinor: String
}

/// Only the fields that change are sent; the currency never changes after creation.
nonisolated struct AccountChangeRequest: Encodable, Sendable {
    let id: String
    var kind: AccountKind?
    var name: String?
    var balanceMinor: String?
}

nonisolated struct AccountIdRequest: Encodable, Sendable { let id: String }

/// One account exactly as the server sends it. Anything unexpected (an unknown kind, a balance
/// that is not whole minor units) fails the whole response.
nonisolated struct AccountPayload: Decodable, Sendable {
    let id: String
    let kind: AccountKind
    let name: String
    let currency: String
    let balanceMinor: String
    let balanceAt: Date

    func account() throws(GatewayError) -> Account {
        guard let balance = Money(wireMinorUnits: balanceMinor, currency: currency) else { throw .unexpected }
        return Account(id: id, kind: kind, name: name, balance: balance, balanceAt: balanceAt)
    }
}

nonisolated struct AccountListPayload: Decodable, Sendable { let accounts: [AccountPayload] }

extension AuthAPI {
    func accounts(token: String) async throws(GatewayError) -> [Account] {
        let list: AccountListPayload = try await client.get("/v1/accounts", auth: .session(token: token))
        return try list.accounts.map { payload throws(GatewayError) in try payload.account() }
    }

    func addAccount(token: String, _ request: NewAccountRequest) async throws(GatewayError) -> Account {
        let payload: AccountPayload = try await client.post("/v1/accounts", body: request, auth: .session(token: token))
        return try payload.account()
    }

    func changeAccount(token: String, _ request: AccountChangeRequest) async throws(GatewayError) -> Account {
        let payload: AccountPayload = try await client.post("/v1/accounts/update", body: request, auth: .session(token: token))
        return try payload.account()
    }

    func removeAccount(token: String, id: String) async throws(GatewayError) {
        try await client.post("/v1/accounts/remove", body: AccountIdRequest(id: id), auth: .session(token: token))
    }
}
