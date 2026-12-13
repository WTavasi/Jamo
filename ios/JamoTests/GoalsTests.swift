import Foundation
import Testing
@testable import Jamo

// Goals on the phone: progress from a linked balance or the saved amount, whole-percent maths
// without overflow, calendar dates, wire formats that fail closed, and the in-memory store
// (ADR-0031).

@MainActor
@Suite("Goals")
struct GoalsTests {
    private func goal(_ target: Int64, saved: Int64 = 0, linked: String? = nil, currency: String = "KES") -> Goal {
        Goal(
            id: "g", name: "x", target: Money(minorUnits: target, currency: currency),
            saved: Money(minorUnits: saved, currency: currency), linkedAccountId: linked, dueDate: nil
        )
    }

    private func account(_ id: String, _ balance: Int64, _ currency: String = "KES") -> Account {
        Account(id: id, kind: .bank, name: id, balance: Money(minorUnits: balance, currency: currency), balanceAt: .now)
    }

    @Test("Progress follows the linked balance, or what was saved by hand")
    func progress() throws {
        let linked = try #require(GoalProgress.make(goal(10_000, saved: 9_000, linked: "a"), accounts: [account("a", 2_500)]))
        #expect(linked.progress.minorUnits == 2_500)
        #expect(linked.percent == 25)
        #expect(linked.remaining.minorUnits == 7_500)

        let byHand = try #require(GoalProgress.make(goal(10_000, saved: 9_999), accounts: []))
        #expect(byHand.percent == 99, "never rounds up to done")
        #expect(!byHand.reached)

        let overdrawn = try #require(GoalProgress.make(goal(100, linked: "a"), accounts: [account("a", -500)]))
        #expect(overdrawn.progress.minorUnits == 0)

        #expect(GoalProgress.make(goal(100, linked: "missing"), accounts: []) == nil, "unknown until the account loads")
        #expect(GoalProgress.make(goal(100, linked: "a"), accounts: [account("a", 50, "USD")]) == nil)
    }

    @Test("Percent is exact integer maths, even for 18-digit amounts", .tags(.failClosed))
    func percentLimits() throws {
        let huge = try #require(GoalProgress.make(goal(999_999_999_999_999_999, saved: 500_000_000_000_000_000), accounts: []))
        #expect(huge.percent == 50)
        let reached = try #require(GoalProgress.make(goal(100, saved: 250), accounts: []))
        #expect(reached.reached && reached.percent == 100 && reached.remaining.minorUnits == 0)
        let tiny = try #require(GoalProgress.make(goal(3, saved: 1), accounts: []))
        #expect(tiny.percent == 33)
    }

    @Test("Due dates are real calendar days between 2000 and 2100", .tags(.failClosed))
    func calendarDates() throws {
        #expect(CalendarDate("2028-02-29")?.wire == "2028-02-29")
        for text in ["2027-02-30", "2027-13-01", "1999-12-31", "2101-01-01", "2027-1-5", "2027-01-05T00:00:00Z", ""] {
            #expect(CalendarDate(text) == nil, "\(text)")
        }
        #expect(try #require(CalendarDate("2027-01-05")) < CalendarDate.distantEnd)
    }

    @Test("A goal the server sends must be exact", .tags(.failClosed))
    func decoding() {
        func decode(_ json: String) -> Goal? {
            guard let payload = try? GatewayClient.decoder.decode(GoalPayload.self, from: Data(json.utf8)) else { return nil }
            return try? payload.goal()
        }
        #expect(decode(GatewayStub.feesJSON)?.dueDate == CalendarDate("2027-01-05"))
        #expect(decode(GatewayStub.feesJSON.replacingOccurrences(of: "\"250010000\"", with: "\"0\"")) == nil, "a zero target")
        #expect(decode(GatewayStub.feesJSON.replacingOccurrences(of: "\"savedMinor\":\"0\"", with: "\"savedMinor\":\"-1\"")) == nil)
        #expect(decode(GatewayStub.feesJSON.replacingOccurrences(of: "2027-01-05", with: "2027-02-30")) == nil, "an impossible date")
    }

    @Test("A change sends explicit nulls to unlink or clear the due date")
    func changeEncoding() throws {
        var change = GoalChangeRequest(id: "g1")
        #expect(change.isEmpty)
        change.clearLink = true
        change.clearDueDate = true
        let json = try #require(String(bytes: JSONEncoder().encode(change), encoding: .utf8))
        #expect(json.contains(#""linkedAccountId":null"#) && json.contains(#""dueDate":null"#))
        #expect(!json.contains("targetMinor"))
    }

    @Test("Adds, changes and removes through the gateway; removing an account unlinks its goals")
    func storeRoundTrip() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        await session.accounts.loadIfNeeded()
        await session.goals.loadIfNeeded()
        #expect(session.goals.goals.map(\.linkedAccountId) == ["a1"])

        let new = NewGoalRequest(
            name: "Holiday", targetMinor: "100000", currency: "KES", savedMinor: "25000", linkedAccountId: nil, dueDate: nil
        )
        #expect(await session.goals.add(new) == nil)
        #expect(session.goals.goals.last?.saved.minorUnits == 25_000)

        var unlink = GoalChangeRequest(id: "g1")
        unlink.clearLink = true
        #expect(await session.goals.change(unlink) == nil)
        #expect(session.goals.goals.first?.linkedAccountId == nil)

        #expect(await session.goals.remove(id: "g2") == nil)
        #expect(session.goals.goals.map(\.id) == ["g1"])

        await session.goals.reload()
        #expect(await session.accounts.remove(id: "a1") == nil)
        #expect(session.goals.goals.first?.linkedAccountId == nil)
    }

    @Test("Locking and signing out forget every goal (ADR-0031)")
    func clearedOnLockAndSignOut() async throws {
        let keychain = Keychain.scratch()
        defer { try? keychain.deleteAll() }
        let session = try unlockedSession(keychain, token: GatewayStub.freshToken)
        await session.goals.loadIfNeeded()
        #expect(!session.goals.goals.isEmpty)
        session.lock()
        #expect(session.goals.goals.isEmpty && session.goals.state == .idle)
        _ = session.unlock(pin: "246813")
        await session.goals.loadIfNeeded()
        await session.signOut()
        #expect(session.goals.goals.isEmpty)
    }
}
