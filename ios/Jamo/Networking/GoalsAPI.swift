import Foundation

// The gateway's goal routes (backend/src/common/contracts/goals.ts). Amounts are decimal
// strings of minor units (ADR-0014); a due date is a plain calendar date, `YYYY-MM-DD`.

nonisolated struct Goal: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let target: Money
    /// What the user typed as saved; used only when no account is linked.
    let saved: Money
    let linkedAccountId: String?
    let dueDate: CalendarDate?
}

/// A day with no time or time zone, as the server stores it.
nonisolated struct CalendarDate: Equatable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(_ text: String) {
        let parts = text.split(separator: "-")
        guard text.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    init?(year: Int, month: Int, day: Int) {
        // Must be a real day (no 30 February).
        var components = DateComponents(year: year, month: month, day: day)
        components.calendar = Calendar(identifier: .gregorian)
        guard (2000...2100).contains(year), components.isValidDate else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init?(date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        self.init(year: year, month: month, day: day)
    }

    var wire: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Midnight of this day where the user is, for date pickers and formatting.
    func date(calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// Sorts after every real due date.
    static let distantEnd = CalendarDate(valid: 2100, 12, 31)

    /// For constants known to be valid.
    private init(valid year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    static func < (lhs: CalendarDate, rhs: CalendarDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

nonisolated struct NewGoalRequest: Encodable, Sendable {
    let name: String
    let targetMinor: String
    let currency: String
    let savedMinor: String?
    let linkedAccountId: String?
    let dueDate: String?
}

/// Only what changes. The `clear…` flags send an explicit null.
nonisolated struct GoalChangeRequest: Encodable, Sendable {
    let id: String
    var name: String?
    var targetMinor: String?
    var savedMinor: String?
    var linkedAccountId: String?
    var clearLink = false
    var dueDate: String?
    var clearDueDate = false

    var isEmpty: Bool {
        name == nil && targetMinor == nil && savedMinor == nil && linkedAccountId == nil && !clearLink && dueDate == nil && !clearDueDate
    }

    private enum CodingKeys: String, CodingKey { case id, name, targetMinor, savedMinor, linkedAccountId, dueDate }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(targetMinor, forKey: .targetMinor)
        try container.encodeIfPresent(savedMinor, forKey: .savedMinor)
        if clearLink {
            try container.encodeNil(forKey: .linkedAccountId)
        } else {
            try container.encodeIfPresent(linkedAccountId, forKey: .linkedAccountId)
        }
        if clearDueDate { try container.encodeNil(forKey: .dueDate) } else { try container.encodeIfPresent(dueDate, forKey: .dueDate) }
    }
}

/// One goal exactly as the server sends it; anything unexpected fails the response.
nonisolated struct GoalPayload: Decodable, Sendable {
    let id: String
    let name: String
    let targetMinor: String
    let savedMinor: String
    let currency: String
    let linkedAccountId: String?
    let dueDate: String?

    func goal() throws(GatewayError) -> Goal {
        guard let target = Money(wireMinorUnits: targetMinor, currency: currency), target.minorUnits > 0,
              let saved = Money(wireMinorUnits: savedMinor, currency: currency), saved.minorUnits >= 0 else { throw .unexpected }
        var due: CalendarDate?
        if let dueDate {
            guard let parsed = CalendarDate(dueDate) else { throw .unexpected }
            due = parsed
        }
        return Goal(id: id, name: name, target: target, saved: saved, linkedAccountId: linkedAccountId, dueDate: due)
    }
}

nonisolated struct GoalListPayload: Decodable, Sendable { let goals: [GoalPayload] }

extension AuthAPI {
    func goals(token: String) async throws(GatewayError) -> [Goal] {
        let list: GoalListPayload = try await client.get("/v1/goals", auth: .session(token: token))
        return try list.goals.map { payload throws(GatewayError) in try payload.goal() }
    }

    func addGoal(token: String, _ request: NewGoalRequest) async throws(GatewayError) -> Goal {
        let payload: GoalPayload = try await client.post("/v1/goals", body: request, auth: .session(token: token))
        return try payload.goal()
    }

    func changeGoal(token: String, _ request: GoalChangeRequest) async throws(GatewayError) -> Goal {
        let payload: GoalPayload = try await client.post("/v1/goals/update", body: request, auth: .session(token: token))
        return try payload.goal()
    }

    func removeGoal(token: String, id: String) async throws(GatewayError) {
        try await client.post("/v1/goals/remove", body: AccountIdRequest(id: id), auth: .session(token: token))
    }
}
