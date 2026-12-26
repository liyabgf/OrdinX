import Foundation

enum SemanticUI {
    enum Action: String, Codable { case set_value, activate }
    // IDs identify an instance within one adapter session. Never recycle them.
    struct Node: Codable, Equatable {
        let id: String
        let role: String
        let name: String
        var readable = false
        var value: String?
        var enabled = true
        var actions: [Action] = []
        var metadata: Node {
            var copy = self
            copy.value = nil
            return copy
        }
    }
    enum Failure: String, Error, Codable {
        case needsRead, missing, ambiguous, stale, disabled, unsupported, denied, mismatch, timeout, invalidTimeout, unavailable
    }
    enum Request {
        case inspect, find(role: String, name: String), read(String)
        case set_value(Node, String), activate(Node)
        case wait_until(String, equals: String, milliseconds: Int), assert_state(String, equals: String)
    }
    enum DispatchState: String, Codable { case none, attempted, accepted }
    struct Receipt: Encodable {
        let action: String
        var target: String?
        var before: Node?
        var observations: [Node] = []
        var dispatch = DispatchState.none
        var samples = 0
        var error: Failure?
        private(set) var ok = true
        mutating func fail(_ reason: Failure) { error = reason; ok = false }
    }
    // Adapter must revalidate authority and exact instance at dispatch. Only expose safe fields.
    @MainActor protocol Observer: AnyObject {
        // Metadata only. Never fetch content to populate this list.
        func inspect() throws -> [Node]
        func readValue(_ target: Node) throws -> String
    }
    @MainActor protocol Adapter: Observer {
        func apply(_ action: Action, to expected: Node, value: String?) throws
    }
    @MainActor static func catalogue(_ ui: Observer) throws -> [Node] {
        let nodes = try ui.inspect()
        guard nodes.allSatisfy({ $0.value == nil }) else { throw Failure.unavailable }
        return nodes
    }
    @MainActor static func snapshot(_ id: String, on ui: Observer, content: Bool) throws -> Node {
        var node = try unique(catalogue(ui).filter { $0.id == id })
        if content {
            guard node.readable else { throw Failure.unsupported }
            node.value = try ui.readValue(node)
        }
        return node
    }
    static func unique(_ nodes: [Node]) throws -> Node {
        guard let first = nodes.first else { throw Failure.missing }
        guard nodes.count == 1 else { throw Failure.ambiguous }
        return first
    }
    static func validate(_ current: Node, _ expected: Node, _ action: Action) throws {
        guard current == expected else { throw Failure.stale }
        guard current.enabled else { throw Failure.disabled }
        guard current.actions.contains(action) else { throw Failure.unsupported }
    }
    // A caller holding only an Observer cannot dispatch, even if its concrete type can write.
    @MainActor static func observe(_ request: Request, on ui: Observer) async throws -> Receipt {
        try await execute(request, on: ui, writer: nil)
    }
    @MainActor static func run(_ request: Request, on ui: Adapter) async throws -> Receipt {
        try await execute(request, on: ui, writer: ui)
    }
    @MainActor private static func execute(_ request: Request, on ui: Observer, writer: Adapter?) async throws -> Receipt {
        let name: String
        switch request {
        case .inspect: name = "inspect"
        case .find: name = "find"
        case .read: name = "read"
        case .set_value: name = "set_value"
        case .activate: name = "activate"
        case .wait_until: name = "wait_until"
        case .assert_state: name = "assert_state"
        }
        var result = Receipt(action: name)
        func sample(_ id: String, content: Bool = true) throws -> Node {
            result.target = id
            result.samples += 1
            result.observations = []
            let node = try snapshot(id, on: ui, content: content)
            // Comparisons can involve content without returning it in a receipt.
            result.observations = [node.metadata]
            return node
        }
        func perform(_ action: Action, _ expected: Node, _ value: String?) throws {
            guard let writer else { throw Failure.denied }
            let content = action == .set_value
            if content && expected.value == nil { throw Failure.needsRead }
            let current = try sample(expected.id, content: content)
            result.before = current.metadata
            try validate(current, expected, action)
            result.observations = []
            result.dispatch = .attempted
            try writer.apply(action, to: current, value: value)
            result.dispatch = .accepted
            let after = try sample(expected.id, content: content)
            if action == .set_value && after.value != value { throw Failure.mismatch }
        }
        do {
            try Task.checkCancellation()
            switch request {
            case .inspect:
                result.samples = 1
                result.observations = try catalogue(ui)
            case let .find(role, name):
                result.samples = 1
                result.observations = try catalogue(ui).filter { $0.role == role && $0.name == name }
                result.target = try unique(result.observations).id
            case let .read(id):
                let node = try sample(id)
                result.observations = [node]
            case let .activate(node): try perform(.activate, node, nil)
            case let .set_value(node, value): try perform(.set_value, node, value)
            case let .assert_state(id, expected):
                guard try sample(id).value == expected else { throw Failure.mismatch }
            case let .wait_until(id, expected, ms):
                guard (0...30000).contains(ms) else { throw Failure.invalidTimeout }
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .milliseconds(ms))
                while true {
                    try Task.checkCancellation()
                    let actual = try sample(id).value
                    if actual == expected { break }
                    guard clock.now < deadline else { throw Failure.timeout }
                    try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(10))))
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { result.fail(error) }
        catch { result.fail(.unavailable) }
        return result
    }
}
