import Foundation
import Observation

/// ADR-0031: transactions, fetched after unlock and held in memory only, cleared on lock and
/// sign-out. Loads at least the newest page and everything since the start of this month (for
/// Home's "Spent"); older pages on request. Each change returns the account whose balance moved,
/// which is handed to the accounts store.
@MainActor
@Observable
final class TransactionsStore {
    /// Newest first.
    private(set) var transactions: [Transaction] = []
    private(set) var state = AccountsStore.State.idle
    private(set) var hasMore = false

    weak var session: AppSession?

    static let pageSize = 100
    /// Enough for a busy month; past this the month total is marked incomplete rather than wrong.
    static let maxPagesPerLoad = 10

    /// True while every transaction since `monthStart` is loaded.
    private(set) var monthComplete = false
    private(set) var monthStart = Date.distantPast

    func loadIfNeeded(now: Date = .now) async {
        guard state == .idle else { return }
        await reload(now: now)
    }

    func reload(now: Date = .now) async {
        guard let session else { return }
        state = .loading
        let start = Calendar.current.dateInterval(of: .month, for: now)?.start ?? now
        do {
            var loaded: [Transaction] = []
            var more = true
            var pages = 0
            while more, pages < Self.maxPagesPerLoad {
                let request = TransactionListRequest(before: loaded.last.map(Self.cursor), limit: Self.pageSize)
                let page = try await session.withSession { api, token throws(GatewayError) in
                    try await api.transactions(token: token, request)
                }
                loaded += page.transactions
                more = page.more
                pages += 1
                // Stop once the month is covered.
                if let oldest = loaded.last, oldest.postedAt < start { break }
            }
            transactions = loaded
            hasMore = more
            monthStart = start
            monthComplete = !more || (loaded.last.map { $0.postedAt < start } ?? true)
            state = .loaded
        } catch .unauthenticated {
            // withSession has signed this phone out and cleared the store.
        } catch {
            state = .failed(AuthMessages.text(for: error, in: .general))
        }
    }

    /// The next older page, for "Show earlier".
    func loadMore() async -> String? {
        guard let session, hasMore, let last = transactions.last else { return nil }
        let request = TransactionListRequest(before: Self.cursor(last), limit: Self.pageSize)
        do {
            let page = try await session.withSession { api, token throws(GatewayError) in
                try await api.transactions(token: token, request)
            }
            transactions += page.transactions
            hasMore = page.more
            return nil
        } catch {
            return TransactionsStore.message(for: error)
        }
    }

    func add(_ request: NewTransactionRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let (transaction, account) = try await api.addTransaction(token: token, request)
            return { store in
                store.insert(transaction)
                store.session?.accounts.replace(account)
            }
        }
    }

    func change(_ request: TransactionChangeRequest) async -> String? {
        await run { api, token throws(GatewayError) in
            let (transaction, account) = try await api.changeTransaction(token: token, request)
            return { store in
                store.transactions.removeAll { $0.id == transaction.id }
                store.insert(transaction)
                store.session?.accounts.replace(account)
            }
        }
    }

    func remove(id: String) async -> String? {
        await run { api, token throws(GatewayError) in
            let account = try await api.removeTransaction(token: token, id: id)
            return { store in
                store.transactions.removeAll { $0.id == id }
                store.session?.accounts.replace(account)
            }
        }
    }

    /// An account was removed: its transactions went with it on the server.
    func dropAccount(_ accountId: String) {
        transactions.removeAll { $0.accountId == accountId }
    }

    /// Forgets everything (ADR-0031).
    func clear() {
        transactions = []
        state = .idle
        hasMore = false
        monthComplete = false
        monthStart = .distantPast
    }

    /// Keeps newest-first order; a transaction older than everything loaded is left for paging.
    private func insert(_ transaction: Transaction) {
        if hasMore, let oldest = transactions.last, Self.isOlder(transaction, than: oldest) { return }
        let index = transactions.firstIndex { Self.isOlder($0, than: transaction) } ?? transactions.endIndex
        transactions.insert(transaction, at: index)
    }

    /// The server's order: newest posted first, then the larger id.
    private static func isOlder(_ lhs: Transaction, than rhs: Transaction) -> Bool {
        lhs.postedAt != rhs.postedAt ? lhs.postedAt < rhs.postedAt : lhs.id < rhs.id
    }

    private static func cursor(_ transaction: Transaction) -> TransactionCursor {
        TransactionCursor(postedAt: WireDate.string(transaction.postedAt), id: transaction.id)
    }

    private func run(
        _ work: @Sendable (AuthAPI, String) async throws(GatewayError) -> @MainActor @Sendable (TransactionsStore) -> Void
    ) async -> String? {
        guard let session else { return Self.message(for: .notConfigured) }
        do {
            let apply = try await session.withSession(work)
            apply(self)
            return nil
        } catch {
            if case .server("not_found") = error {
                // Removed on another device: show the latest state.
                await reload()
                await session.accounts.reload()
            }
            return Self.message(for: error)
        }
    }

    static func message(for error: GatewayError) -> String {
        switch error {
        case .server("not_found"): String(localized: "That transaction or its account has already been removed.")
        case .server("forbidden"): String(localized: "You've reached the limit of 20,000 transactions.")
        case .server("validation_failed"):
            String(localized: "Check the details. A balance can't go past 18 digits.")
        default: AuthMessages.text(for: error, in: .general)
        }
    }
}
