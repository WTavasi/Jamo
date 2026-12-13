import SwiftUI

// The flow template and form controls (design-system.md §3.3, §8, §9, §11). Every step of
// sign-up, sign-in, recovery, app lock and step-up is built from these, so they look the same.

/// The one screen template: title, an optional line that adds information, the content, and
/// the actions pinned at the bottom (above the keyboard when it is open).
struct FlowScreen<Content: View, Actions: View>: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var message: String?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    init(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey? = nil,
        message: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.detail = detail
        self.message = message
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        GeometryReader { proxy in
            let margin = Spacing.screenMargin(for: proxy.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    StepHeader(title: title, detail: detail)
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        content
                        FormMessage(text: message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.xl)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Spacing.xs) { actions }
                    .padding(.horizontal, margin)
                    .padding(.top, Spacing.xs)
                    .padding(.bottom, Spacing.m)
                    .background(Color(.systemBackground))
            }
        }
        .background(Color(.systemBackground))
    }
}

/// The screen title, and at most one line under it. The line is only for information the title
/// can't carry: an address, a device's name, a consequence (design-system.md §9).
struct StepHeader: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Buttons

/// Primary, secondary, destructive and text buttons (design-system.md §11.1). Primary is the
/// one main action of a screen; there is never more than one.
struct JamoButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, text }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        JamoButtonBody(kind: kind, configuration: configuration)
    }
}

private struct JamoButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let kind: JamoButtonStyle.Kind
    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, Spacing.m)
            .frame(maxWidth: .infinity, minHeight: kind == .text ? TouchTarget.minimum : ControlHeight.large)
            .background(background, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }

    private var foreground: Color {
        guard isEnabled else { return Color(.secondaryLabel) }
        // A destructive text button ("Sign out" on the lock) reads in `loss`, like the filled kind.
        if configuration.role == .destructive, kind != .primary { return Color(.loss) }
        switch kind {
        case .primary: return Color(.systemBackground)
        case .secondary, .text: return .accentColor
        case .destructive: return Color(.loss)
        }
    }

    private var background: Color {
        switch kind {
        case .primary: isEnabled ? .accentColor : Color(.tertiarySystemFill)
        case .secondary, .destructive: Color(.tertiarySystemFill)
        case .text: .clear
        }
    }
}

extension ButtonStyle where Self == JamoButtonStyle {
    static var jamoPrimary: JamoButtonStyle { JamoButtonStyle(kind: .primary) }
    static var jamoSecondary: JamoButtonStyle { JamoButtonStyle(kind: .secondary) }
    static var jamoDestructive: JamoButtonStyle { JamoButtonStyle(kind: .destructive) }
    static var jamoText: JamoButtonStyle { JamoButtonStyle(kind: .text) }
}

/// The one main action of a screen. Shows progress and stays disabled while busy.
struct PrimaryButton: View {
    let title: LocalizedStringKey
    var isBusy = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(isBusy ? 0 : 1)
                if isBusy { ProgressView().tint(Color(.systemBackground)) }
            }
        }
        .buttonStyle(.jamoPrimary)
        .disabled(isBusy || !isEnabled)
    }
}

// MARK: Fields

/// A text or secure field with its label above it: filled, no border; a ring in `accent` while
/// typing, or in `loss` when the value is wrong (design-system.md §8, §11.2). The label is also
/// the field's VoiceOver label, so the field itself needs no placeholder.
struct LabeledField<Field: View>: View {
    let label: LocalizedStringKey
    var footer: LocalizedStringKey?
    var isInvalid = false
    var focusOnAppear = false
    @ViewBuilder let field: Field
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            FieldLabel(label)
                .accessibilityHidden(true)
            field
                .focused($focused)
                .accessibilityLabel(Text(label))
                .padding(.horizontal, Spacing.m)
                .frame(maxWidth: .infinity, minHeight: ControlHeight.large, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: shape)
                .overlay {
                    if isInvalid || focused {
                        shape.strokeBorder(isInvalid ? Color(.loss) : .accentColor, lineWidth: Ring.width)
                    }
                }
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            // Focus set while the screen is still sliding in is dropped, so wait for the push.
            guard focusOnAppear else { return }
            try? await Task.sleep(for: .milliseconds(450))
            focused = true
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.field, style: .continuous) }
}

/// A choice inside a field: the value lines up with typed text, a chevron shows it opens a
/// menu, and the whole box is the tap target. Put it in a `LabeledField`.
struct MenuField<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            } label: {
                EmptyView()
            }
        } label: {
            HStack {
                Text(title(selection))
                    .foregroundStyle(.primary)
                Spacer(minLength: Spacing.xs)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: ControlHeight.large)
            .contentShape(Rectangle())
        }
        // A menu label takes the accent tint; the value reads as typed text instead.
        .tint(.primary)
        .accessibilityValue(Text(title(selection)))
    }
}

/// The small label above a field or a row of code boxes.
struct FieldLabel: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

/// A short, plain message under a form. Never shows server details.
struct FormMessage: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(Color(.loss))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("form-message")
        }
    }
}

/// Six digits in boxes, typed with the number pad. `concealed` shows dots (PIN), otherwise
/// the digits (email and authenticator codes, which iOS can fill in from Mail and Messages).
/// Filled boxes, no borders: only the box being typed into gets the `accent` ring.
struct DigitsField: View {
    @Binding var text: String
    var length = 6
    var concealed = false
    var accessibilityLabel: LocalizedStringKey
    /// False where another field should take focus first, such as the sign-in email.
    var focusOnAppear = true
    var onComplete: (() -> Void)?

    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            // The real input sits under the boxes. Its own text and caret are clear so digits never
            // show through, and a concealed field (the app-lock PIN) is a SecureField so the system
            // treats it as secret: no keyboard learning, no copy, blanked in screen recordings.
            Group {
                if concealed {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text)
                }
            }
                .foregroundStyle(.clear)
                .tint(.clear)
                .keyboardType(.numberPad)
                .textContentType(concealed ? nil : .oneTimeCode)
                .autocorrectionDisabled()
                .focused($focused)
                .opacity(0.02)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityIdentifier("digits-field")
                .onChange(of: text) { _, value in
                    let digits = String(value.filter(\.isASCIIDigit).prefix(length))
                    if digits != value { text = digits }
                    if digits.count == length { onComplete?() }
                }

            HStack(spacing: Spacing.xs) {
                ForEach(0..<length, id: \.self) { index in
                    box(at: index)
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { if focusOnAppear { focused = true } }
    }

    private func box(at index: Int) -> some View {
        let characters = Array(text)
        let filled = index < characters.count
        let active = focused && index == min(characters.count, length - 1) && characters.count < length
        let shape = RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
        return shape
            .fill(Color(.tertiarySystemFill))
            .overlay {
                if active { shape.strokeBorder(Color.accentColor, lineWidth: Ring.width) }
            }
            .frame(width: TouchTarget.minimum, height: 54)
            .overlay {
                if filled {
                    if concealed {
                        Circle().frame(width: 12, height: 12)
                    } else {
                        Text(String(characters[index])).font(.title2.monospacedDigit().weight(.semibold))
                    }
                }
            }
    }
}
