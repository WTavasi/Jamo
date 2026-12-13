import Foundation

// The gateway's transaction routes (backend/src/common/contracts/transactions.ts). Amounts are
// signed decimal strings of minor units (ADR-0014): negative is money out. The currency always
// comes from the account. Dates go out as ISO 8601 strings with a time zone.

nonisolated enum TransactionCategory: String, CaseIterable, Codable, Sendable {
    case food, transport, housing, bills, shopping, health, education, entertainment
    case family, savings, income, transfer, fees, other
}

nonisolated struct Transaction: Equatable, Identifiable, Sendable {
    let id: String
    let accountId: String
    let amount: Money
    let description: String
    let counterparty: String?
    let category: TransactionCategory
    let postedAt: Date
}

nonisolated enum WireDate {
    static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

nonisolated struct NewTransactionRequest: Encodable, Sendable {
    let accountId: String
    let amountMinor: String
    let description: String
    let counterparty: String?
    let category: TransactionCategory
    let postedAt: String
}

/// Only the fields that change are sent; `clearCounterparty` sends an explicit null.
nonisolated struct TransactionChangeRequest: Encodable, Sendable {
    let id: String
    var amountMinor: String?
    var description: String?
    var counterparty: String?
    var clearCounterparty = false
    var category: TransactionCategory?
    var postedAt: String?

    var isEmpty: Bool {
        amountMinor == nil && description == nil && counterparty == nil && !clearCounterparty && category == nil && postedAt == nil
    }

    private enum CodingKeys: String, CodingKey { case id, amountMinor, description, counterparty, category, postedAt }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(amountMinor, forKey: .amountMinor)
        try container.encodeIfPresent(description, forKey: .description)
        if clearCounterparty {
            try container.encodeNil(forKey: .counterparty)
        } else {
            try container.encodeIfPresent(counterparty, forKey: .counterparty)
        }
        try container.encodeIfPresent(category, forKey: .category)
        try container.encodeIfPresent(postedAt, forKey: .postedAt)
    }
}

nonisolated struct TransactionCursor: Encodable, Sendable {
    let postedAt: String
    let id: String
}

nonisolated struct TransactionListRequest: Encodable, Sendable {
    var from: String?
    var before: TransactionCursor?
    var limit: Int?
}

/// One transaction exactly as the server sends it; anything unexpected fails the response.
nonisolated struct TransactionPayload: Decodable, Sendable {
    let id: String
    let accountId: String
    let amountMinor: String
    let currency: String
    let description: String
    let counterparty: String?
    let category: TransactionCategory
    let postedAt: Date

    func transaction() throws(GatewayError) -> Transaction {
        guard let amount = Money(wireMinorUnits: amountMinor, currency: currency), amount.minorUnits != 0 else { throw .unexpected }
        return Transaction(
            id: id, accountId: accountId, amount: amount, description: description,
            counterparty: counterparty, category: category, postedAt: postedAt
        )
    }
}

nonisolated struct TransactionPagePayload: Decodable, Sendable {
    let transactions: [TransactionPayload]
    let more: Bool
}

nonisolated struct TransactionChangePayload: Decodable, Sendable {
    let transaction: TransactionPayload
    let account: AccountPayload
}

nonisolated struct TransactionRemovalPayload: Decodable, Sendable {
    let account: AccountPayload
}

extension AuthAPI {
    func transactions(
        token: String, _ request: TransactionListRequest
    ) async throws(GatewayError) -> (transactions: [Transaction], more: Bool) {
        let page: TransactionPagePayload = try await client.post("/v1/transactions/list", body: request, auth: .session(token: token))
        return (try page.transactions.map { payload throws(GatewayError) in try payload.transaction() }, page.more)
    }

    func addTransaction(token: String, _ request: NewTransactionRequest) async throws(GatewayError) -> (Transaction, Account) {
        let payload: TransactionChangePayload = try await client.post("/v1/transactions", body: request, auth: .session(token: token))
        return (try payload.transaction.transaction(), try payload.account.account())
    }

    func changeTransaction(token: String, _ request: TransactionChangeRequest) async throws(GatewayError) -> (Transaction, Account) {
        let payload: TransactionChangePayload = try await client.post(
            "/v1/transactions/update", body: request, auth: .session(token: token)
        )
        return (try payload.transaction.transaction(), try payload.account.account())
    }

    func removeTransaction(token: String, id: String) async throws(GatewayError) -> Account {
        let payload: TransactionRemovalPayload = try await client.post(
            "/v1/transactions/remove", body: AccountIdRequest(id: id), auth: .session(token: token)
        )
        return try payload.account.account()
    }
}
