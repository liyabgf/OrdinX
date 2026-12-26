// Regression test of the contract across a real desk, ox-core and a loopback provider.
#if PROBE
import SwiftUI
@main struct StructureProbe {
    @MainActor static func main() async throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let runtime = AgentRuntime(Desk()), d = runtime.directDesk
        let mode = CommandLine.arguments[2]
        if mode.hasPrefix("job-") {
            let space=runtime.space
            let model=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[1], model:"fixture", anonymous:true)
            try space.keep(model,nickname:"local")
            try space.authorize(Access(recipient:try Recipient(model),works:true))
            try space.addJob("SCHEDULED",provider:model,minutes:1,count:2,calls:1,online:false,folderID:nil,path:"")
            let interrupted=mode=="job-interrupted"
            if interrupted {
                try space.change { state in state.jobs[0].inFlight=true;state.jobs[0].remaining=1 }
            }
            let deferred=mode=="job-deferred" || mode=="job-abandon"
            runtime.startAgent(mode=="job-safe" ? .safe:.normal,waitForCatalogue:deferred)
            let due=Date().addingTimeInterval(120)
            if deferred || mode=="job-safe" {
                precondition(space.loop==nil && space.working.isEmpty)
                if mode=="job-deferred" {
                    try await runtime.activateProjects(openLast:false)
                }else{
                    if deferred {runtime.abandonBootstrap()}
                    space.poll(now:due)
                    precondition(runtime.mode == .safe && space.loop==nil && space.working.isEmpty && space.state.jobs[0].remaining==2)
                    return
                }
            }
            precondition(space.loop != nil && runtime.mode == .normal)
            space.poll(now:due)
            space.poll(now:due.addingTimeInterval(1))
            if !interrupted {
                precondition(space.working.count==1 && space.state.jobs[0].inFlight)
                while !space.working.isEmpty {try await Task.sleep(for:.milliseconds(10))}
            }
            let job=space.state.jobs[0]
            precondition(!job.inFlight && job.remaining==1 && job.paused==interrupted,job.last)
            if !interrupted {precondition(job.last=="DONE",job.last)}
            runtime.stopBackground()
            return
        }
        runtime.startAgent(.normal)
        // The host keeps the diagnostic. A shared view only receives a category
        // and confirmed facts; malformed counters must not suppress recovery.
        if mode=="HISTORY" {
            let secret="fixture-local-detail"
            precondition(Desk.activity("computer",op:"run").contains("真实 Mac"))
            precondition(Desk.activity("shell",op:nil).contains("隔离"))
            precondition(!Desk.activity("web",op:secret).contains(secret))
            let sample=Desk()
            sample.reportStep([["name":"shell"],["name":"computer"]])
            precondition(sample.phase.contains("2 项操作") && sample.attempts==2)
            for kind in ["Model","Cancelled","Storage","Deadline","Protocol","CallBudget","unknown"] {
                let receipt:Object=["state":"stopped","stop":secret,"progress":["stop_kind":kind,"detail":secret],
                                    "observed":["tool_attempts":2]]
                let line=Line.stopped(receipt,version:12)
                precondition(!line.sharedBody.contains(secret) && line.sharedBody.contains("v12") && line.sharedBody.contains("2 次"))
                if kind=="Model" {precondition(line.body.contains(secret) && line.sharedBody.contains("模型"))}
                if kind=="Cancelled" {precondition(line.sharedBody.contains("已停止"))}
            }
            for bad:Any in [false,-1,"0",NSNull()] {
                let malformed=try object(encoded(["state":"stopped","observed":["tool_attempts":bad]]))
                precondition(!Provider.stoppedBeforeTools(malformed) && Provider.stopNotice(malformed).contains("未知"))
            }
            let raw=Line.speech(.stopped,secret)
            precondition(!raw.sharedBody.contains(secret))
            d.messages=[raw]
            let chat=try PanelSession(d).snapshot()
            precondition(!chat.transcript.contains(secret) && !chat.status.contains(secret))
            d.messages=[]
        }
        if mode == "reopen" {
            let records = try await d.reviews()
            precondition(d.direct.text=="FIRST\nSECOND" && d.direct.target==nil && records.isEmpty && d.dialogue.isEmpty)
            print("REOPEN draft=\(d.direct.text.debugDescription) markers=\(records.count) history=\(d.dialogue.count)")
            return
        }
        let p = Provider(address:"http://127.0.0.1:" + CommandLine.arguments[1], model:"fixture", anonymous:true)
        if mode=="project-reopen" {
            let index=try RecoveryReader.index(d.storage)
            guard let place=index.places.first,let inputs=place.pending else{throw Problem("missing local inputs")}
            precondition(inputs.texts==["FIRST","FIRST","SECOND"] && place.input=="UNSENT")
            let preview=try RecoveryReader.preview(place)
            precondition(preview.progress?.recorded==3 && preview.progress?.answered==0)
            precondition(!preview.outline.contains("FIRST") && !preview.outline.contains("SECOND"))
            let partial:Object=["run_id":inputs.run.uuidString,"version":inputs.version,"state":"stopped",
                "progress":["recorded":3,"answered":1,"stop_kind":"Model"]]
            precondition(inputs.pending(partial)==["FIRST","SECOND"])
            for recorded in 0...inputs.texts.count {
                for answered in 0...recorded {
                    for kind in ["Model","Cancelled"] {
                        var receipt=partial
                        receipt["progress"]=["recorded":recorded,"answered":answered,"stop_kind":kind]
                        let kept=kind=="Cancelled" ? recorded:answered
                        precondition(inputs.pending(receipt)==Array(inputs.texts.dropFirst(kept)))
                    }
                }
            }
            for invalid:Object in [["run_id":"other"],["version":inputs.version+1],["progress":["recorded":2,"answered":3,"stop_kind":"Model"]]] {
                precondition(inputs.pending(partial.merging(invalid){_,new in new})==inputs.texts)
            }
            try await runtime.activateProjects(openLast:true)
            precondition(runtime.active.goal=="FIRST\nFIRST\nSECOND\nUNSENT",runtime.active.error ?? runtime.active.goal)
            return
        }
        try runtime.space.keep(p,nickname:"fixture")
        d.provider = p
        if mode=="PROJECT" {
            try await runtime.activateProjects(openLast:false)
            let project=runtime.active
            project.provider=p
            Core.batchNextNotes=2
            for text in ["FIRST","FIRST","SECOND"] {try project.submitProject(text,at:project.projectTarget)}
            precondition(Array(project.waiting)==["FIRST","SECOND"])
            project.editProjectText("UNSENT")
            try project.remember()
            let index=project.storage.appendingPathComponent("library.json")
            let snapshot=try Data(contentsOf:index)
            while project.locked {try await Task.sleep(for:.milliseconds(10))}
            precondition(project.waiting.isEmpty)
            precondition(project.windowInput==nil && project.textRestriction?.contains("接回文字")==true)
            guard let failure=project.messages.last(where:{$0.kind == .stopped}) else{throw Problem("missing project stop row")}
            precondition(failure.sharedBody.contains("模型") && failure.sharedBody.contains("未记录"),failure.sharedBody)
            precondition(project.goal=="FIRST\nFIRST\nSECOND\nUNSENT")
            // Replay the last index before the finish callback, with a settled receipt.
            try snapshot.write(to:index,options:.atomic)
            return
        }
        if mode == "BLANK" {
            var a = Independent(id:UUID(), recipient:try Recipient(p), direct:true, grant:UUID(), goal:mode, remaining:1)
            do {
                try await a.accept(["choices":[["finish_reason":"stop","message":["content":"   "]]]],space:runtime.space)
                preconditionFailure("blank accepted")
            } catch { print("INDEPENDENT blank=rejected") }
        }
        func send(_ text:String) throws {
            d.editDirect(text)
            try d.submitDirect(d.directTarget)
        }
        if mode=="FIRST" {Core.batchNextNotes=1}
        if mode=="REPEAT" {Core.batchNextNotes=2}
        if mode=="HISTORY" {
            guard let scope=d.directTarget.scope else{throw Problem("no destination")}
            let fields=try object(JSONEncoder().encode(scope))
            precondition(ConversationScope.read(fields)==scope)
            precondition(ConversationScope.read(fields.merging(["unrecognized":"x"]){_,v in v})==nil)
            precondition(ConversationScope.read(fields.merging(["access_id":"broken"]){_,v in v})==nil)
            for key in ConversationScope.CodingKeys.allCases {
                var other=fields
                other[key.rawValue]=UUID().uuidString
                guard let changed=ConversationScope.read(other) else{throw Problem("missing scope field")}
                precondition(changed != scope && !DirectLine(role:"user",text:"x",scope:changed).belongs(to:d.directTarget))
            }
            let panel=try PanelSession(d)
            let event=PanelSend(event:UUID(),offer:try panel.snapshot().offer,text:mode)
            let ack=try panel.send(event),duplicate=try panel.send(event)
            precondition(ack.accepted && duplicate.accepted)
            panel.retire()
        }else{try send(mode)}
        if mode == "FIRST" {try send("SECOND")}
        if mode == "REPEAT" {try send(mode);try send(mode);d.editDirect("UNSENT")}
        let observer=try PanelSession(d)
        let active=try observer.snapshot()
        guard let id=d.engine?.runID,active.running,active.status.contains(String(id.uuidString.prefix(8))) else{throw Problem("panel run identity missing")}
        if mode=="REPEAT" {precondition(active.status.contains("2 条补充待收录"))}
        while d.locked {try await Task.sleep(for:.milliseconds(10))}
        let settled=try observer.snapshot()
        precondition(!settled.running && !d.finishing)
        guard let receipt=d.runReceipt,let state=receipt["state"] as? String else {throw Problem("missing receipt")}
        if mode=="FIRST" || mode=="REPEAT" || mode=="BLANK" {
            precondition(settled.restriction != nil && settled.status==d.messages.last?.sharedBody)
            precondition(!settled.transcript.contains("UNSENT") && !settled.status.contains("UNSENT"))
            let expected=["FIRST":"FIRST\nSECOND","REPEAT":"REPEAT\nREPEAT\nREPEAT\nUNSENT","BLANK":"BLANK"]
            precondition(state=="stopped" && d.direct.text==expected[mode] && d.direct.target==nil && d.dialogue.isEmpty)
        }
        let usage=(receipt["usage"] as? [Any])?.count ?? -1
        print("\(mode) state=\(state) stop=\(receipt["stop"] ?? "-") slots=\(usage) draft=\(d.direct.text.debugDescription) pending=\(d.pendingRecovery)")
        if mode == "HISTORY" {
            precondition(d.dialogue.map(\.text)==["HISTORY","DONE"])
            d.messages=[Line("我","DISPLAY_ONLY")]
            try send("NEXT")
            while d.locked {try await Task.sleep(for:.milliseconds(10))}
            guard d.runReceipt?["answer"] as? String == "DONE" else {throw Problem("missing follow-up")}
        }
    }
}
#endif
