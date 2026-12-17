import Foundation

// What Wingsuit can take back, kept by request, so "undo that" undoes the whole job and not just
// its last step. Each action returns nil when it worked, or why it didn't.
struct UndoStack {
    struct Step { let what: String; let request: Int; let action: @MainActor () async -> String? }
    private var steps: [Step] = []
    private var request = 0

    mutating func newRequest() { request += 1 }

    mutating func add(_ what: String, _ action: @escaping @MainActor () async -> String?) {
        steps.append(Step(what: what, request: request, action: action))
        if steps.count > 60 { steps.removeFirst() }
    }

    // Newest first, the order they must be undone in.
    mutating func take(all: Bool) -> [Step] {
        guard let last = steps.last else { return [] }
        let n = all ? steps.reversed().prefix { $0.request == last.request }.count : 1
        defer { steps.removeLast(n) }
        return steps.suffix(n).reversed()
    }
}
