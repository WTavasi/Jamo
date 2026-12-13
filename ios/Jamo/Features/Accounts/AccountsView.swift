import SwiftUI

/// All accounts grouped by type, with add (DESIGN.md §14.7, §14.8). Manual accounts only for
/// now; linking a bank and importing a statement arrive in Phase 3.
struct AccountsView: View {
    let session: AppSession
    @State private var adding = false
    @State private var editing: Account?

    private var store: AccountsStore { session.accounts }
    private var displayCurrency: String { session.profile?.displayCurrency ?? "KES" }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text("Accounts"))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add account", systemImage: "plus") { adding = true }
                            .accessibilityIdentifier("accounts-add")
                    }
                }
                .sheet(isPresented: $adding) {
                    AccountForm(store: store, mode: .add(defaultCurrency: displayCurrency))
                }
                .sheet(item: $editing) { account in
                    AccountForm(store: store, mode: .edit(account))
                }
                .task {
                    await store.loadIfNeeded()
                    await session.rates.loadIfNeeded()
                }
        }
    }

    @ViewBuilder private var content: some View {
        if store.accounts.isEmpty {
            switch store.state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                // The message is already localised (AuthMessages), so it is shown as is.
                ContentUnavailableView {
                    Label("Accounts didn't load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                }
                    .safeAreaInset(edge: .bottom) {
                        Button("Try again") { Task { await store.reload() } }
                            .buttonStyle(.jamoSecondary)
                            .padding()
                    }
            case .loaded:
                EmptyState(
                    title: "No accounts yet",
                    systemImage: "wallet.bifold",
                    message: "Add an account by hand to see its balance here and in your total on Home."
                )
                .safeAreaInset(edge: .bottom) {
                    PrimaryButton(title: "Add account") { adding = true }
                        .padding()
                }
            }
        } else {
            List {
                ForEach(AccountKind.allCases, id: \.self) { kind in
                    let group = store.accounts.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { account in
                                Button { editing = account } label: {
                                    AccountRow(account: account, displayCurrency: displayCurrency, rates: session.rates.rates)
                                }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Edit or remove")
                            }
                        } header: {
                            Label { Text(kind.title) } icon: { Image(systemName: kind.systemImage) }
                        }
                    }
                }
            }
            .refreshable { await store.reload() }
        }
    }
}

/// One account: initials tile, name, when the balance was set, and the balance.
struct AccountRow: View {
    let account: Account
    /// For an account in another currency, its balance converted, with the rate (ADR-0014).
    var displayCurrency: String?
    var rates = ExchangeRates.none

    var body: some View {
        HStack(spacing: Spacing.s) {
            AccountTile(initials: Self.initials(account.name), tint: Color(.cardBase))
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(account.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text("Updated \(account.balanceAt, format: .relative(presentation: .named))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.s)
            VStack(alignment: .trailing, spacing: Spacing.xxs) {
                Text(account.balance.formatted())
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.primary)
                if let displayCurrency, let converted = account.balance.converted(to: displayCurrency, rates: rates),
                   converted.currency != account.balance.currency,
                   let rate = ConvertedTotal.rateText(from: account.balance.currency, to: displayCurrency, rates: rates) {
                    Text("≈ \(converted.formatted()) · \(rate)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.trailing)
            .privacySensitive()
        }
        .padding(.vertical, Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "M-Pesa" → "MP", "Equity Bank" → "EB", "KCB" → "KC".
    static func initials(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.count >= 2, let first = words[0].first, let second = words[1].first {
            return String([first, second])
        }
        return String(name.filter { $0.isLetter || $0.isNumber }.prefix(2))
    }
}

#Preview {
    AccountsView(session: AppSession(api: nil))
}
