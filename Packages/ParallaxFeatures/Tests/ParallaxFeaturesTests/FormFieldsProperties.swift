import ParallaxFeatures
import Testing

@Suite("Form fields properties")
struct FormFieldsProperties {
    private enum Field: CaseIterable { case server, username, password }

    @Test("an empty row shows its placeholder, a secret shows one dot per character up to twelve, and anything else shows itself",
          arguments: ["", "a", "hunter2", "twelve-chars", "a passphrase longer than twelve", "pässwörd 🔑"])
    func rowShowsItsValue(value: String) {
        let secret = FormFields.shown(value, placeholder: "Required", isSecure: true)
        let plain = FormFields.shown(value, placeholder: "Required", isSecure: false)

        guard !value.isEmpty else {
            #expect(secret == "Required" && plain == "Required")
            return
        }
        #expect(secret == String(repeating: "•", count: min(value.count, 12)))
        #expect(plain == value)
    }

    @Test("each field's return key moves to the next field in declaration order, and the last one's submits")
    func returnKeyWalksTheFields() {
        #expect(Field.allCases.map { FormFields.field(after: $0) } == [.username, .password, nil])
    }
}
