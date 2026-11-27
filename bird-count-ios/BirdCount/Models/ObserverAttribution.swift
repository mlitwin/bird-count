import Foundation

/// Who contributed the observations behind a row or count, for the person
/// icon next to counts.
///
/// Icon rule: one figure for one person, two for several; FILLED when the
/// current user is among them, OUTLINE when not.
public enum ObserverAttribution: Equatable {
    /// Only the current user's observations.
    case mine
    /// Entirely other users' observations.
    case others(count: Int)
    /// The current user's observations plus other users'.
    case mixed(othersCount: Int)

    public init(observers: Set<String>, currentObserver: String) {
        let others = observers.filter { $0 != currentObserver }
        if others.isEmpty {
            self = .mine
        } else if others.count == observers.count {
            self = .others(count: others.count)
        } else {
            self = .mixed(othersCount: others.count)
        }
    }

    public var symbolName: String {
        switch self {
        case .mine: return "person.fill"
        case .others(let count): return count == 1 ? "person" : "person.2"
        case .mixed: return "person.2.fill"
        }
    }

    public var includesCurrentUser: Bool {
        if case .others = self { return false }
        return true
    }
}
