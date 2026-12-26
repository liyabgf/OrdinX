import Foundation

struct ModelSetupRequired:Error {}

// A snapshot never exposes Desk or a cancellation closure. Resolve each command
// against the currently live run, not the currently visible project.
struct RunStatus:Identifiable {
    enum Origin:String {case direct="小窗", project="项目", scheduled="托付"}
    let id:UUID
    let origin:Origin
    let phase:String
    let stopping:Bool
    let start:Date?
    let title:String
    var reviewing=[Int]()
    var notes=[Int:String]()
}
@MainActor extension AgentRuntime {
    private var running:[Desk]{(all+Array(space.working.values)).filter{$0.engine != nil}}
    var runs:[RunStatus]{
        running.compactMap{d in
            guard let id=d.engine?.runID else{return nil}
            return RunStatus(id:id,origin:d.isDirect ? .direct:(d.background ? .scheduled:.project),
                             phase:d.phase,stopping:d.stopping,start:d.runStart,title:d.background ? "后台任务":d.heading,reviewing:d.activeReviewIDs,notes:d.reviewNotes)
        }
    }
    func noteReview(_ run:UUID,_ id:Int,_ note:String)throws {
        guard let desk=running.first(where:{$0.engine?.runID==run}) else{throw Problem("任务已结束")}
        try desk.noteReview(id,note)
    }
    func stopReview(_ run:UUID,_ id:Int)throws{
        guard let desk=running.first(where:{$0.engine?.runID==run}) else{throw Problem("任务已结束")}
        try desk.cancelReview(id)
    }
    func stopRun(_ id:UUID)throws{
        guard let desk=running.first(where:{$0.engine?.runID==id}),!desk.stopping else{
            throw Problem("该任务已结束或正在停止。")
        }
        desk.stop()
    }
    var publicStatus:String {
        let state=mode == .normal ? "normal":(mode == .safe ? "safe":(directWhilePaused ? "direct":"paused"))
        return state+" "+String(running.count+space.agents.count)
    }
}
