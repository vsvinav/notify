/// The fixed words an internet alert may carry besides its event id.
public struct MobileAttentionSignal: Equatable {
    public static let rank: [String: Int] = ["approval": 3, "urgent": 2, "digest": 1, "info": 0]
    public let category: String
    public let persona: String?

    public init(category: String, persona: String?) {
        self.category = category
        self.persona = persona
    }

    public var alerts: Bool { (Self.rank[category] ?? 3) > 0 }

    public static func top(of signals: [MobileAttentionSignal]) -> MobileAttentionSignal? {
        signals.filter(\.alerts).max { (rank[$0.category] ?? 3) < (rank[$1.category] ?? 3) }
    }

    public func write(into message: inout [String: Any]) {
        message["category"] = category
        if let persona { message["persona"] = persona }
    }
}
