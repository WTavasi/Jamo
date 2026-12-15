import SwiftUI

/// Goals: gold rings, target, linked account and due date (DESIGN.md §14.8). Reached from
/// Home's goals tile. Projected completion needs balance history and comes later.
struct GoalsView: View {
    let session: AppSession
    @State private var adding = false
    @State private var editing: Goal?

    private var store: GoalsStore { session.goals }
    private var accounts: [Account] { session.accounts.accounts }
    private var displayCurrency: String { session.profile?.displayCurrency ?? "KES" }

    var body: some View {
        content
            .navigationTitle(Text("Goals"))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add goal", systemImage: "plus") { adding = true }
                        .accessibilityIdentifier("goals-add")
                }
            }
            .sheet(isPresented: $adding) {
                GoalForm(store: store, accounts: accounts, mode: .add(defaultCurrency: displayCurrency))
            }
            .sheet(item: $editing) { goal in
                GoalForm(store: store, accounts: accounts, mode: .edit(goal))
            }
            .task {
                await session.accounts.loadIfNeeded()
                await store.loadIfNeeded()
            }
    }

    @ViewBuilder private var content: some View {
        if store.goals.isEmpty {
            switch store.state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                ContentUnavailableView {
                    Label("Goals didn't load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await store.reload() } }
                }
            case .loaded:
                EmptyState(
                    title: "No goals yet",
                    systemImage: "target",
                    message: "Set something to save for. Link an account and its balance shows your progress."
                )
                .safeAreaInset(edge: .bottom) {
                    PrimaryButton(title: "Add goal") { adding = true }.padding()
                }
            }
        } else {
            List(store.goals) { goal in
                Button { editing = goal } label: {
                    GoalRow(
                        goal: goal,
                        progress: GoalProgress.make(goal, accounts: accounts),
                        accountName: accountName(goal.linkedAccountId)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint("Edit or remove")
            }
            .refreshable {
                await store.reload()
                await session.accounts.reload()
            }
        }
    }

    private func accountName(_ id: String?) -> String? {
        guard let id else { return nil }
        return accounts.first { $0.id == id }?.name
    }
}

struct GoalRow: View {
    let goal: Goal
    let progress: GoalProgress?
    let accountName: String?

    var body: some View {
        HStack(spacing: Spacing.m) {
            GoalRing(percent: progress?.percent ?? 0)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(goal.name).font(.body.weight(.medium))
                if let progress {
                    Text("\(progress.progress.formatted()) of \(goal.target.formatted())")
                        .font(.callout.monospacedDigit())
                        .sensitiveAmount()
                } else {
                    Text("Target \(goal.target.formatted())").font(.callout).sensitiveAmount()
                }
                // "… to go" is an amount.
                Text(details).font(.footnote).foregroundStyle(.secondary).sensitiveAmount()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Spacing.xs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts: [String] = []
        if let progress, progress.reached {
            parts.append(String(localized: "Reached"))
        } else if let progress {
            parts.append(String(localized: "\(progress.remaining.formatted()) to go"))
        }
        if let date = goal.dueDate?.date() {
            parts.append(String(localized: "by \(date.formatted(date: .abbreviated, time: .omitted))"))
        }
        parts.append(accountName.map { String(localized: "From \($0)") } ?? String(localized: "Saved by hand"))
        return parts.joined(separator: " · ")
    }
}
