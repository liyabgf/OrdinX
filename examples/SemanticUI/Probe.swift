import AppKit

typealias UI = SemanticUI

@MainActor final class Fake: UI.Adapter {
    var nodes = [UI.Node(id: UUID().uuidString, role: "field", name: "标题", readable: true, actions: [.set_value]),
                 UI.Node(id: UUID().uuidString, role: "button", name: "保存", actions: [.activate]),
                 UI.Node(id: UUID().uuidString, role: "status", name: "状态", readable: true)]
    var title = ""
    var status = "未保存"
    var writes = 0
    var ignore = false
    var authorized = true
    private(set) var reads: [String] = []
    func inspect() throws -> [UI.Node] {
        guard authorized else { throw UI.Failure.denied }
        return nodes
    }
    func readValue(_ target: UI.Node) throws -> String {
        guard authorized else { throw UI.Failure.denied }
        reads.append(target.name)
        switch target.id {
        case nodes[0].id: return title
        case nodes[2].id: return status
        default: throw UI.Failure.unsupported
        }
    }
    func apply(_ action: UI.Action, to expected: UI.Node, value: String?) throws {
        let node = try UI.snapshot(expected.id, on: self, content: action == .set_value)
        try UI.validate(node, expected, action)
        writes += 1
        if ignore { return }
        switch action {
        case .set_value:
            guard let value else { throw UI.Failure.unsupported }
            title = value
        case .activate: status = "已保存：" + title
        }
    }
}

// Owned, unattached controls. No AX permission, window, disk write or global input.
@MainActor final class Form: NSObject, UI.Adapter {
    private let session = UUID().uuidString
    let title: NSTextField
    let save = NSButton(title: "保存", target: nil, action: nil)
    let status: NSTextField
    init(title: NSTextField? = nil, status: NSTextField? = nil) {
        self.title = title ?? NSTextField(string: "")
        self.status = status ?? NSTextField(labelWithString: "未保存")
        super.init()
        save.target = self
        save.action = #selector(commit)
    }
    @objc func commit() {
        let text = title.stringValue
        Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 40_000_000) } catch { return }
            status.stringValue = "已保存：" + text
        }
    }
    func inspect() -> [UI.Node] {
        [.init(id: session + ":a", role: "field", name: "标题", readable: true,
               enabled: title.isEnabled && title.isEditable, actions: [.set_value]),
         .init(id: session + ":b", role: "button", name: "保存", enabled: save.isEnabled, actions: [.activate]),
         .init(id: session + ":c", role: "status", name: "状态", readable: true)]
    }
    func readValue(_ target: UI.Node) throws -> String {
        switch target.id {
        case session + ":a": return title.stringValue
        case session + ":c": return status.stringValue
        default: throw UI.Failure.missing
        }
    }
    func apply(_ action: UI.Action, to expected: UI.Node, value: String?) throws {
        let node = try UI.snapshot(expected.id, on: self, content: action == .set_value)
        try UI.validate(node, expected, action)
        switch action {
        case .set_value:
            guard let value else { throw UI.Failure.unsupported }
            title.stringValue = value
        case .activate:
            guard save.sendAction(save.action, to: save.target) else { throw UI.Failure.unavailable }
        }
    }
}

@main @MainActor struct Probe {
    static func flow(_ adapter: UI.Adapter) async throws {
        func check(_ request: UI.Request) async throws -> UI.Receipt {
            let receipt = try await UI.run(request, on: adapter)
            print(String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self))
            if !receipt.ok { throw receipt.error ?? UI.Failure.unavailable }
            return receipt
        }
        let nodes = try await check(.inspect).observations
        let field = try UI.unique(nodes.filter { $0.role == "field" && $0.name == "标题" })
        let button = try UI.unique(nodes.filter { $0.role == "button" && $0.name == "保存" })
        let status = try UI.unique(nodes.filter { $0.role == "status" && $0.name == "状态" })
        let snapshot = try await check(.read(field.id)).observations[0]
        _ = try await check(.set_value(snapshot, "草案"))
        _ = try await check(.activate(button))
        _ = try await check(.wait_until(status.id, equals: "已保存：草案", milliseconds: 1000))
        _ = try await check(.assert_state(status.id, equals: "已保存：草案"))
    }
    static func main() async throws {
        let args = CommandLine.arguments.dropFirst()
        if args.count == 2, args.first == "--fixture", let prefix = args.last, UUID(uuidString: prefix) != nil {
            AXProbe.serve(prefix)
            return
        }
        let options = Set(args)
        guard options.count == args.count, options.isSubset(of: ["--ax", "--observe"]) else {
            fputs("Usage: probe [--observe] [--ax]\n", stderr)
            exit(64)
        }
        let observeOnly = options.contains("--observe")
        if options.contains("--ax") {
            do { try await AXProbe.test(observeOnly: observeOnly) } catch { print("AX FAIL: \(error)"); exit(1) }
            return
        }
        let f = Fake()
        f.title = "仅显式读取可见"
        f.status = "测试状态原文"
        try await observationTest(f, label: "Fake", title: f.title, status: f.status, showCatalogue: observeOnly, reads: { f.reads })
        precondition(f.writes == 0)
        _ = NSApplication.shared
        try await nativeObservationTest(showCatalogue: observeOnly)
        if observeOnly { return }

        try await flow(Fake())
        func reject(_ request: UI.Request, _ error: UI.Failure, _ dispatch: UI.DispatchState = .none) async throws {
            let r = try await UI.run(request, on: f)
            precondition(!r.ok && r.error == error && r.dispatch == dispatch)
            let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
            precondition(!json.contains("\"value\":"))
        }
        let field = f.nodes[0], status = f.nodes[2]
        let baseline = f.reads.count
        try await reject(.set_value(field, "盲写"), .needsRead)
        try await reject(.read(Fake().nodes[0].id), .missing)
        f.nodes.append(.init(id: "4", role: "button", name: "保存"))
        try await reject(.find(role: "button", name: "保存"), .ambiguous)
        try await reject(.read("gone"), .missing)
        f.nodes[1].enabled = false
        try await reject(.activate(f.nodes[1]), .disabled)
        try await reject(.activate(status), .unsupported)
        try await reject(.wait_until(status.id, equals: "完成", milliseconds: -1), .invalidTimeout)
        // Reject a malformed catalogue before returning even a filtered result.
        f.nodes[0].value = "不应出现在目录"
        let leaked = try await UI.run(.find(role: "status", name: "状态"), on: f)
        precondition(leaked.error == .unavailable && leaked.observations.isEmpty)
        f.nodes[0] = field
        precondition(f.reads.count == baseline && f.writes == 0)
        let old = try await UI.run(.read(field.id), on: f).observations[0]
        f.title = "用户修改"
        try await reject(.set_value(old, "覆盖"), .stale)
        let edited = try await UI.run(.read(field.id), on: f).observations[0]
        f.authorized = false
        let beforeDenial = f.reads.count
        try await reject(.set_value(edited, "写入"), .denied)
        try await reject(.read(status.id), .denied)
        precondition(f.writes == 0 && f.reads.count == beforeDenial)
        f.authorized = true
        f.ignore = true
        try await reject(.set_value(edited, "写入"), .mismatch, .accepted)
        precondition(f.writes == 1 && f.reads.dropFirst(baseline).allSatisfy { $0 == "标题" })
        f.nodes[1].enabled = true
        let beforeClick = f.reads.count
        let click = try await UI.run(.activate(f.nodes[1]), on: f)
        precondition(click.ok && click.dispatch == .accepted && f.reads.count == beforeClick)
        try await reject(.wait_until(status.id, equals: "完成", milliseconds: 0), .timeout)
        precondition(f.writes == 2 && Array(f.reads.dropFirst(beforeClick)) == ["状态"])
        f.ignore = false
        let fresh = try await UI.run(.read(field.id), on: f).observations[0]
        let retry = try await UI.run(.set_value(fresh, "确认后更新"), on: f)
        precondition(retry.ok && f.writes == 3 && f.title == "确认后更新")
        print("Fake PASS")
        try await flow(Form())
        print("AppKit PASS")
    }
}
