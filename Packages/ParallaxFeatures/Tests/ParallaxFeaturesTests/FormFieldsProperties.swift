import ParallaxFeatures
import Testing

@Suite("Form fields properties")
struct FormFieldsProperties {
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

    @Test("each field's return key moves to the next field in the form, and the last one's submits",
          arguments: [["Password"], ["Address", "Username", "Password"]])
    func returnKeyWalksTheFields(order: [String]) {
        #expect(order.map { FormFields.next(after: $0, in: order) } == order.dropFirst().map(Optional.some) + [nil])
    }
}
