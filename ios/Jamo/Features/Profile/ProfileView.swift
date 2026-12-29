import SwiftUI

/// Profile and the entry to the Security Centre (DESIGN.md §14.7, §14.8).
/// Phase 1: your name, the Security Centre, appearance and sign-out.
struct ProfileView: View {
    @Environment(\.dismiss) private var dismiss
    let session: AppSession
    @State private var confirmingSignOut = false
    /// Profile's own navigation, so a screen can return here when its work is done.
    @State private var path: [Route] = []

    enum Route: Hashable { case displayCurrency }
    @AppStorage(AppearancePreference.storageKey) private var appearance = AppearancePreference.system

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let profile = session.profile {
                    Section {
                        LabeledContent("Name", value: profile.preferredName)
                        LabeledContent("Country", value: SignUpFlow.displayName(country: profile.country))
                    }
                    .privacySensitive()
                    Section {
                        NavigationLink(value: Route.displayCurrency) {
                            LabeledContent("Display currency", value: profile.displayCurrency)
                        }
                        .accessibilityIdentifier("profile-display-currency")
                    } footer: {
                        Text("Totals are shown in this currency. Accounts keep their own.")
                    }
                }
                Section {
                    NavigationLink {
                        SecurityCentreView(session: session)
                    } label: {
                        Label("Security Centre", systemImage: "lock.shield")
                    }
                    .accessibilityIdentifier("profile-security-centre")
                }
                Section {
                    Toggle(isOn: Binding(get: { session.hideBalancesByDefault }, set: { session.setHideBalancesByDefault($0) })) {
                        Label("Hide balances when Jamo opens", systemImage: "eye.slash")
                    }
                    .accessibilityIdentifier("profile-hide-balances")
                } footer: {
                    Text("Amounts show as placeholders until you tap the eye on Home.")
                }
                Section {
                    Picker(selection: $appearance) {
                        ForEach(AppearancePreference.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    } label: {
                        Label("Appearance", systemImage: "circle.lefthalf.filled")
                    }
                    .accessibilityIdentifier("profile-appearance")
                }
                Section {
                    NavigationLink {
                        PrivacyView(session: session)
                    } label: {
                        Label("Privacy", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("profile-privacy")
                } footer: {
                    Text("Export a copy of your data.")
                }
                Section {
                    row("Notifications", systemImage: "bell")
                    row("Help", systemImage: "questionmark.circle")
                } footer: {
                    Text("Coming soon.")
                }
                Section {
                    Button("Sign out", role: .destructive) { confirmingSignOut = true }
                        .confirmationDialog(
                            "Sign out of Jamo on this phone?", isPresented: $confirmingSignOut, titleVisibility: .visible
                        ) {
                            Button("Sign out", role: .destructive) {
                                dismiss()
                                Task { await session.signOut() }
                            }
                        }
                } footer: {
                    Text("Signing out removes this phone's keys and PIN. You'll need your password and authenticator to sign in again.")
                }
            }
            .navigationTitle(Text("Profile"))
            // Profile shows no amounts; hiding balances must not blank the name or Security Centre.
            .unredacted()
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .displayCurrency: DisplayCurrencyPicker(session: session) { path.removeAll() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(.secondary)
    }
}

#Preview {
    ProfileView(session: AppSession(api: nil))
}
