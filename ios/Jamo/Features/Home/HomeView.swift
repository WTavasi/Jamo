import SwiftUI

/// Home answers "How much do I have, what changed, and what needs my attention?" without a
/// tap (DESIGN.md §14.1, §14.8). The total and account balances are real; spending, upcoming,
/// goals and markets arrive in later slices.
struct HomeView: View {
    let session: AppSession
    @State private var showingProfile = false

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.l) {
                        BalanceCard(state: cardState)

                        TileGrid {
                            InfoTile(title: "Spent", systemImage: "cart", detail: "Nothing yet")
                            InfoTile(title: "Upcoming", systemImage: "calendar", detail: "Nothing due")
                            InfoTile(title: "Goals", systemImage: "target", detail: "No goals yet")
                            InfoTile(title: "Markets", systemImage: "chart.line.uptrend.xyaxis", detail: "No holdings yet")
                        }

                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("Accounts")
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            if session.accounts.accounts.isEmpty {
                                Text("Your accounts will show here once you add one from the Accounts tab.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(session.accounts.accounts) { account in
                                        AccountRow(account: account)
                                            .padding(.horizontal, Spacing.m)
                                            .padding(.vertical, Spacing.xs)
                                        if account.id != session.accounts.accounts.last?.id {
                                            Divider().padding(.leading, Spacing.m)
                                        }
                                    }
                                }
                                .background(
                                    Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                                )
                            }
                        }
                    }
                    .padding(.horizontal, Spacing.screenMargin(for: proxy.size.width))
                    .padding(.vertical, Spacing.m)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(Text(Greeting.forNow(name: session.profile?.preferredName)))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingProfile = true
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                    .accessibilityLabel("Profile and Security Centre")
                }
            }
            .sheet(isPresented: $showingProfile) {
                ProfileView(session: session)
            }
            .task { await session.accounts.loadIfNeeded() }
            .refreshable { await session.accounts.reload() }
        }
    }

    private var cardState: BalanceCard.State {
        let store = session.accounts
        guard let currency = session.profile?.displayCurrency else { return .loading }
        if store.accounts.isEmpty, store.state == .idle || store.state == .loading { return .loading }
        switch AccountsSummary.make(store.accounts, displayCurrency: currency) {
        case .empty: return .empty
        case let .total(total, excluded): return .total(total, excluded: excluded)
        case .unavailable: return .unavailable
        }
    }
}

nonisolated enum Greeting {
    static func forNow(_ date: Date = .now, calendar: Calendar = .current, name: String? = nil) -> LocalizedStringResource {
        let hour = calendar.component(.hour, from: date)
        if let name, !name.isEmpty {
            switch hour {
            case 5..<12: return "Good morning, \(name)"
            case 12..<17: return "Good afternoon, \(name)"
            default: return "Good evening, \(name)"
            }
        }
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        default: return "Good evening"
        }
    }
}

#Preview {
    HomeView(session: AppSession(api: nil))
}
