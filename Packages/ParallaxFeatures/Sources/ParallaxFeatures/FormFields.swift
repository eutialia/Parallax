/// What a sign-in form shows and where its return key goes, for the views that host its fields.
public nonisolated enum FormFields {
    /// A credential row's trailing text: the placeholder while empty, up to twelve dots for a
    /// secret, else the value.
    public static func shown(_ value: String, placeholder: String, isSecure: Bool) -> String {
        if value.isEmpty { return placeholder }
        return isSecure ? String(repeating: "•", count: min(value.count, 12)) : value
    }

    /// The field the return key moves to, in declaration order; nil on the last, whose return key
    /// submits the form.
    public static func field<Field: Hashable & CaseIterable>(after field: Field) -> Field? {
        let order = Array(Field.allCases)
        return order.firstIndex(of: field).map { $0 + 1 }.flatMap { $0 < order.count ? order[$0] : nil }
    }
}
