import AppKit
import ApplicationServices

// Only for the child fixture. Never resolve a target by focus, title or tree index.
@MainActor final class AXAdapter: UI.Adapter {
    private let child: Process
    private let root: AXUIElement
    private let prefix: String
    private var refs: [String: AXUIElement] = [:]
    private var ids: [String: String] = [:]
    init(child: Process, prefix: String) {
        self.child = child
        self.prefix = prefix
        root = AXUIElementCreateApplication(child.processIdentifier)
    }
    private func check() throws {
        guard AXIsProcessTrusted() else { throw UI.Failure.denied }
        guard child.isRunning else { throw UI.Failure.stale }
        guard !Task.isCancelled else { throw CancellationError() }
    }
    private func require(_ result: AXError) throws {
        switch result {
        case .success: return
        case .apiDisabled: throw UI.Failure.denied
        case .invalidUIElement: throw UI.Failure.stale
        case .attributeUnsupported, .actionUnsupported: throw UI.Failure.unsupported
        default: throw UI.Failure.unavailable
        }
    }
    // Count value fetch attempts, not capability queries or fixture-internal reads.
    private(set) var valueReads: [String] = []
    private func attr<T>(_ e: AXUIElement, _ key: String, _: T.Type) throws -> T {
        var raw: CFTypeRef?
        if key == kAXValueAttribute {
            valueReads.append(refs.first { CFEqual($0.value, e) }?.key ?? "unknown")
        }
        try require(AXUIElementCopyAttributeValue(e, key as CFString, &raw))
        guard let value = raw as? T else { throw UI.Failure.unavailable }
        return value
    }
    private func bind(_ e: AXUIElement) throws {
        var pid: pid_t = 0
        try require(AXUIElementGetPid(e, &pid))
        guard pid == child.processIdentifier else { throw UI.Failure.denied }
        try require(AXUIElementSetMessagingTimeout(e, 0.25))
    }
    func inspect() throws -> [UI.Node] {
        try check()
        try bind(root)
        let windows = try attr(root, kAXWindowsAttribute, [AXUIElement].self)
        guard windows.count == 1, let window = windows.first else { throw UI.Failure.unavailable }
        try bind(window)
        guard try attr(window, kAXTitleAttribute, String.self) == prefix else { throw UI.Failure.stale }
        let children = try attr(window, kAXChildrenAttribute, [AXUIElement].self)
        guard children.count <= 32 else { throw UI.Failure.unavailable }
        var found: [String: AXUIElement] = [:]
        for e in children {
            try bind(e)
            let role = try attr(e, kAXRoleAttribute, String.self)
            guard [kAXButtonRole,kAXTextFieldRole,kAXStaticTextRole].contains(role) else { continue }
            var raw: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(e, kAXIdentifierAttribute as CFString, &raw)
            if result == .attributeUnsupported || result == .noValue { continue }
            try require(result)
            guard let key = raw as? String, key.hasPrefix(prefix) else { continue }
            let name = String(key.dropFirst(prefix.count))
            guard found[name] == nil else { throw UI.Failure.ambiguous }
            let roles = ["标题":kAXTextFieldRole,"保存":kAXButtonRole,"状态":kAXStaticTextRole]
            guard roles[name] == role else { throw UI.Failure.stale }
            if let old = refs[name], !CFEqual(old,e) { throw UI.Failure.stale }
            found[name] = e
        }
        guard let field = found["标题"], let save = found["保存"], found["状态"] != nil else { throw UI.Failure.missing }
        // Pin the first complete set. Never rebind an old id to a replacement.
        if refs.isEmpty {
            refs = found
            ids = found.mapValues { _ in UUID().uuidString }
        }
        var writable = DarwinBoolean(false)
        try require(AXUIElementIsAttributeSettable(field,kAXValueAttribute as CFString,&writable))
        var names: CFArray?
        try require(AXUIElementCopyActionNames(save,&names))
        let press = (names as? [String])?.contains(kAXPressAction) == true
        try check()
        return [
            .init(id: ids["标题"]!, role:"field", name:"标题", readable:true,
                  enabled:try attr(field,kAXEnabledAttribute,Bool.self), actions:writable.boolValue ? [.set_value] : []),
            .init(id: ids["保存"]!, role:"button", name:"保存", value:nil,
                  enabled:try attr(save,kAXEnabledAttribute,Bool.self), actions:press ? [.activate] : []),
            .init(id: ids["状态"]!, role:"status", name:"状态", readable:true)]
    }
    func readValue(_ target: UI.Node) throws -> String {
        try check()
        guard ["标题", "状态"].contains(target.name), ids[target.name] == target.id,
              let element = refs[target.name] else { throw UI.Failure.stale }
        try bind(element)
        return try attr(element, kAXValueAttribute, String.self)
    }
    func apply(_ action: UI.Action, to expected: UI.Node, value: String?) throws {
        let current = try UI.snapshot(expected.id, on: self, content: action == .set_value)
        try UI.validate(current, expected, action)
        guard let e = refs[current.name] else { throw UI.Failure.missing }
        try check()
        switch action {
        case .set_value:
            guard let value else { throw UI.Failure.unsupported }
            try require(AXUIElementSetAttributeValue(e,kAXValueAttribute as CFString,value as CFString))
        case .activate: try require(AXUIElementPerformAction(e,kAXPressAction as CFString))
        }
    }
}

@MainActor enum AXProbe {
    static func serve(_ prefix: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x:80,y:80,width:340,height:160), styleMask:[.titled], backing:.buffered, defer:false)
        window.title = prefix
        let form = Form()
        for (i, pair) in [(form.title as NSControl,"标题"),(form.save,"保存"),(form.status,"状态")].enumerated() {
            let (view,name) = pair
            view.setAccessibilityIdentifier(prefix + name)
            view.cell?.setAccessibilityIdentifier(prefix + name)
            view.frame = NSRect(x:20,y:110-i*45,width:300,height:30)
            window.contentView!.addSubview(view)
        }
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline:.now()+20) { exit(2) }
        DispatchQueue.main.async {
            // Check the exported AppKit surface locally; this is not a remote AX read.
            let children = window.accessibilityChildren() ?? []
            for (view, name, role) in [(form.title as NSControl,"标题",NSAccessibility.Role.textField),
                                       (form.save,"保存",.button),(form.status,"状态",.staticText)] {
                guard let cell = view.cell, children.contains(where: { ($0 as AnyObject) === cell }),
                      cell.accessibilityIdentifier() == prefix + name,
                      cell.accessibilityRole() == role else { exit(3) }
            }
            guard form.status.cell?.accessibilityValue() as? String == "未保存" else { exit(4) }
            print("READY"); fflush(stdout)
        }
        withExtendedLifetime((window,form)) { app.run() }
    }
    static func test(observeOnly: Bool) async throws {
        let child = Process(), pipe = Pipe(), prefix = UUID().uuidString
        child.executableURL = Bundle.main.executableURL!
        child.arguments = ["--fixture",prefix]
        child.standardOutput = pipe
        try child.run()
        defer { if child.isRunning { child.terminate() }; child.waitUntilExit() }
        guard pipe.fileHandleForReading.availableData == Data("READY\n".utf8) else { throw UI.Failure.unavailable }
        let adapter = AXAdapter(child:child,prefix:prefix)
        if !AXIsProcessTrusted() {
            let receipt = try await UI.observe(.inspect, on: adapter)
            guard receipt.error == .denied, receipt.observations.isEmpty, receipt.dispatch == .none else { throw UI.Failure.mismatch }
            guard adapter.valueReads.isEmpty else { throw UI.Failure.mismatch }
            let skipped = observeOnly ? "AX observation" : "AX flow"
            print("AX child READY; denial PASS; \(skipped) SKIP (not trusted)")
            return
        }
        try await Probe.observationTest(adapter, label: "AX", title: "", status: "未保存",
                                        showCatalogue: observeOnly, reads: { adapter.valueReads })
        if observeOnly { return }
        try await Probe.flow(adapter)
        print("AX flow PASS")
    }
}
