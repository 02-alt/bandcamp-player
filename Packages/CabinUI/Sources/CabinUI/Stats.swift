import Foundation

/// An artist or genre with a play tally (the Recap's top genres, the stats breakdowns).
public struct NamedCount: Identifiable, Sendable {
    public var name: String
    public var plays: Int
    public var id: String { name }
    public init(name: String, plays: Int) { self.name = name; self.plays = plays }
}
