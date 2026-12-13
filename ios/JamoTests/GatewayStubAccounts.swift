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
