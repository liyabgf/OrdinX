import Foundation

// Host-only. Not a transferable authorization. The run is part of the target:
// a delayed supplement cannot become the first message of another turn.
struct ProjectTarget:Equatable {
    let identity:DirectTarget
    let activation,policy:UUID?
    let location:AgentLocation?
    let base,latest,selected,input:Int
    let temporary,currentOnly,draft,writes,profile:Bool
    let scoped:[UUID]
    let home:UUID?
    var composer:UUID
    var queued:Int
    func matchesDestination(_ next:ProjectTarget)->Bool {
        var original=self
        original.composer=next.composer;original.queued=next.queued
        return original==next
    }
}
@MainActor extension Desk {
    var projectTarget:ProjectTarget {makeProjectTarget(directTarget)}
    func makeProjectTarget(_ live:DirectTarget)->ProjectTarget {
        let source=pendingDraft ? selected:(currentOnly ? base:(suggestedCopy(agent:live.agent)?.id ?? base))
        return ProjectTarget(identity:live,activation:rooms?.activation,policy:rooms?.runPolicy,location:loadedLocation,
                      base:base,latest:versions.first?.id ?? 0,selected:selected,input:source,
                      temporary:temporary,currentOnly:currentOnly,draft:pendingDraft,
                      writes:online.writes,profile:online.profile,
                      scoped:space.projectGrants.map(\.id)+turnScopes.map(\.id),home:space.agentHome?.revision,
                      composer:composerRevision,queued:waiting.count)
    }
    func editProjectText(_ value:String){
        if goal.isEmpty {typingTarget=projectTarget}
        goal=value
        if value.isEmpty {typingTarget=nil}
    }
    func needsProjectConfirmation(_ next:ProjectTarget)->Bool {
        guard !goal.isEmpty,let old=typingTarget else{return reviewWindowInput}
        // Edits and acknowledged supplements do not redirect a message.
        return !old.matchesDestination(next)
    }
    func submitProject(_ text:String,at target:ProjectTarget)throws {
        guard !isDirect,!background,target==projectTarget else{throw Problem("项目、任务或发送条件已改变，请重新核对。")}
        if let root {
            guard let location=loadedLocation,location.url.path==root.resolvingSymlinksInPath().path,
                  (try? AgentLocation(root))==location else{throw Problem("项目目录已改变，请重新打开项目。")}
        }
        try submit(text,native:nil)
    }
    var windowInput:WindowInput? {
        guard !preparingImage,goal.isEmpty || (inputFromWindow && goal.utf8.count<=ProjectFrame.maxText),
              stagedImage==nil,citation==nil,shares.isEmpty,pendingAttachments.isEmpty,!dirty else{return nil}
        return WindowInput(revision:composerRevision,text:goal)
    }
    var textRestriction:String? {
        if !canTalk {return "已暂停"}
        if scopePrompt != nil {return "等待你在 OX → 智能体任务中核对权限"}
        if busy || finishing {return "请等当前操作结束"}
        if online.writes || online.profile || (engine != nil && online.canWrite) {return "请先关闭网页写入"}
        if windowInput==nil {
            if !goal.isEmpty && !inputFromWindow {
                return goal.utf8.count>ProjectFrame.maxText ? "草稿过长，请到 OX → 智能体任务复制文字":"请到 OX → 智能体任务核对并接回文字，不会自动发送"
            }
            return "有未处理的材料或修改，请到 OX → 智能体任务核对"
        }
        if selected != base && !pendingDraft {return "请先在 OX → 智能体任务核对版本"}
        if provider.modelID.isEmpty || (try? provider.endpoint())==nil {return "请从 OX 设置项目模型"}
        if error != nil {return "项目有待核对的问题，请到 OX → 智能体任务检查"}
        return nil
    }
}

// Freeze the selected revision before local or independent owner confirmation.
struct ProjectEditTarget:Equatable {
    let project:ProjectTarget
    let filename:String
    let editor:UUID
}
@MainActor extension Desk {
    var editTarget:ProjectEditTarget {
        ProjectEditTarget(project:projectTarget,filename:filename,editor:editorRevision)
    }
    func confirmVersion(_ target:ProjectEditTarget){
        guard !locked,!dirty,target==editTarget else{error="稿件已改变，请重新核对版本。";return}
        commit(.restore(target.project.selected,adopt:target.project.draft))
    }
}
