import Foundation

@MainActor extension AgentRuntime {
    func openSpace(_ url:URL,chooseAgent:((AgentLibraryReview)->AgentLibraryReview.Choice)?=nil)throws{
        guard projectsLoaded else{throw Problem("请先载入项目。")}
        func readyToSwitch()->Bool {
            !inProgress && !all.contains{$0.dirty || $0.stagedImage != nil || !$0.goal.isEmpty || !$0.pendingAttachments.isEmpty}
        }
        guard readyToSwitch() else{throw Problem("请先处理运行、草稿和未发内容")}
        let original=space
        let fm=FileManager.default
        guard fm.fileExists(atPath:url.appendingPathComponent("library.json").path) else{throw Problem("请选择已恢复的空间目录")}
        let next=Desk();next.alternateStorage=url
        let incoming=Space(url)
        if let issue=incoming.issue{throw Problem(issue)}
        var replacement:(AgentLocation,Int)?
        if let review=try space.reviewAgentSwitch(to:incoming) {
            let choice=chooseAgent?(review) ?? review.askOwner()
            switch choice {
            case .cancel:return
            case .keep:
                guard review.canKeep else {throw Problem("请先接回原自主空间。")}
            case .useIncoming:
                guard let other=review.alternative,let head=review.alternativeHead else {throw Problem("另一份空间不可用。")}
                replacement=(other,head)
            }
        }
        guard original===space,readyToSwitch(),try space.requireHome().revision==incoming.requireHome().revision else {throw Problem("现场已变化，请重新核对。")}
        if replacement==nil {try space.agentHome?.location?.check()}
        next.boot()
        if let error=next.error{throw Problem(error)}
        try active.remember()
        try active.clearTemp()
        try directDesk.flushDraft()
        if let (location,head)=replacement {try incoming.connectAgent(location,head:head)}
        replaceLibrary(incoming,project:next)
    }
    // A read is speculative until both the origin and destination still
    // match. It never locks the visible desk or owns a running turn.
    func change(to url:URL?=nil,temporary:Bool=false,expected:AgentLocation?=nil,
                validate:()throws->Void={})async throws {
        try Task.checkCancellation()
        guard projectsLoaded else{throw Problem("请先载入项目。")}
        let old=active
        guard !old.busy else{throw Problem("正在保存，稍后即可切换")}
        if old.temporary && (old.locked || old.dirty || old.stagedImage != nil || !old.goal.isEmpty) {
            throw Problem("临时聊天离开即清除。请先停止执行并处理未保存的内容。")
        }
        if old.root==nil && old.stagedImage != nil {throw Problem("请先发送或移除图片")}
        let origin=old.editTarget,scope=try space.projectScope()
        let prompt=old.scopePrompt?.run
        cancelNavigation()
        let job=ProjectJob()
        navigation=job
        defer{if navigation===job {navigation=nil}}
        func check()throws {
            try Task.checkCancellation()
            try job.check()
            guard navigation===job,active===old,origin==old.editTarget,!old.busy,
                  old.scopePrompt?.run==prompt,try space.projectScope()==scope else{
                throw Problem("原项目或输入已改变，请重新核对。")
            }
            try validate()
        }
        let previous:Desk?
        var resolved:AgentLocation?
        let saved=url.flatMap{place in old.recent.first{$0.path==place.path}}
        if let url {
            let location=try await ProjectIO.run(job:job){_ in try AgentLocation(url)}
            try check()
            if let expected,location != expected {throw Problem("项目已改变。")}
            if let known=saved?.location,known != location {throw Problem("原项目已被替换，请核对项目目录。")}
            resolved=location
            if old.loadedLocation?.path==location.path && old.root != nil {
                guard old.loadedLocation==location else{throw Problem("项目目录已改变。")}
                return
            }
            let resident=parked.first{$0.loadedLocation?.path==location.path}
            if let resident,resident.loadedLocation != location {throw Problem("后台项目已改变。")}
            previous=resident
        }else{previous=nil}
        var scanned:ProjectSnapshot?
        let next=previous ?? Desk()
        if previous==nil {
            next.rooms=self
            next.alternateStorage=old.alternateStorage
            next.provider=old.provider
            if let url {
                let request=ProjectRead(url:url,expected:resolved,saved:saved)
                let folder=old.storage
                let (snapshot,shortcuts)=try await ProjectIO.run(job:job){job in
                    (try request.read(job),ProjectCatalogue.shortcuts(folder))
                }
                try check()
                next.attempt{next.workspaceShortcuts=try shortcuts.get()}
                scanned=snapshot
                try next.install(snapshot)
                try next.restorePlace(saved)
            }else{
                next.temporary=temporary
                let blank=old.root==nil && !old.temporary
                next.restoreInput(temporary ? "":(blank ? old.goal:old.unsent),fromWindow:blank ? old.inputFromWindow:old.unsentFromWindow)
            }
        }
        try check()
        let destination=next.editTarget
        let model=next.engine==nil ? old.provider:next.provider
        let outgoing=try old.index()
        let library=try next.index(over:outgoing,model:model)
        let stage=try await library.stage(at:old.storage,scope:scope,job:job)
        if let scanned {try await ProjectIO.run(job:job){try scanned.checkVersion($0)}}
        try check()
        guard old.storage==next.storage,destination==next.editTarget,
              try old.index()==outgoing,try next.index(over:outgoing,model:model)==library else{
            throw Problem("项目正在变化，请重试。")
        }
        if let url,try AgentLocation(url) != next.loadedLocation {throw Problem("项目目录已改变，请重新核对。")}
        try stage.commit()
        next.accept(library)
        if next.engine==nil {
            if next.provider.account != model.account {next.shares=[]}
            next.provider=model
        }
        if let prompt=old.scopePrompt {old.resolveScope(prompt)}
        old.persistence?.cancel()
        switchSession(from:old,to:next)
        // A failed commit must not erase the temporary conversation.
        if old.temporary {next.attempt{try old.clearTemp()}}
    }
}
