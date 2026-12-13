import SwiftUI

/// Choose the display currency (DESIGN.md §6.2: a valid session, no step-up). Totals convert
/// into it where a rate exists; accounts keep their own currency. `close` returns to Profile
/// once the server has saved the choice; a failure stays here with the reason.
struct DisplayCurrencyPicker: View {
    let session: AppSession
    let close: () -> Void
    @State private var saving: String?
    @State private var message: String?

    private var current: String? { session.profile?.displayCurrency }

    var body: some View {
        List {
            if let message { Section { FormMessage(text: message) } }
            Section {
                ForEach(SignUpFlow.currencies, id: \.self) { code in
                    Button { choose(code) } label: {
                        HStack {
                            Text(AccountForm.currencyTitle(code)).foregroundStyle(.primary)
                            Spacer()
                            if saving == code {
                                ProgressView()
                            } else if code == current {
                                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Selected")
                            }
                        }
                    }
                    .disabled(saving != nil)
                    .accessibilityIdentifier("currency-\(code)")
                }
            }
        }
        .navigationTitle(Text("Display currency"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ code: String) {
        guard saving == nil else { return }
        guard code != current else { return close() }
        saving = code
        message = nil
        Task {
            let failure = await session.setDisplayCurrency(code)
            saving = nil
            if let failure { message = failure } else { close() }
        }
    }
}
