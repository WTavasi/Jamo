import SwiftUI

/// Home answers "How much do I have, what changed, and what needs my attention?" without a
/// tap (DESIGN.md §14.1, §14.8). The total, account balances and this month's spending are
/// real, and goals open from their tile; upcoming and markets arrive in later slices.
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
                            spentTile
                            InfoTile(title: "Upcoming", systemImage: "calendar", detail: "Nothing due")
                            NavigationLink { GoalsView(session: session) } label: { goalsTile }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("home-goals")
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
                                        AccountRow(
                                            account: account, displayCurrency: session.profile?.displayCurrency, rates: session.rates.rates
                                        )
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
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        session.balancesHidden.toggle()
                    } label: {
                        Image(systemName: session.balancesHidden ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(session.balancesHidden ? "Show balances" : "Hide balances")
                    .accessibilityIdentifier("home-hide-balances")
                }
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
            .task {
                await session.accounts.loadIfNeeded()
                await session.transactions.loadIfNeeded()
                await session.goals.loadIfNeeded()
                await session.rates.loadIfNeeded()
            }
            .refreshable {
                await session.accounts.reload()
                await session.transactions.reload()
                await session.goals.reload()
                await session.rates.reload()
            }
        }
    }

    /// The goal nearest its due date (or the first), with its progress; tapping opens Goals.
    @ViewBuilder private var goalsTile: some View {
        let goals = session.goals.goals
        let next = goals.min { ($0.dueDate ?? .distantEnd) < ($1.dueDate ?? .distantEnd) }
        if let next, let progress = GoalProgress.make(next, accounts: session.accounts.accounts) {
            InfoTile(
                title: "Goals",
                systemImage: "target",
                amount: "\(progress.percent)%",
                footnote: Text(goals.count == 1 ? "\(next.name)" : "\(next.name) and \(goals.count - 1) more")
            )
        } else {
            InfoTile(title: "Goals", systemImage: "target", detail: goals.isEmpty ? "No goals yet" : "See your goals")
        }
    }

    /// Money out this month in the display currency (transfers excluded).
    @ViewBuilder private var spentTile: some View {
        let store = session.transactions
        if store.state == .loaded, let currency = session.profile?.displayCurrency,
           let summary = SpendingSummary.make(
               store.transactions, since: store.monthStart, displayCurrency: currency, rates: session.rates.rates
           ),
           summary.total.minorUnits > 0 || !summary.excluded.isEmpty {
            InfoTile(
                title: "Spent this month",
                systemImage: "cart",
                amount: summary.basis.formattedTotal,
                footnote: summary.byCategory.first.map { Text("Most on \(Text($0.category.title))") }
            )
            .accessibilityIdentifier("home-spent")
        } else {
            InfoTile(title: "Spent", systemImage: "cart", detail: "Nothing yet")
        }
    }

    private var cardState: BalanceCard.State {
        let store = session.accounts
        guard let currency = session.profile?.displayCurrency else { return .loading }
        if store.accounts.isEmpty, store.state == .idle || store.state == .loading { return .loading }
        switch AccountsSummary.make(store.accounts, displayCurrency: currency, rates: session.rates.rates) {
        case .empty: return .empty
        case let .total(total): return .total(total)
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
