import Foundation

/// An artist or genre with a play tally (the Recap's top genres).
struct NamedCount: Identifiable {
    var name: String
    var plays: Int
    var id: String { name }
}
