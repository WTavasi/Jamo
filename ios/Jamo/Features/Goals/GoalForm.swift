import SwiftUI

/// Set, change or remove a goal (threat model phase-2-goals). The currency is fixed once set;
/// only accounts in that currency can be linked. Without a link the user types what is saved.
struct GoalForm: View {
    enum Mode {
        case add(defaultCurrency: String)
        case edit(Goal)
    }

    @Environment(\.dismiss) private var dismiss
    let store: GoalsStore
    let accounts: [Account]
    let mode: Mode

    @State private var name: String
    @State private var currency: String
    @State private var targetText: String
    @State private var savedText: String
    @State private var linkedAccountId: String?
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var message: String?
    @State private var isBusy = false
    @State private var confirmingRemove = false

    init(store: GoalsStore, accounts: [Account], mode: Mode) {
        self.store = store
        self.accounts = accounts
        self.mode = mode
        let nextYear = Calendar.current.date(byAdding: .year, value: 1, to: .now) ?? .now
        switch mode {
        case let .add(defaultCurrency):
            _name = State(initialValue: "")
            _currency = State(initialValue: defaultCurrency)
            _targetText = State(initialValue: "")
            _savedText = State(initialValue: "")
            _linkedAccountId = State(initialValue: nil)
            _hasDueDate = State(initialValue: false)
            _dueDate = State(initialValue: nextYear)
        case let .edit(goal):
            _name = State(initialValue: goal.name)
            _currency = State(initialValue: goal.target.currency)
            _targetText = State(initialValue: goal.target.editableText())
            _savedText = State(initialValue: goal.saved.minorUnits == 0 ? "" : goal.saved.editableText())
            _linkedAccountId = State(initialValue: goal.linkedAccountId)
            _hasDueDate = State(initialValue: goal.dueDate != nil)
            _dueDate = State(initialValue: goal.dueDate?.date() ?? nextYear)
        }
    }

    private var editing: Goal? {
        if case let .edit(goal) = mode { return goal }
        return nil
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var target: Money? { Money.parse(targetText, currency: currency).flatMap { $0.minorUnits > 0 ? $0 : nil } }
    /// Empty means nothing saved yet.
    private var saved: Money? {
        savedText.isEmpty ? .zero(currency) : Money.parse(savedText, currency: currency).flatMap { $0.minorUnits >= 0 ? $0 : nil }
    }
    private var linkable: [Account] { accounts.filter { $0.balance.currency == currency } }
    private var due: CalendarDate? { hasDueDate ? CalendarDate(date: dueDate) : nil }

    private var canSave: Bool {
        AccountForm.isValidName(trimmedName) && target != nil && (linkedAccountId != nil || saved != nil)
            && (!hasDueDate || due != nil) && !isBusy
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
                    TextField("Name", text: $name, prompt: Text("For example, School fees"))
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("goal-name")
                    if editing == nil {
                        Picker("Currency", selection: $currency) {
                            ForEach(SignUpFlow.currencies, id: \.self) { Text(AccountForm.currencyTitle($0)).tag($0) }
                        }
                        .onChange(of: currency) { linkedAccountId = nil }
                    } else {
                        LabeledContent("Currency", value: AccountForm.currencyTitle(currency))
                    }
                    LabeledContent("Target") {
                        TextField("Target", text: $targetText, prompt: Text(Money.zero(currency).editableText()))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("goal-target")
                            .privacySensitive()
                    }
                }

                Section {
                    Picker("Track with", selection: $linkedAccountId) {
                        Text("Saved by hand").tag(String?.none)
                        ForEach(linkable) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .accessibilityIdentifier("goal-link")
                    if linkedAccountId == nil {
                        LabeledContent("Saved so far") {
                            TextField("Saved so far", text: $savedText, prompt: Text(Money.zero(currency).editableText()))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("goal-saved")
                                .privacySensitive()
                        }
                    }
                } footer: {
                    Text(linkedAccountId == nil
                         ? "Update this as you save, or link an account in \(currency) to follow its balance."
                         : "Progress follows this account's balance.")
                }

                Section {
                    Toggle("Due date", isOn: $hasDueDate.animation())
                    if hasDueDate {
                        DatePicker("By", selection: $dueDate, in: .now...Self.latest, displayedComponents: .date)
                    }
                }

                if let message { Section { FormMessage(text: message) } }

                if editing != nil {
                    Section {
                        Button("Remove goal", role: .destructive) { confirmingRemove = true }
                            .disabled(isBusy)
                            .accessibilityIdentifier("goal-remove")
                    }
                }
            }
            .navigationTitle(editing == nil ? Text("Add goal") : Text("Edit goal"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isBusy {
                        ProgressView()
                    } else {
                        Button("Save") { save() }.disabled(!canSave).accessibilityIdentifier("goal-save")
                    }
                }
            }
            .confirmationDialog("Remove \"\(trimmedName)\"?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Remove goal", role: .destructive) { remove() }
            } message: {
                Text("The goal is deleted. Linked accounts are not changed.")
            }
            .interactiveDismissDisabled(isBusy)
        }
    }

    private func save() {
        guard let target, canSave else { return }
        isBusy = true
        message = nil
        let savedWire = linkedAccountId == nil ? saved?.wireMinorUnits : nil
        Task {
            let failure: String?
            if let editing {
                failure = await change(editing, target: target, savedWire: savedWire)
            } else {
                failure = await store.add(NewGoalRequest(
                    name: trimmedName, targetMinor: target.wireMinorUnits, currency: currency,
                    savedMinor: savedWire, linkedAccountId: linkedAccountId, dueDate: due?.wire
                ))
            }
            isBusy = false
            if let failure { message = failure } else { dismiss() }
        }
    }

    private func change(_ goal: Goal, target: Money, savedWire: String?) async -> String? {
        var change = GoalChangeRequest(id: goal.id)
        if trimmedName != goal.name { change.name = trimmedName }
        if target != goal.target { change.targetMinor = target.wireMinorUnits }
        if let savedWire, savedWire != goal.saved.wireMinorUnits { change.savedMinor = savedWire }
        if linkedAccountId != goal.linkedAccountId {
            if let linkedAccountId { change.linkedAccountId = linkedAccountId } else { change.clearLink = true }
        }
        if due != goal.dueDate {
            if let due { change.dueDate = due.wire } else { change.clearDueDate = true }
        }
        return change.isEmpty ? nil : await store.change(change)
    }

    private func remove() {
        guard let editing else { return }
        isBusy = true
        Task {
            let failure = await store.remove(id: editing.id)
            isBusy = false
            if let failure { message = failure } else { dismiss() }
        }
    }

    static let latest = CalendarDate(year: 2100, month: 12, day: 31)?.date() ?? .distantFuture
}
