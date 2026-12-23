import SwiftUI
import UIKit
import ParallaxFeatures

/// One thing a sign-in form asks for.
struct CredentialField: Identifiable {
    let title: String
    let placeholder: String
    let text: Binding<String>
    var isSecure: Bool = false
    var keyboard: UIKeyboardType = .default
    /// Offers saved sign-ins from Password AutoFill.
    var textContentType: UITextContentType?

    var id: String { title }
}

/// The fields one section of the form holds.
struct CredentialSection {
    var title: String?
    var footer: String?
    let fields: [CredentialField]
}

/// A sign-in form's fields. On iPhone and iPad the return key walks them in order and submits on
/// the last. On Apple TV each is a row that raises the system keyboard.
struct CredentialForm: View {
    /// Nil where the server is already known.
    var server: CredentialSection?
    let account: CredentialSection
    let onSubmit: () -> Void

    #if !os(tvOS)
    @FocusState private var focused: String?
    #endif

    var body: some View {
        if let server { group(server) }
        group(account)
    }

    private func group(_ section: CredentialSection) -> some View {
        SettingsGroup(title: section.title, footer: section.footer) {
            ForEach(section.fields) { field in
                #if os(tvOS)
                CredentialRowButton(credential: field)
                #else
                let order = ((server?.fields ?? []) + account.fields).map(\.id)
                let next = FormFields.next(after: field.id, in: order)
                CredentialFieldRow(field: field, focus: $focused)
                    .submitLabel(next == nil ? .go : .next)
                    .onSubmit { if let next { focused = next } else { onSubmit() } }
                #endif
            }
        }
    }
}

#if !os(tvOS)
private struct CredentialFieldRow: View {
    let field: CredentialField
    let focus: FocusState<String?>.Binding

    @State private var isRevealed = false

    var body: some View {
        LabeledContent(field.title) {
            HStack {
                editor
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .keyboardType(field.keyboard)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    // On both editors, or showing the password ends AutoFill.
                    .textContentType(field.textContentType)
                    .focused(focus, equals: field.id)
                if field.isSecure {
                    Button(isRevealed ? "Hide" : "Show") { isRevealed.toggle() }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        let prompt = Text(field.placeholder)
        if field.isSecure, !isRevealed {
            SecureField(field.title, text: field.text, prompt: prompt)
        } else {
            TextField(field.title, text: field.text, prompt: prompt)
        }
    }
}
#endif

#if os(tvOS)
/// A field on Apple TV: a row of the settings list showing its value, and selecting it raises the
/// system keyboard for it. A system `TextField` is not used because it draws its own platter inside
/// the list row's and lifts on focus, and neither can be turned off. A hidden `UITextField` behind
/// each row takes `becomeFirstResponder()`, which is the one call that opens the tvOS keyboard on
/// the first press; SwiftUI's `@FocusState` does not.
private struct CredentialRowButton: View {
    let credential: CredentialField
    /// Set when the row is selected. The host raises the keyboard and clears it.
    @State private var wantsKeyboard = false

    var body: some View {
        let value = credential.text.wrappedValue
        Button { wantsKeyboard = true } label: {
            LabeledContent {
                Text(FormFields.shown(value, placeholder: credential.placeholder, isSecure: credential.isSecure))
                    .foregroundStyle(value.isEmpty ? .systemTertiaryLabel : .systemSecondaryLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } label: {
                Text(credential.title).tvRowTitle()
            }
        }
        // In the window so it can become first responder. Tiny, because the row
        // over it is translucent and the field's platter and placeholder read through it.
        .background {
            CredentialKeyboardHost(credential: credential, wantsKeyboard: $wantsKeyboard)
                .frame(width: AppLayout.coveredView, height: AppLayout.coveredView)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - tvOS keyboard host

/// Hosts the hidden `UITextField` behind a credential's row. Selecting the row calls
/// `becomeFirstResponder()` on the field, which raises tvOS's full-screen keyboard for it; typing
/// syncs back to the row's binding; the keyboard's Done commits and returns to the form.
///
/// NOT unit-tested: keyboard presentation depends on the focus engine and the physical remote, which
/// the simulator doesn't reproduce — verified on device, like `TVRemoteInputView`.
private struct CredentialKeyboardHost: UIViewControllerRepresentable {
    let credential: CredentialField
    @Binding var wantsKeyboard: Bool

    func makeUIViewController(context: Context) -> CredentialKeyboardController {
        CredentialKeyboardController(credential: credential, coordinator: context.coordinator)
    }

    func updateUIViewController(_ controller: CredentialKeyboardController, context: Context) {
        context.coordinator.parent = self
        controller.loadViewIfNeeded()
        controller.syncText(credential.text.wrappedValue)
        if wantsKeyboard {
            controller.beginEditing()
            // Clear AFTER this update cycle — never mutate observed state mid-update.
            DispatchQueue.main.async { wantsKeyboard = false }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CredentialKeyboardHost
        init(_ parent: CredentialKeyboardHost) { self.parent = parent }

        /// Live-sync each keystroke back to the row's binding so the row shows the value.
        @objc func editingChanged(_ field: UITextField) {
            write(field)
        }

        /// Commit (Done) re-syncs as a safety net; `editingChanged` already wrote each keystroke live, so
        /// the binding is current either way — a Menu `.cancelled` does NOT revert (the typed text stays,
        /// and the row keeps showing it). No advance/dismiss to manage.
        func textFieldDidEndEditing(_ field: UITextField, reason: UITextField.DidEndEditingReason) {
            if reason == .committed { write(field) }
        }

        private func write(_ field: UITextField) {
            parent.credential.text.wrappedValue = field.text ?? ""
        }
    }
}

private final class CredentialKeyboardController: UIViewController {
    private let field = CredentialHiddenTextField()

    init(credential: CredentialField, coordinator: CredentialKeyboardHost.Coordinator) {
        super.init(nibName: nil, bundle: nil)
        field.delegate = coordinator
        field.addTarget(
            coordinator,
            action: #selector(CredentialKeyboardHost.Coordinator.editingChanged(_:)),
            for: .editingChanged
        )
        field.isSecureTextEntry = credential.isSecure
        field.keyboardType = credential.keyboard
        field.textContentType = credential.textContentType
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.text = credential.text.wrappedValue
        // tvOS shows the placeholder as the prompt atop the keyboard, so it carries the row's title;
        // the row keeps the credential's placeholder for its own empty-state hint.
        field.placeholder = credential.title
        field.accessibilityLabel = credential.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        // The field only has to be in the hierarchy so `becomeFirstResponder` can raise the keyboard.
        field.frame = view.bounds
        field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(field)
    }

    /// Keep the field in step with the binding (re-opening a filled field shows its value). Not
    /// while it is being edited: the field is the source of truth then, so a binding that lags a
    /// keystroke can't clobber the user's latest input.
    func syncText(_ text: String) {
        if !field.isFirstResponder, field.text != text { field.text = text }
    }

    /// Raise the full-screen keyboard. One hop to the main queue so the field is settled in the
    /// window first (tvOS drops a first-responder set made mid-update); becomeFirstResponder is the
    /// one mechanism that reliably opens the tvOS keyboard.
    func beginEditing() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            // If the field is still first responder from a prior edit (tvOS can keep it across the
            // keyboard scene's commit/dismiss), a bare becomeFirstResponder() no-ops and the editor
            // never re-presents — resign first so re-selecting the SAME row re-opens the keyboard.
            if self.field.isFirstResponder { self.field.resignFirstResponder() }
            _ = self.field.becomeFirstResponder()
        }
    }
}

/// A `UITextField` the remote's focus engine can't land on (so it never shows the giant tvOS field
/// focus-lift on the form) but that still raises the keyboard when made first responder
/// programmatically. `canBecomeFocused` (focus engine) and `canBecomeFirstResponder` (responder chain)
/// are independent: per Apple's docs `becomeFirstResponder()` checks `canBecomeFirstResponder` — left at
/// the `UITextField` default of `true` here — not focusability, then displays the field's input view.
private final class CredentialHiddenTextField: UITextField {
    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = Dim.unseen
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var canBecomeFocused: Bool { false }
}

#endif

#if DEBUG
// On Apple TV this preview shifts the rows by one. Previews erase view types, and a `List` then
// miscounts a `ForEach` of custom views; the app is right.
#Preview("Credential form", arguments: [ColorScheme.dark, .light]) { scheme in
    @Previewable @State var address = ""
    @Previewable @State var username = "alice"
    @Previewable @State var password = "hunter2"
    SettingsScaffold(showsBrand: false) {
        CredentialForm(
            server: CredentialSection(title: "Server", footer: "Your server’s address.", fields: [
                CredentialField(title: "Address", placeholder: "https://jellyfin.example.com", text: $address, keyboard: .URL),
            ]),
            account: CredentialSection(title: "Account", fields: [
                CredentialField(title: "Username", placeholder: "Required", text: $username),
                CredentialField(title: "Password", placeholder: "Optional", text: $password, isSecure: true),
            ])
        ) {}
        SettingsFormError("The server rejected that sign-in. Check the username and password.")
        SettingsGroup {
            FormButton(title: "Connect") {}
            FormButton(title: "Cancel", isWorking: true) {}
            FormButton(title: "Connect") {}.disabled(true)
        }
        SettingsGroup(footer: "Quick Connect signs you in with a code from your server, without a password.") {
            FormButton(title: "Use Quick Connect", systemImage: "bolt.fill", strength: .quiet) {}
        }
    }
    .screenFloor()
    #if !os(tvOS)
    .tint(Color.label)
    #endif
    .preferredColorScheme(scheme)
}
#endif
