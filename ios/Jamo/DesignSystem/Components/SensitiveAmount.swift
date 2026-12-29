import SwiftUI

extension View {
    /// An amount (DESIGN.md §14.11): redacted in widgets, the app switcher and while balances are
    /// hidden. While hidden, VoiceOver hears "Hidden" rather than the amount, so it is not read
    /// aloud either.
    func sensitiveAmount(_ isSensitive: Bool = true) -> some View {
        modifier(SensitiveAmount(isSensitive: isSensitive))
    }
}

private struct SensitiveAmount: ViewModifier {
    @Environment(\.redactionReasons) private var reasons
    let isSensitive: Bool

    func body(content: Content) -> some View {
        if isSensitive, reasons.contains(.privacy) {
            content.privacySensitive().accessibilityLabel(Text("Hidden"))
        } else {
            content.privacySensitive(isSensitive)
        }
    }
}
