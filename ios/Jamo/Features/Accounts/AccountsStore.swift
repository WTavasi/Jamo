import Foundation
import Observation

/// ADR-0031: the user's accounts, fetched after unlock and held in memory only. Never written
/// to disk. AppSession clears it when the app locks, signs out or this device is removed.
@MainActor
@Observable
final class AccountsStore {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var accounts: [Account] = []
    private(set) var state = State.idle

    /// Set by AppSession, which owns this store.
    weak var session: AppSession?

    /// Loads once per unlock; screens call it on appear.
    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    func reload() async {
        guard let session else { return }
        state = .loading
        do {
            accounts = try await session.withSession { api, token throws(GatewayError) in
                try await api.accounts(token: token)
            }
            state = .loaded
        } catch .unauthenticated {
            // withSession has already signed this phone out and cleared the store.
        } catch {
            state = .failed(AuthMessages.text(for: error, in: .general))
        }
    }

    /// Returns a message to show, or nil once added.
    func add(_ request: NewAccountRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let account = try await api.addAccount(token: token, request)
            return { store in store.accounts.append(account) }
        }
    }

    func change(_ request: AccountChangeRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let account = try await api.changeAccount(token: token, request)
            return { store in
                if let index = store.accounts.firstIndex(where: { $0.id == account.id }) { store.accounts[index] = account }
            }
        }
    }

    func remove(id: String) async -> String? {
        await run { api, token throws(GatewayError) in
            try await api.removeAccount(token: token, id: id)
            return { store in
                store.accounts.removeAll { $0.id == id }
                store.session?.transactions.dropAccount(id)
                store.session?.goals.unlinkAccount(id)
            }
        }
    }

    /// A transaction moved this account's balance; the server sent the account back.
    func replace(_ account: Account) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) { accounts[index] = account }
    }

    /// Forgets everything (ADR-0031).
    func clear() {
        accounts = []
        state = .idle
    }

    /// Runs a request; on success applies the change it returns. A session that has ended
    /// signs this phone out (and clears the store) through withSession.
    private func run(
        _ work: @Sendable (AuthAPI, String) async throws(GatewayError) -> @MainActor @Sendable (AccountsStore) -> Void
    ) async -> String? {
        guard let session else { return Self.message(for: .notConfigured) }
        do {
            let apply = try await session.withSession(work)
            apply(self)
            return nil
        } catch {
            if case .server("not_found") = error {
                // Removed elsewhere: show the latest list rather than a stale row.
                await reload()
            }
            return Self.message(for: error)
        }
    }

    /// Account answers first; everything else as for any other request.
    static func message(for error: GatewayError) -> String {
        switch error {
        case .server("not_found"): String(localized: "That account has already been removed.")
        case .server("forbidden"): String(localized: "You can add up to 100 accounts.")
        default: AuthMessages.text(for: error, in: .general)
        }
    }
}
