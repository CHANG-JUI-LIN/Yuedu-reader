/// A face a chapter asks for: the `@font-face` family, weight and style to register.
struct ResolvedFontRequest: Hashable {
    let family: String
    let weight: Int
    let italic: Bool
}
