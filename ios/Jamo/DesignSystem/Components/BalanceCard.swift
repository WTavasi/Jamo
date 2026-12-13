import SwiftUI

/// The Jamo card: the signature net-worth card on Home (DESIGN.md §14.2).
/// Solid colours, never Liquid Glass: glass is for controls, not content (§14.5).
/// Other currencies are converted where a rate exists, marked "≈" with the rates' source and age.
struct BalanceCard: View {
    enum State: Equatable {
        case loading
        case empty
        /// The total in the display currency (ADR-0014).
        case total(ConvertedTotal)
        case unavailable
    }

    let state: State

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Net worth")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
            switch state {
            case .loading:
                ProgressView()
                    .tint(.white)
                    .frame(minHeight: 44)
            case .empty:
                Text("No accounts yet")
                    .font(.balance(.title))
                    .foregroundStyle(.white)
                note("Add an account to see everything you own in one place.")
            case let .total(total):
                Text(total.formattedTotal)
                    .font(.balance(.title))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .privacySensitive()
                    .accessibilityIdentifier("net-worth-total")
                if let text = total.note() {
                    note(Text(text))
                }
            case .unavailable:
                Text("Total unavailable")
                    .font(.balance(.title))
                    .foregroundStyle(.white)
                note("Your balances are too large to add up here. Each account still shows its own balance.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.l)
        .background {
            RoundedRectangle(cornerRadius: Radius.heroCard, style: .continuous)
                .fill(LinearGradient(
                    // Fixed evergreen at both ends: the dark-mode accent is too light for white text.
                    colors: [Color(.cardBase), Color(.cardAccent)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        }
        .overlay(alignment: .topLeading) {
            // Gold sheen: a short highlight along the top edge, not a border (design-system.md
            // §11.4). The tilt effect is added with real data and is off with Reduce Motion (§14.6).
            GeometryReader { proxy in
                Capsule()
                    .fill(LinearGradient(colors: [.clear, Color(.gold), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * 0.45, height: 1.5)
                    .offset(x: proxy.size.width * 0.08)
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        note(Text(text))
    }

    private func note(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview {
    VStack {
        BalanceCard(state: .empty)
        BalanceCard(state: .total(ConvertedTotal(
            total: Money(minorUnits: 125_005_000, currency: "KES"), converted: [], excluded: ["USD"], rates: []
        )))
    }
    .padding()
}
