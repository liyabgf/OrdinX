import SwiftUI

@main struct IsolationProbe {
    @MainActor static func main()async throws{
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults=UserDefaults(suiteName:"probe."+UUID().uuidString)!
        defaults.set(true,forKey:"OrdinX.agentOnly")
        let runtime=AgentRuntime(Desk())
        let host=OwnerHost(rooms:runtime,defaults:defaults)
        let event=Notification(name:NSApplication.didFinishLaunchingNotification)
        host.applicationDidFinishLaunching(event)
        _=host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
        let desk=runtime.directDesk
        precondition(runtime.started && runtime.classicDeferred && runtime.active.error==nil && runtime.active.recent.isEmpty)
        precondition(runtime.mode == .normal && runtime.space.loop != nil)
        precondition(host.statusMenuForProbe!.item(withTitle:"恢复 Classic")==nil)
        func visible(_ title:String)->Bool{NSApp.windows.contains{$0.title==title && $0.isVisible}}
        precondition(visible("智能体 · 任务") && !visible("和我说话"))
        if CommandLine.arguments.last=="reopen" {
            precondition(desk.agentGrant != nil && desk.dialogue.last?.text=="alive")
            precondition(desk.pendingRecovery && desk.direct.text=="unconfirmed" && desk.direct.target==nil)
            let value=try runtime.space.agentControl("read",["name":"START.md"])
            precondition(value["text"] as? String=="agent-home-fixture")
            print("Reopened same direct dialogue and agent space without Classic")
        }else{
            let provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[1],model:"local-fixture",anonymous:true)
            desk.provider=provider
            try runtime.space.keep(provider,nickname:"local")
            try desk.rememberModel()
            try runtime.space.setAgentAccess(Recipient(provider),enabled:true,direct:true)
            _=try runtime.space.agentControl("save",["name":"START.md","base":0,"text":"agent-home-fixture"])
            let link=host.monitor
            link.faultForProbe="hang"
            try link.connect(runtime)
            defer{link.disconnect()}
            let first=link.childForProbe!
            let report=link.reportForProbe!.fileHandleForReading
            let blocked=await Task.detached{report.availableData}.value
            precondition(first.isRunning && String(decoding:blocked,as:UTF8.self).contains("blocked"),"missing hang marker: \(blocked.count) bytes")
            host.model();host.access();host.talk()
            precondition(visible("和我说话") && visible("模型设置") && visible("权限与访问"))
            host.talk()
            desk.editDirect("agent")
            try desk.submitDirect(desk.directTarget)
            let run=runtime.runs.first!.id
            precondition(runtime.publicStatus=="normal 1")
            try await Task.sleep(for:.milliseconds(630))
            precondition(first.isRunning && desk.locked)
            link.disconnect()
            while first.isRunning {try await Task.sleep(for:.milliseconds(20))}
            precondition(first.terminationStatus==0)
            link.faultForProbe="exit"
            try link.connect(runtime)
            let second=link.childForProbe!
            while link.connected {try await Task.sleep(for:.milliseconds(20))}
            precondition(second.terminationStatus==79 && desk.engine?.runID==run)
            while desk.locked {try await Task.sleep(for:.milliseconds(20))}
            guard desk.dialogue.last?.text=="alive" else{throw Problem(desk.error ?? "no answer")}
            desk.editDirect("stop")
            try desk.submitDirect(desk.directTarget)
            do{try runtime.stopRun(run);preconditionFailure()}catch{}
            let current=runtime.runs.first!.id
            try runtime.stopRun(current)
            while desk.locked {try await Task.sleep(for:.milliseconds(20))}
            precondition(desk.runReceipt?["stop"] as? String=="Cancelled")
            Core.failNextStartAfterRead=true
            desk.editDirect("unconfirmed")
            try desk.submitDirect(desk.directTarget)
            let failed=desk.engine!.process
            while desk.locked {try await Task.sleep(for:.milliseconds(20))}
            precondition(failed.terminationStatus==81 && desk.runReceipt==nil && desk.pendingRecovery)
            precondition(desk.direct.text=="unconfirmed" && desk.direct.target==nil)
            host.talk();host.model();host.access()
            precondition(visible("和我说话") && visible("模型设置") && visible("权限与访问"))
            print("Worker died without receipt: draft returned unbound, recovery pending, controls available")
            host.pause();precondition(!desk.canTalk && runtime.space.loop==nil)
            print("Control windows survived blocked renderer; same run survived abnormal exit/replacement; stale stop denied; exact stop confirmed")
        }
        precondition(host.applicationShouldTerminate(NSApp) == .terminateNow)
        host.applicationWillTerminate(event)
    }
}
