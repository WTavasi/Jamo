import Foundation
import Observation

/// ADR-0031: goals, fetched after unlock and held in memory only; cleared on lock and sign-out.
@MainActor
@Observable
final class GoalsStore {
    private(set) var goals: [Goal] = []
    private(set) var state = AccountsStore.State.idle

    weak var session: AppSession?

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    func reload() async {
        guard let session else { return }
        state = .loading
        do {
            goals = try await session.withSession { api, token throws(GatewayError) in try await api.goals(token: token) }
            state = .loaded
        } catch .unauthenticated {
            // withSession has signed this phone out and cleared the store.
        } catch {
            state = .failed(AuthMessages.text(for: error, in: .general))
        }
    }

    func add(_ request: NewGoalRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let goal = try await api.addGoal(token: token, request)
            return { store in store.goals.append(goal) }
        }
    }

    func change(_ request: GoalChangeRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let goal = try await api.changeGoal(token: token, request)
            return { store in
                if let index = store.goals.firstIndex(where: { $0.id == goal.id }) { store.goals[index] = goal }
            }
        }
    }

    func remove(id: String) async -> String? {
        await run { api, token throws(GatewayError) in
            try await api.removeGoal(token: token, id: id)
            return { store in store.goals.removeAll { $0.id == id } }
        }
    }

    /// An account was removed: the server cleared the link on its goals, so do the same here.
    func unlinkAccount(_ accountId: String) {
        goals = goals.map { goal in
            guard goal.linkedAccountId == accountId else { return goal }
            return Goal(id: goal.id, name: goal.name, target: goal.target, saved: goal.saved, linkedAccountId: nil, dueDate: goal.dueDate)
        }
    }

    /// Forgets everything (ADR-0031).
    func clear() {
        goals = []
        state = .idle
    }

    private func run(
        _ work: @Sendable (AuthAPI, String) async throws(GatewayError) -> @MainActor @Sendable (GoalsStore) -> Void
    ) async -> String? {
        guard let session else { return Self.message(for: .notConfigured) }
        do {
            let apply = try await session.withSession(work)
            apply(self)
            return nil
        } catch {
            if case .server("not_found") = error {
                await reload()
                await session.accounts.reload()
            }
            return Self.message(for: error)
        }
    }

    static func message(for error: GatewayError) -> String {
        switch error {
        case .server("not_found"): String(localized: "That goal or its account has already been removed.")
        case .server("forbidden"): String(localized: "You can set up to 50 goals.")
        default: AuthMessages.text(for: error, in: .general)
        }
    }
}

/// How far a goal has got: the linked account's balance (nothing if negative), or the saved
/// amount typed by hand. Unknown while a linked account is not loaded.
nonisolated struct GoalProgress: Equatable {
    let progress: Money
    let target: Money

    static func make(_ goal: Goal, accounts: [Account]) -> GoalProgress? {
        let progress: Money
        if let linked = goal.linkedAccountId {
            guard let account = accounts.first(where: { $0.id == linked }),
                  account.balance.currency == goal.target.currency else { return nil }
            progress = Money(minorUnits: max(account.balance.minorUnits, 0), currency: goal.target.currency)
        } else {
            progress = goal.saved
        }
        return GoalProgress(progress: progress, target: goal.target)
    }

    var reached: Bool { progress.minorUnits >= target.minorUnits }

    var remaining: Money {
        Money(minorUnits: max(target.minorUnits - progress.minorUnits, 0), currency: target.currency)
    }

    /// Whole percent, 0 to 100, by integer arithmetic.
    var percent: Int {
        guard !reached else { return 100 }
        let (scaled, overflow) = progress.minorUnits.multipliedReportingOverflow(by: 100)
        let value = overflow ? progress.minorUnits / (target.minorUnits / 100) : scaled / target.minorUnits
        return Int(min(max(value, 0), 99))
    }
}
