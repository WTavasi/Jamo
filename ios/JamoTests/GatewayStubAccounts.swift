import Foundation
@testable import Jamo

/// GatewayStub routes for manual accounts. `fresh-token` is a live session; anything else has
/// ended. An account named "Gone" stands for one removed on another device.
extension GatewayStub {
    static let mpesaJSON = #"{"id":"a1","kind":"mobile_money","name":"M-Pesa","currency":"KES","#
        + #""balanceMinor":"125005000","balanceAt":"2026-12-12T08:00:00.000Z"}"#

    /// Route families matched by prefix; anything unknown looks like no network.
    func prefixRoute(_ path: String) {
        if path.hasPrefix("/v1/recover/") {
            recoveryRoute(path)
        } else if path.hasPrefix("/v1/accounts") {
            accountsRoute(path)
        } else if path.hasPrefix("/v1/transactions") {
            transactionsRoute(path)
        } else if path.hasPrefix("/v1/goals") {
            goalsRoute(path)
        } else if path == "/v1/fx" || path == "/v1/me/display-currency" {
            currencyRoute(path)
        } else if path == "/v1/export" {
            exportRoute()
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }

    func accountsRoute(_ path: String) {
        guard request.value(forHTTPHeaderField: "authorization") == "Bearer \(Self.freshToken)" else {
            return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        let body = String(bytes: Self.body(of: request), encoding: .utf8) ?? ""
        switch (request.httpMethod ?? "", path) {
        case ("GET", "/v1/accounts"):
            respond(200, Data(#"{"accounts":[\#(Self.mpesaJSON)]}"#.utf8))
        case ("POST", "/v1/accounts"):
            // Echo the account back as the server does, with a new id.
            respond(201, Data(body.replacingOccurrences(of: "{", with: #"{"id":"a2","balanceAt":"2026-12-12T09:00:00Z","#).utf8))
        case (_, _) where body.contains(#""id":"gone""#):
            respond(404, Data(#"{"error":{"code":"not_found"}}"#.utf8))
        case ("POST", "/v1/accounts/update"):
            respond(200, Data(Self.mpesaJSON.replacingOccurrences(of: "125005000", with: "99").utf8))
        case ("POST", "/v1/accounts/remove"):
            respond(204, Data())
        default:
            respond(404, Data(#"{"error":{"code":"not_found"}}"#.utf8))
        }
    }
}

/// GatewayStub routes for manual transactions. The list has one lunch on M-Pesa; every change
/// answers with M-Pesa's balance moved to "124980000" (stands for the server's adjustment).
extension GatewayStub {
    static let lunchJSON = #"{"id":"t1","accountId":"a1","amountMinor":"-2500","currency":"KES","description":"Lunch","#
        + #""counterparty":null,"category":"food","source":"manual","postedAt":"2026-12-12T09:30:00.000Z"}"#
    static let movedAccountJSON = mpesaJSON.replacingOccurrences(of: "125005000", with: "124980000")

    func transactionsRoute(_ path: String) {
        guard request.value(forHTTPHeaderField: "authorization") == "Bearer \(Self.freshToken)" else {
            return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        let body = String(bytes: Self.body(of: request), encoding: .utf8) ?? ""
        switch path {
        case "/v1/transactions/list":
            respond(200, Data(#"{"transactions":[\#(Self.lunchJSON)],"more":false}"#.utf8))
        case "/v1/transactions":
            let fare = Self.lunchJSON.replacingOccurrences(of: #""id":"t1""#, with: #""id":"t2""#)
                .replacingOccurrences(of: "Lunch", with: "Fare")
                .replacingOccurrences(of: "2026-12-12T09:30", with: "2026-12-12T18:00")
            respond(201, Data(#"{"transaction":\#(fare),"account":\#(Self.movedAccountJSON)}"#.utf8))
        case "/v1/transactions/update" where body.contains(#""counterparty":null"#):
            let cleared = Self.lunchJSON.replacingOccurrences(of: "food", with: "entertainment")
            respond(200, Data(#"{"transaction":\#(cleared),"account":\#(Self.movedAccountJSON)}"#.utf8))
        case "/v1/transactions/remove":
            respond(200, Data(#"{"account":\#(Self.mpesaJSON)}"#.utf8))
        default:
            respond(400, Data(#"{"error":{"code":"validation_failed"}}"#.utf8))
        }
    }
}

/// GatewayStub routes for goals: one goal linked to M-Pesa (a1).
extension GatewayStub {
    static let feesJSON = #"{"id":"g1","name":"School fees","targetMinor":"250010000","savedMinor":"0","currency":"KES","#
        + #""linkedAccountId":"a1","dueDate":"2027-01-05"}"#

    func goalsRoute(_ path: String) {
        guard request.value(forHTTPHeaderField: "authorization") == "Bearer \(Self.freshToken)" else {
            return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        let body = String(bytes: Self.body(of: request), encoding: .utf8) ?? ""
        switch (request.httpMethod ?? "", path) {
        case ("GET", "/v1/goals"):
            respond(200, Data(#"{"goals":[\#(Self.feesJSON)]}"#.utf8))
        case ("POST", "/v1/goals"):
            let holiday = #"{"id":"g2","name":"Holiday","targetMinor":"100000","savedMinor":"25000","currency":"KES","#
                + #""linkedAccountId":null,"dueDate":null}"#
            respond(201, Data(holiday.utf8))
        case ("POST", "/v1/goals/update") where body.contains(#""linkedAccountId":null"#):
            respond(200, Data(Self.feesJSON.replacingOccurrences(of: #""a1""#, with: "null").utf8))
        case ("POST", "/v1/goals/remove"):
            respond(204, Data())
        default:
            respond(400, Data(#"{"error":{"code":"validation_failed"}}"#.utf8))
        }
    }
}

/// GatewayStub routes for exchange rates and the display currency.
extension GatewayStub {
    static let ratesJSON = #"{"base":"USD","rates":["#
        + #"{"currency":"EUR","perUsd":"0.95","source":"fixture","asOf":"2026-12-13T06:00:00.000Z"},"#
        + #"{"currency":"KES","perUsd":"129.25","source":"fixture","asOf":"2026-12-13T06:00:00.000Z"}]}"#

    func currencyRoute(_ path: String) {
        guard request.value(forHTTPHeaderField: "authorization") == "Bearer \(Self.freshToken)" else {
            return respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
        let body = String(bytes: Self.body(of: request), encoding: .utf8) ?? ""
        switch (request.httpMethod ?? "", path) {
        case ("GET", "/v1/fx"):
            respond(200, Data(Self.ratesJSON.utf8))
        case ("POST", "/v1/me/display-currency") where body == #"{"displayCurrency":"USD"}"#:
            respond(200, Data(#"{"preferredName":"Wanjiru","country":"KE","locale":"en-KE","displayCurrency":"USD"}"#.utf8))
        default:
            respond(400, Data(#"{"error":{"code":"validation_failed"}}"#.utf8))
        }
    }
}
