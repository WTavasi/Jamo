import SwiftUI

/// Record, change or remove a manual transaction (threat model phase-2-transactions). The
/// amount is typed as a positive number and the direction chosen separately, so no one has to
/// type a minus sign. It moves the account's balance; the currency is the account's.
struct TransactionForm: View {
    enum Mode {
        case add
        case edit(Transaction)
    }

    enum Direction: Hashable { case moneyOut, moneyIn }

    @Environment(\.dismiss) private var dismiss
    let store: TransactionsStore
    let accounts: [Account]
    let mode: Mode

    @State private var accountId: String
    @State private var direction: Direction
    @State private var amountText: String
    @State private var description: String
    @State private var counterparty: String
    @State private var category: TransactionCategory
    @State private var postedAt: Date
    @State private var message: String?
    @State private var isBusy = false
    @State private var confirmingRemove = false

    init(store: TransactionsStore, accounts: [Account], mode: Mode) {
        self.store = store
        self.accounts = accounts
        self.mode = mode
        switch mode {
        case .add:
            _accountId = State(initialValue: accounts.first?.id ?? "")
            _direction = State(initialValue: .moneyOut)
            _amountText = State(initialValue: "")
            _description = State(initialValue: "")
            _counterparty = State(initialValue: "")
            _category = State(initialValue: .food)
            _postedAt = State(initialValue: .now)
        case let .edit(transaction):
            _accountId = State(initialValue: transaction.accountId)
            _direction = State(initialValue: transaction.amount.minorUnits < 0 ? .moneyOut : .moneyIn)
            // At most 18 digits on the wire, so abs() cannot overflow.
            let magnitude = Money(minorUnits: abs(transaction.amount.minorUnits), currency: transaction.amount.currency)
            _amountText = State(initialValue: magnitude.editableText())
            _description = State(initialValue: transaction.description)
            _counterparty = State(initialValue: transaction.counterparty ?? "")
            _category = State(initialValue: transaction.category)
            _postedAt = State(initialValue: transaction.postedAt)
        }
    }

    private var editing: Transaction? {
        if case let .edit(transaction) = mode { return transaction }
        return nil
    }

    private var currency: String { accounts.first { $0.id == accountId }?.balance.currency ?? "KES" }
    private var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCounterparty: String { counterparty.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The signed amount: positive text, sign from the direction; zero and negatives refused.
    private var amount: Money? {
        guard let typed = Money.parse(amountText, currency: currency), typed.minorUnits > 0 else { return nil }
        return Money(minorUnits: direction == .moneyOut ? -typed.minorUnits : typed.minorUnits, currency: currency)
    }

    private var canSave: Bool {
        amount != nil && Self.isValidText(trimmedDescription, max: 100)
            && (trimmedCounterparty.isEmpty || Self.isValidText(trimmedCounterparty, max: 60))
            && !accountId.isEmpty && !isBusy
    }

    /// Forms show their values even while balances are hidden: opening one is deliberate, and an
    /// amount cannot be edited unseen (threat model phase-2-hide-balances).
    var body: some View {
        form.unredacted()
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Direction", selection: $direction) {
                        Text("Money out").tag(Direction.moneyOut)
                        Text("Money in").tag(Direction.moneyIn)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("transaction-direction")
                }

                Section {
                    LabeledContent("Amount") {
                        TextField("Amount", text: $amountText, prompt: Text(Money.zero(currency).editableText()))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("transaction-amount")
                            .privacySensitive()
                    }
                    if editing == nil {
                        Picker("Account", selection: $accountId) {
                            ForEach(accounts) { account in
                                Text("\(account.name) (\(account.balance.currency))").tag(account.id)
                            }
                        }
                        .accessibilityIdentifier("transaction-account")
                    } else {
                        LabeledContent("Account", value: accounts.first { $0.id == accountId }?.name ?? "")
                    }
                } footer: {
                    if let amount {
                        Text(direction == .moneyOut
                             ? "Takes \(Money(minorUnits: -amount.minorUnits, currency: currency).formatted()) off the account's balance."
                             : "Adds \(amount.formatted()) to the account's balance.")
                    } else if !amountText.isEmpty {
                        Text("Enter an amount above zero with at most \(Money.fractionDigits(for: currency)) decimal places.")
                    }
                }

                Section {
                    TextField("Description", text: $description, prompt: Text("For example, Lunch"))
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("transaction-description")
                    TextField("Paid to or from (optional)", text: $counterparty)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("transaction-counterparty")
                    Picker("Category", selection: $category) {
                        ForEach(TransactionCategory.allCases, id: \.self) { item in
                            Label { Text(item.title) } icon: { Image(systemName: item.systemImage) }.tag(item)
                        }
                    }
                    .accessibilityIdentifier("transaction-category")
                    DatePicker("Date", selection: $postedAt, in: Self.earliest...Date.now)
                }

                if let message {
                    Section { FormMessage(text: message) }
                }

                if editing != nil {
                    Section {
                        Button("Remove transaction", role: .destructive) { confirmingRemove = true }
                            .disabled(isBusy)
                            .accessibilityIdentifier("transaction-remove")
                    }
                }
            }
            .navigationTitle(editing == nil ? Text("Add transaction") : Text("Edit transaction"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isBusy {
                        ProgressView()
                    } else {
                        Button("Save") { save() }
                            .disabled(!canSave)
                            .accessibilityIdentifier("transaction-save")
                    }
                }
            }
            .confirmationDialog("Remove this transaction?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Remove transaction", role: .destructive) { remove() }
            } message: {
                Text("Its amount goes back onto the account's balance.")
            }
            .interactiveDismissDisabled(isBusy)
        }
    }

    private func save() {
        guard let amount, canSave else { return }
        isBusy = true
        message = nil
        Task {
            let failure: String?
            if let editing {
                var change = TransactionChangeRequest(id: editing.id)
                if amount != editing.amount { change.amountMinor = amount.wireMinorUnits }
                if trimmedDescription != editing.description { change.description = trimmedDescription }
                if trimmedCounterparty != (editing.counterparty ?? "") {
                    if trimmedCounterparty.isEmpty { change.clearCounterparty = true } else { change.counterparty = trimmedCounterparty }
                }
                if category != editing.category { change.category = category }
                if postedAt != editing.postedAt { change.postedAt = WireDate.string(postedAt) }
                failure = change.isEmpty ? nil : await store.change(change)
            } else {
                failure = await store.add(NewTransactionRequest(
                    accountId: accountId,
                    amountMinor: amount.wireMinorUnits,
                    description: trimmedDescription,
                    counterparty: trimmedCounterparty.isEmpty ? nil : trimmedCounterparty,
                    category: category,
                    postedAt: WireDate.string(postedAt)
                ))
            }
            isBusy = false
            if let failure { message = failure } else { dismiss() }
        }
    }

    private func remove() {
        guard let editing else { return }
        isBusy = true
        message = nil
        Task {
            let failure = await store.remove(id: editing.id)
            isBusy = false
            if let failure { message = failure } else { dismiss() }
        }
    }

    // MARK: Rules shared with the server (backend/src/common/contracts/transactions.ts)

    static let earliest = Date(timeIntervalSince1970: 946_684_800) // 2000-01-01T00:00:00Z

    /// 1…max characters, counted as the server counts them (UTF-16 units), with no control,
    /// format, private-use or unassigned characters.
    static func isValidText(_ text: String, max: Int) -> Bool {
        (1...max).contains(text.utf16.count) && text.range(of: #"^\P{C}+$"#, options: .regularExpression) != nil
    }
}
