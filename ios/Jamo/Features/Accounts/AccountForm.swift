import SwiftUI

/// Add a manual account, or change or remove one (DESIGN.md §6.2: owner, valid session; no
/// step-up). The currency is chosen once; changing it would change what the balance means.
struct AccountForm: View {
    enum Mode {
        case add(defaultCurrency: String)
        case edit(Account)
    }

    @Environment(\.dismiss) private var dismiss
    let store: AccountsStore
    let mode: Mode

    @State private var name: String
    @State private var kind: AccountKind
    @State private var currency: String
    @State private var balanceText: String
    @State private var message: String?
    @State private var isBusy = false
    @State private var confirmingRemove = false

    init(store: AccountsStore, mode: Mode) {
        self.store = store
        self.mode = mode
        switch mode {
        case let .add(defaultCurrency):
            _name = State(initialValue: "")
            _kind = State(initialValue: .mobileMoney)
            _currency = State(initialValue: defaultCurrency)
            _balanceText = State(initialValue: "")
        case let .edit(account):
            _name = State(initialValue: account.name)
            _kind = State(initialValue: account.kind)
            _currency = State(initialValue: account.balance.currency)
            _balanceText = State(initialValue: account.balance.editableText())
        }
    }

    private var editing: Account? {
        if case let .edit(account) = mode { return account }
        return nil
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var balance: Money? { Money.parse(balanceText, currency: currency) }
    private var nameIsValid: Bool { Self.isValidName(trimmedName) }
    private var canSave: Bool { nameIsValid && balance != nil && !isBusy }

    /// Forms show their values even while balances are hidden: opening one is deliberate, and an
    /// amount cannot be edited unseen (threat model phase-2-hide-balances).
    var body: some View {
        form.unredacted()
    }

    private var form: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("For example, M-Pesa"))
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("account-name")
                    Picker("Type", selection: $kind) {
                        ForEach(AccountKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("account-kind")
                } footer: {
                    if !trimmedName.isEmpty, !nameIsValid {
                        Text("Use up to 60 letters, numbers, spaces and simple punctuation.")
                    }
                }

                Section {
                    if editing == nil {
                        Picker("Currency", selection: $currency) {
                            ForEach(SignUpFlow.currencies, id: \.self) { code in
                                Text(Self.currencyTitle(code)).tag(code)
                            }
                        }
                        .accessibilityIdentifier("account-currency")
                    } else {
                        LabeledContent("Currency", value: Self.currencyTitle(currency))
                    }
                    LabeledContent("Balance") {
                        TextField("Balance", text: $balanceText, prompt: Text(Money.zero(currency).editableText()))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("account-balance")
                            .privacySensitive()
                    }
                } footer: {
                    balanceFooter
                }

                if let message {
                    Section { FormMessage(text: message) }
                }

                if editing != nil {
                    Section {
                        Button("Remove account", role: .destructive) { confirmingRemove = true }
                            .disabled(isBusy)
                            .accessibilityIdentifier("account-remove")
                    }
                }
            }
            .navigationTitle(editing == nil ? Text("Add account") : Text("Edit account"))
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
                            .accessibilityIdentifier("account-save")
                    }
                }
            }
            .confirmationDialog(
                "Remove \"\(trimmedName)\"?",
                isPresented: $confirmingRemove,
                titleVisibility: .visible
            ) {
                Button("Remove account", role: .destructive) { remove() }
            } message: {
                Text("Its name, balance and transactions are deleted from Jamo straight away.")
            }
            .interactiveDismissDisabled(isBusy)
        }
    }

    @ViewBuilder private var balanceFooter: some View {
        if balanceText.isEmpty {
            Text("What the account holds today. Use a minus sign for money you owe.")
        } else if let balance {
            Text("Saved as \(balance.formatted())")
        } else {
            Text("Enter a number with at most \(Money.fractionDigits(for: currency)) decimal places.")
        }
    }

    private func save() {
        guard let balance, canSave else { return }
        isBusy = true
        message = nil
        Task {
            let failure: String?
            if let editing {
                var change = AccountChangeRequest(id: editing.id)
                if trimmedName != editing.name { change.name = trimmedName }
                if kind != editing.kind { change.kind = kind }
                if balance != editing.balance { change.balanceMinor = balance.wireMinorUnits }
                let nothingChanged = change.name == nil && change.kind == nil && change.balanceMinor == nil
                failure = nothingChanged ? nil : await store.change(change)
            } else {
                failure = await store.add(NewAccountRequest(
                    kind: kind, name: trimmedName, currency: currency, balanceMinor: balance.wireMinorUnits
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

    // MARK: Rules shared with the server (backend/src/common/contracts/accounts.ts)

    /// 1–60 characters (UTF-16 units, as the server counts them): letters, marks, digits,
    /// spaces and everyday punctuation.
    static func isValidName(_ name: String) -> Bool {
        (1...60).contains(name.utf16.count)
            && name.range(of: #"^[\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N} '’.,()&/#+-]*$"#, options: .regularExpression) != nil
    }

    static func currencyTitle(_ code: String) -> String {
        guard let name = Locale.current.localizedString(forCurrencyCode: code) else { return code }
        return "\(code) – \(name)"
    }
}
