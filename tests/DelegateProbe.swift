import SwiftUI
@main struct DelegateProbe {
    @MainActor static func main()async throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let rooms=AgentRuntime(Desk())
        rooms.startAgent(.safe)
        let desk=rooms.directDesk
        desk.provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[1],model:"fixture",anonymous:true)
        precondition(!rooms.allowReviews)
        rooms.allowReviews=true
        desk.editDirect("private goal")
        try desk.submitDirect(desk.directTarget)
        var stopped=false
        while desk.locked {
            if !stopped,let run=rooms.runs.first,run.notes[2]=="fast" {
                precondition(run.reviewing==[1])
                try rooms.stopReview(run.id,1)
                stopped=true
            }
            try await Task.sleep(for:.milliseconds(20))
        }
        guard stopped,desk.runReceipt?["answer"] as? String=="synthesis" else{throw Problem(desk.error ?? "no synthesis")}
        desk.editDirect("parent control")
        try desk.submitDirect(desk.directTarget)
        while desk.locked {try await Task.sleep(for:.milliseconds(20))}
        guard desk.runReceipt?["answer"] as? String=="managed",desk.activeReviewIDs.isEmpty else{throw Problem(desk.error ?? "parent control failed")}
        desk.editDirect("tree goal")
        try desk.submitDirect(desk.directTarget)
        var sent=false
        while desk.locked {
            if !sent,let run=rooms.runs.first,run.reviewing.contains(2){
                precondition(run.notes[2]?.contains("由助手 1 创建")==true)
                try rooms.noteReview(run.id,2,"owner direction")
                sent=true
                _=try await URLSession.shared.data(from:URL(string:"http://127.0.0.1:"+CommandLine.arguments[1]+"/ready")!)
            }
            try await Task.sleep(for:.milliseconds(20))
        }
        guard sent,desk.runReceipt?["answer"] as? String=="tree done" else{throw Problem(desk.error ?? "tree failed")}
        print("nested dispatch / native owner direction passed")
        print("nonblocking / parent stop / revised task / synthesis passed")
        print("parallel / early preview / single stop / synthesis passed")
    }
}
