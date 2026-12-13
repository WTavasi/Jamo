import Foundation
import Observation

/// Exchange rates for converting totals (threat model phase-2-display-currency). Fetched after
/// unlock and kept in memory; cleared with everything else on lock and sign-out. Without rates,
/// totals leave other currencies out and say so.
@MainActor
@Observable
final class RatesStore {
    private(set) var rates = ExchangeRates.none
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
            rates = try await session.withSession { api, token throws(GatewayError) in try await api.exchangeRates(token: token) }
            state = .loaded
        } catch .unauthenticated {
            // withSession has signed this phone out and cleared the store.
        } catch {
            // Fail closed: no rates, so other currencies are left out and named.
            rates = .none
            state = .failed(AuthMessages.text(for: error, in: .general))
        }
    }

    func clear() {
        rates = .none
        state = .idle
    }
}
