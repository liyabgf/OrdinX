import AppKit

// Count real stringValue getters during observation, including accidental reads in inspect().
@MainActor private final class MeteredField: NSTextField {
    var onRead: (() -> Void)?
    override var stringValue: String {
        get { onRead?(); return super.stringValue }
        set { super.stringValue = newValue }
    }
}

extension Probe {
    static func nativeObservationTest(showCatalogue: Bool) async throws {
        let sampleTitle = "仅显式读取可见", sampleStatus = "测试状态原文"
        let field = MeteredField(string: sampleTitle)
        let status = MeteredField(labelWithString: sampleStatus)
        let form = Form(title: field, status: status)
        var log: [String] = []
        field.onRead = { log.append("标题") }
        status.onRead = { log.append("状态") }
        try await observationTest(form, label: "AppKit", title: sampleTitle, status: sampleStatus,
                                  showCatalogue: showCatalogue, reads: { log })
    }

    static func observationTest(_ ui: UI.Observer, label: String, title: String, status initialStatus: String,
                                showCatalogue: Bool, reads: () -> [String]) async throws {
        func check(_ request: UI.Request, error: UI.Failure? = nil) async throws -> UI.Receipt {
            let r = try await UI.observe(request, on: ui)
            guard r.error == error, r.ok == (error == nil), r.dispatch == .none else { throw UI.Failure.mismatch }
            if case .read = request, r.ok {
                guard r.observations.count == 1, r.observations[0].value != nil else { throw UI.Failure.mismatch }
            } else {
                let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
                guard !json.contains("\"value\":") else { throw UI.Failure.mismatch }
            }
            return r
        }
        let catalogue = try await check(.inspect)
        let nodes = catalogue.observations
        let field = try UI.unique(nodes.filter { $0.role == "field" })
        let status = try UI.unique(nodes.filter { $0.role == "status" })
        let button = try UI.unique(try await check(.find(role: "button", name: "保存")).observations)
        guard nodes.count == 3, field.readable, field.actions.contains(.set_value), status.readable,
              !button.readable, button.actions.contains(.activate) else { throw UI.Failure.mismatch }
        _ = try await check(.read(button.id), error: .unsupported)
        _ = try await check(.activate(button), error: .denied)
        guard reads().isEmpty else { throw UI.Failure.mismatch }
        let snapshot = try await check(.read(field.id)).observations[0]
        _ = try await check(.set_value(snapshot, "不应写入"), error: .denied)
        guard reads() == ["标题"], snapshot.metadata == field, snapshot.value == title else { throw UI.Failure.mismatch }
        let wait = try await check(.wait_until(status.id, equals: "不会出现", milliseconds: 25), error: .timeout)
        _ = try await check(.assert_state(status.id, equals: initialStatus))
        _ = try await check(.assert_state(status.id, equals: "不会出现"), error: .mismatch)
        guard wait.samples > 0, reads() == ["标题"] + Array(repeating: "状态", count: wait.samples + 2) else {
            throw UI.Failure.mismatch
        }
        if showCatalogue { print(String(decoding: try JSONEncoder().encode(catalogue), as: UTF8.self)) }
        print("\(label) observation PASS: discovery=0, title=1, poll=\(wait.samples) status only, assert=2, writes denied")
    }
}
