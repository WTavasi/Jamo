import Charts
import SwiftUI

/// All transactions, newest first and grouped by day, with this month's spending by category
/// on top and a search over what is loaded (DESIGN.md §14.8). Manual entries for now.
struct ActivityView: View {
    let session: AppSession
    @State private var adding = false
    @State private var editing: Transaction?
    @State private var query = ""
    @State private var pagingMessage: String?

    private var store: TransactionsStore { session.transactions }
    private var accounts: [Account] { session.accounts.accounts }
    private var displayCurrency: String { session.profile?.displayCurrency ?? "KES" }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text("Activity"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add transaction", systemImage: "plus") { adding = true }
                            .disabled(accounts.isEmpty)
                            .accessibilityIdentifier("activity-add")
                    }
                }
                .sheet(isPresented: $adding) {
                    TransactionForm(store: store, accounts: accounts, mode: .add)
                }
                .sheet(item: $editing) { transaction in
                    TransactionForm(store: store, accounts: accounts, mode: .edit(transaction))
                }
                .task {
                    await session.accounts.loadIfNeeded()
                    await store.loadIfNeeded()
                    await session.rates.loadIfNeeded()
                }
        }
    }

    @ViewBuilder private var content: some View {
        if store.transactions.isEmpty {
            switch store.state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                ContentUnavailableView {
                    Label("Activity didn't load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await store.reload() } }
                }
            case .loaded:
                if accounts.isEmpty {
                    EmptyState(
                        title: "No activity yet",
                        systemImage: "list.bullet.rectangle",
                        message: "Add an account first, then record money going in and out of it here."
                    )
                } else {
                    EmptyState(
                        title: "No activity yet",
                        systemImage: "list.bullet.rectangle",
                        message: "Record money going in and out of your accounts. Each one updates the account's balance."
                    )
                    .safeAreaInset(edge: .bottom) {
                        PrimaryButton(title: "Add transaction") { adding = true }.padding()
                    }
                }
            }
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if query.isEmpty, let summary {
                Section { SpendingChart(summary: summary, complete: store.monthComplete) }
            }
            ForEach(days, id: \.day) { group in
                Section {
                    ForEach(group.items) { transaction in
                        Button { editing = transaction } label: {
                            TransactionRow(transaction: transaction, accountName: accountName(transaction.accountId))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Edit or remove")
                    }
                } header: {
                    Text(group.day, format: .dateTime.weekday(.wide).day().month(.wide))
                }
            }
            if store.hasMore, query.isEmpty {
                Section {
                    Button("Show earlier") {
                        Task { pagingMessage = await store.loadMore() }
                    }
                    if let pagingMessage { FormMessage(text: pagingMessage) }
                }
            }
        }
        .searchable(text: $query, prompt: Text("Search loaded transactions"))
        .refreshable {
            await store.reload()
            await session.accounts.reload()
        }
    }

    private var summary: SpendingSummary? {
        SpendingSummary.make(store.transactions, since: store.monthStart, displayCurrency: displayCurrency, rates: session.rates.rates)
    }

    private var filtered: [Transaction] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return store.transactions }
        return store.transactions.filter {
            $0.description.localizedStandardContains(needle) || ($0.counterparty?.localizedStandardContains(needle) ?? false)
        }
    }

    private var days: [(day: Date, items: [Transaction])] {
        let calendar = Calendar.current
        var groups: [(day: Date, items: [Transaction])] = []
        for transaction in filtered {
            let day = calendar.startOfDay(for: transaction.postedAt)
            if groups.last?.day == day {
                groups[groups.count - 1].items.append(transaction)
            } else {
                groups.append((day, [transaction]))
            }
        }
        return groups
    }

    private func accountName(_ id: String) -> String? {
        accounts.first { $0.id == id }?.name
    }
}

/// One transaction: category tile, description, account and counterparty, signed amount.
struct TransactionRow: View {
    let transaction: Transaction
    let accountName: String?

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: transaction.category.systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color(.cardBase), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(transaction.description)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.s)
            Text(Self.signed(transaction.amount))
                .font(.body.monospacedDigit())
                .foregroundStyle(transaction.amount.minorUnits > 0 ? Color(.growth) : .primary)
                .multilineTextAlignment(.trailing)
                .privacySensitive()
        }
        .padding(.vertical, Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        [accountName, transaction.counterparty].compactMap(\.self).joined(separator: " · ")
    }

    /// Money in carries a plus sign; money out keeps its minus.
    static func signed(_ amount: Money) -> String {
        amount.minorUnits > 0 ? "+" + amount.formatted() : amount.formatted()
    }
}

/// This month's spending by category, in the display currency.
struct SpendingChart: View {
    let summary: SpendingSummary
    let complete: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Spent this month")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Text(summary.basis.formattedTotal)
                .font(.title2.weight(.semibold).monospacedDigit())
                .privacySensitive()
            if !summary.byCategory.isEmpty {
                Chart(summary.byCategory) { item in
                    BarMark(
                        x: .value("Amount", Int(item.amount.minorUnits)),
                        y: .value("Category", String(localized: item.category.title))
                    )
                    .foregroundStyle(Color(.cardAccent))
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(summary.byCategory.count) * 28 + 8)
                .accessibilityLabel("Spending by category")
                .privacySensitive()
            }
            if let note = summary.basis.note() {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if !complete {
                Text("Only your most recent transactions are counted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Spacing.xxs)
    }
}

#Preview {
    ActivityView(session: AppSession(api: nil))
}
