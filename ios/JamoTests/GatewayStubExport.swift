import Foundation
@testable import Jamo

/// GatewayStub's export route. The token picks the answer: `freshToken` and `rotatedToken` (after
/// step-up) may export, `staleToken` needs step-up first, `limitedToken` has used up the day's three.
extension GatewayStub {
    static let staleToken = "stale-token"
    static let limitedToken = "limited-token"

    func exportRoute() {
        guard request.httpMethod == "POST", Self.body(of: request) == Data("{}".utf8) else {
            return respond(400, Data(#"{"error":{"code":"validation_failed"}}"#.utf8))
        }
        switch request.value(forHTTPHeaderField: "authorization") {
        case "Bearer \(Self.freshToken)", "Bearer \(Self.rotatedToken)":
            respond(200, Data(Self.exportJSON.utf8))
        case "Bearer \(Self.staleToken)":
            respond(403, Data(#"{"error":{"code":"step_up_required"}}"#.utf8))
        case "Bearer \(Self.limitedToken)":
            respond(429, Data(#"{"error":{"code":"rate_limited"}}"#.utf8))
        default:
            respond(401, Data(#"{"error":{"code":"unauthenticated"}}"#.utf8))
        }
    }

    static let exportJSON = #"""
    {"exportedAt":"2026-12-28T09:00:00.000Z",
     "profile":{"email":"amina@example.com","preferredName":"Amina","country":"KE","locale":"en-KE",
       "displayCurrency":"KES","memberSince":"2026-12-01T08:00:00.000Z"},
     "devices":[{"name":"Amina's iPhone","addedAt":"2026-12-01T08:00:00.000Z",
       "lastSeenAt":"2026-12-28T08:00:00.000Z","lastCountry":null}],
     "accounts":[\#(mpesaJSON)],"transactions":[\#(lunchJSON)],"goals":[]}
    """#
}
