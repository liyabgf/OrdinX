import SwiftUI
@main struct IndependentProbe {
    @MainActor static func main()async throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let rooms=AgentRuntime(Desk()),s=rooms.space,d=rooms.directDesk
        rooms.startAgent(.normal)
        switch CommandLine.arguments[2] {
        case "storage":
            // A separate fixture: one near-limit history, one damaged record,
            // and an unavailable write target must not invalidate other data.
            let folder=s.folder.appendingPathComponent("fixture",isDirectory:true)
            let source=Space(folder)
            guard var sample=s.independents.first else{throw Problem("no saved sample")}
            sample.history=[Data(repeating:65,count:4*1024*1024-1)]
            let first=UUID(),second=UUID()
            try source.change { state in state.independent=[sample];state.left=[first] }
            let large=Space(folder)
            precondition(!large.damaged && large.independents.first?.history==sample.history)
            try large.change { $0.right=[second] }
            var data=try object(Data(contentsOf:large.store))
            var records=data["independent"] as! [Object]
            records.append(["phase":"broken","note":"keep this record"])
            data["independent"]=records
            try encoded(data).write(to:large.store,options:.atomic)
            let partial=Space(folder)
            precondition(!partial.damaged && partial.agentsUnavailable && partial.independents.isEmpty)
            precondition(partial.state.left==[first] && partial.state.right==[second])
            try partial.change { $0.left=[] }
            let saved=try object(Data(contentsOf:partial.store))
            precondition((saved["independent"] as? NSArray)?.isEqual(to:records)==true)
            let reopened=Space(folder)
            precondition(reopened.agentsUnavailable && reopened.state.left.isEmpty && reopened.state.right==[second])
            // A directory in place of the file forces an atomic write failure.
            let fm=FileManager.default
            try fm.moveItem(at:reopened.store,to:folder.appendingPathComponent("saved.json"))
            try fm.createDirectory(at:reopened.store,withIntermediateDirectories:false)
            do {try reopened.change { $0.right=[] };preconditionFailure("write should fail")}catch{}
            precondition(reopened.state.right==[second])
            print("independent: large checkpoint, unreadable collection, unrelated changes and failed write OK")
        case "first":
            let p=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[1],model:"fixture",anonymous:true)
            try s.keep(p,nickname:"local")
            try s.authorize(Access(recipient:try Recipient(p),directOnly:true,delegation:true))
            d.provider=p;d.editDirect("parent")
            try d.submitDirect(d.directTarget)
            while d.locked {try await Task.sleep(for:.milliseconds(20))}
            guard d.runReceipt?["answer"] as? String=="bye",let a=s.independents.first,a.phase == .proposed,s.agents.isEmpty else{throw Problem(d.error ?? "no proposal")}
            try s.approveAgent(a)
            while s.independents[0].remaining>1 && s.independents[0].live {try await Task.sleep(for:.milliseconds(20))}
            precondition(s.independents[0].phase == .sent && s.independents[0].files["x"]=="saved")
            try await Task.sleep(for:.milliseconds(300))
            exit(0)
        case "resume":
            let a=s.independents[0]
            precondition(a.phase == .paused && a.remaining==1 && a.history.count==2)
            try s.approveAgent(a)
            while !s.agents.isEmpty {try await Task.sleep(for:.milliseconds(20))}
            let done=s.independents[0]
            precondition(done.phase == .done && done.result=="finished" && done.remaining==0)
            let grant=s.state.grants[0]
            _=try s.assistant(["action":"propose","body":"again","calls":3,"id":a.id.uuidString],grant)
            // Seed a clean between-call checkpoint for the next process.
            var ready=s.independents[0];ready.phase = .ready;ready.run=UUID();try s.saveAgent(ready)
        default:
            while s.independents[0].live {try await Task.sleep(for:.milliseconds(20))}
            let done=s.independents[0]
            precondition(done.result=="reused" && done.remaining==1)
            let grant=s.state.grants[0]
            _=try s.assistant(["action":"propose","body":"blocked","calls":2],grant)
            try s.approveAgent(s.independents[1])
            while s.independents[1].phase == .ready {try await Task.sleep(for:.milliseconds(20))}
            try s.authorize(grant)
            precondition(s.agents.isEmpty && s.independents[1].phase == .paused && s.independents[1].files.isEmpty)
            try s.haltAgent(done.id,remove:true)
            precondition(s.independents.count==1)
            print("independent: parent ended, debit, ambiguous restart, resume, clean restart, reuse, revoke, delete OK")
        }
    }
}
