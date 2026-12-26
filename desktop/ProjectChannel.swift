import Foundation

@MainActor final class ProjectChannel {
    private weak var runtime:AgentRuntime?
    private weak var desk:Desk?
    private var activation:UUID
    private var routes:ProjectRoutes
    private let library:String
    private var root:URL?
    private var target:ProjectTarget?
    private var offer=UUID()
    private var revision:UUID?
    private var rows=[ProjectFrame.Row]()
    private var trimmed=false
    init(_ runtime:AgentRuntime)throws {
        let d=runtime.active
        guard runtime.started,runtime.projectsLoaded,!d.temporary,!d.unreadableLibrary,!d.background else{
            throw Problem("请先核对资料库并打开普通项目。")
        }
        self.runtime=runtime;desk=d;activation=runtime.activation;root=d.root
        library=try runtime.space.projectScope()
        routes=ProjectRoutes(runtime)
    }
    private func owner()throws->Desk {
        guard let runtime,let d=desk,runtime.active===d,runtime.activation==activation,
              !d.temporary,!d.unreadableLibrary,d.root==root else{throw Problem("对话已切换，请重新接入。")}
        return d
    }
    // The steady-state poll must not repeatedly stat the project volume on
    // MainActor. Recheck the in-memory owner across the suspension. Keep a
    // synchronous final check only at the index/navigation commit barrier.
    private func checkedOwner()async throws->Desk {
        let d=try owner()
        guard let runtime else{throw CancellationError()}
        let folder=runtime.space.folder,scope=library,url=root,location=d.loadedLocation
        try await ProjectIO.run(ProjectIO.identity){_ in
            guard try AgentHome.scope(folder)==scope else{throw Problem("资料库已切换。")}
            if let url,try AgentLocation(url) != location {throw Problem("项目已替换。")}
        }
        guard try owner()===d,d.loadedLocation==location,runtime.space.folder==folder else{throw CancellationError()}
        return d
    }
    private func check()throws->Desk {
        let d=try owner()
        guard let runtime,try AgentHome.scope(runtime.space.folder)==library else{throw Problem("资料库已切换。")}
        if let root,try AgentLocation(root) != d.loadedLocation {throw Problem("项目已替换。")}
        return d
    }
    private func apply(_ command:ProjectCommand,to d:Desk,in runtime:AgentRuntime)async throws {
        let frozen=target
        target=nil
        guard command.offer==offer,let frozen,frozen==d.projectTarget else{throw Problem("现场已改变。")}
        switch command.operation {
        case .save(let text):
            guard d.windowInput != nil,text.utf8.count<=ProjectFrame.maxText else{throw Problem("请核对草稿。")}
            try await d.checkpoint(windowText:text){
                guard try check()===d,d.windowInput != nil,d.projectTarget==frozen else{throw Problem("现场已改变。")}
            }
            // A save may only roll the client's pending send forward over
            // its own text revision, never over a changed target.
            guard frozen.matchesDestination(d.projectTarget) else{throw Problem("发送条件已改变。")}
        case .send:
            guard d.textRestriction==nil,let draft=d.windowInput,!draft.text.isEmpty else{throw Problem("请核对发送条件。")}
            try Task.checkCancellation()
            guard try check()===d else{throw Problem("对话已切换。") }
            try d.submitProject(draft.text,at:frozen)
            root=d.root
            // Launch is already committed. Never report rejection if the
            // subsequent index flush fails: doing so could cause a second send.
            do{try await d.checkpoint()}
            catch is CancellationError {}catch{if runtime.active===d {d.error=error.localizedDescription}}
            if frozen.location==nil {routes=ProjectRoutes(runtime)}
        case .open(let id):
            try await routes.open(id,in:runtime){
                guard try check()===d,d.projectTarget==frozen else{throw Problem("现场已改变。")}
            }
            scratch=nil
            activation=runtime.activation;desk=runtime.active;root=runtime.active.root
            revision=nil
            routes=ProjectRoutes(runtime)
        }
    }
    private var browser:ProjectBrowser?
    private func readable(_ d:Desk)->Bool {
        d.binding != nil && !d.locked && !d.versions.isEmpty && runtime?.mode == .normal
    }
    private func browse(_ key:UUID,_ d:Desk)async throws->BrowsePage {
        guard let browser,let frozen=target,frozen==d.projectTarget,readable(d),let binding=d.binding else{throw Problem("过期")}
        let versions=d.versions,store=FileDrafts(home:Desk.hostStorage,library:library,project:binding.location)
        let (updated,result)=try await ProjectIO.run(ProjectIO.browsing){job in
            try browser.read(key,binding,store,versions,frozen.base,job)
        }
        guard try await checkedOwner()===d,frozen==d.projectTarget,readable(d) else{throw Problem("过期")}
        self.browser=updated;scratch=updated.session
        return result
    }
    // A checkpoint can outlive the offer to publish it. A changed head or
    // composer invalidates the latter, not the old draft's provenance.
    private var scratch:DraftSession?
    private func save(_ r:DraftRequest,_ d:Desk)async->DraftReply {
        guard let session=scratch,session.ticket==r.ticket,session.revision==r.revision,
              d.loadedLocation==session.store.project,runtime?.mode == .normal else{return DraftReply()}
        do {
            let revision=try await ProjectIO.commit{try session.store.change(session,r.body)}
            scratch?.revision=revision
            if r.body==nil {scratch=nil;offeredEditor=nil}
            return DraftReply(success:true,revision:revision)
        }catch{return DraftReply()}
    }
    private var offeredEditor:ProjectEditTarget?
    private func submit(_ request:ReviewSubmission,_ d:Desk)async throws->ReviewResult {
        let ticket=request.ticket
        // A receipt is evidence even after a cold reopen. This branch never
        // schedules work and does not depend on the current page or head.
        if let recorded=d.versions.first(where:{$0.ownerReceipt?.ticket==ticket})?.ownerReceipt {return recorded}
        if let previous=d.reviewNotice,previous.ticket==ticket {return previous}
        let stale=ReviewResult(ticket:ticket,message:"操作入口已失效。请核对版本回执，勿重复提交。")
        guard var proposal=browser?.proposal,proposal.id==ticket,let frozen=offeredEditor else{return stale}
        // Publication references an acknowledged revision, never a fresh
        // client payload. Keep this text frozen through owner confirmation.
        var text:String?
        if case .file=proposal.source {
            guard let session=scratch,session.ticket==browser?.session?.ticket,
                  let revision=request.revision,session.revision==revision,
                  let saved=try? await session.checkpoint(),
                  saved.revision==revision else{return stale}
            proposal.draft=session;text=saved.body.text
        }else if request.revision != nil {return stale}
        browser=nil;offeredEditor=nil
        func valid()throws->Bool {
            try Task.checkCancellation()
            return try check()===d && target==d.projectTarget && frozen==d.editTarget && readable(d) &&
                runtime?.navigationIssue==nil && runtime?.navigation==nil && d.windowInput != nil && d.waiting.isEmpty && !d.background
        }
        guard try valid(),let operation=try? proposal.mutation(text) else{return stale}
        guard await proposal.confirm(d,text) else{return ReviewResult(ticket:ticket,message:"已取消，未提交。")}
        guard try valid() else{return stale}
        // Desk reserves immediately, then owns a separate task. Disconnecting
        // cancels only this waiter. Never retry a submitted operation.
        d.commit(operation,review:proposal)
        while d.busy {try await Task.sleep(for:.milliseconds(40))}
        guard let notice=d.reviewNotice,notice.ticket==ticket else{throw Problem("请核对回执")}
        return notice
    }
    private var responding=false
    func respond(_ request:ProjectPoll)async throws->ProjectFrame {
        guard !responding else{throw Problem("上次请求尚未结束。")}
        responding=true
        defer{responding=false}
        try Task.checkCancellation()
        guard [request.command != nil,request.browse != nil,request.submit != nil,request.checkpoint != nil].filter({$0}).count<=1,request.protocolVersion==ProjectPoll.version,let runtime else{throw Problem("请求格式错误")}
        let original=try await checkedOwner()
        // A queued Send may follow a Save. Don't roll it onto a grant or
        // recipient changed during the final asynchronous identity check.
        var savedTarget:ProjectTarget?
        var ack:ProjectFrame.Ack?
        if let command=request.command {
            do {
                try await apply(command,to:original,in:runtime)
                if case .save=command.operation {savedTarget=original.projectTarget}
                ack = .accepted
            }
            catch {ack = .rejected} // Internal errors may contain paths or credentials.
        }
        var saved:DraftReply?
        if let request=request.checkpoint {saved=await save(request,original)}
        var outcome:ReviewResult?
        if let request=request.submit {outcome=try await submit(request,original)}
        var result:BrowsePage?
        if let key=request.browse {
            let edit=original.editTarget
            offeredEditor=nil
            do {
                result=try await browse(key,original)
                if edit==original.editTarget,runtime.navigationIssue==nil,original.windowInput != nil,original.waiting.isEmpty {offeredEditor=edit}
                else if result?.action != nil {result?.action=nil;result?.note="只读 · 请先核对项目输入、权限或修改"}
            }
            catch {result=BrowsePage(title:"无法显示这一页",note:"现场可能已改变，或文件不支持文本预览。请返回版本目录核对。")}
        }
        let d=request.command==nil && request.browse==nil && request.submit==nil ? original:try await checkedOwner()
        let next=d.projectTarget
        if let savedTarget,savedTarget != next {ack = .rejected}
        if target != next {
            browser=nil;result=nil;target=next;offer=UUID()
        }
        if !readable(d) {browser=nil;result=nil}
        else if browser==nil {browser=ProjectBrowser()}
        if revision != d.transcriptRevision {
            revision=d.transcriptRevision
            rows=[];trimmed=d.historyStart>0
            var budget=64000
            for line in d.messages.reversed() where line.kind != .other {
                if rows.count==24 || budget<=0 {trimmed=true;break}
                let text=line.sharedBody
                let body=Self.tail(text,budget)
                trimmed = trimmed || text.utf8.count>budget
                budget-=body.utf8.count
                rows.append(.init(id:line.id,who:line.who,body:body))
            }
            rows.reverse()
        }
        let id=next.identity
        var destination=id.recipient?.label ?? "未配置项目模型"
        if id.agent != nil {destination+=" · 自主空间"}
        if id.access != nil {destination+=" · 个人资料"}
        destination=(id.full == nil ? "":"完全权限 · ")+Self.tail(destination,480)
        return ProjectFrame(offer:offer,page:activation,input:d.windowInput,choices:routes.choices(in:runtime),
                            navigationIssue:runtime.navigationIssue,title:Self.tail(d.heading,300),destination:destination,source:next.input,
                            run:id.run,phase:Self.tail(d.phase,512),waiting:d.waiting.count,rows:rows,trimmed:trimmed,
                            live:Self.tail(d.stream.text,24000),restriction:d.textRestriction,ack:ack,catalogue:browser?.root,result:result,outcome:outcome,
                            receipt:d.reviewNotice?.message ?? d.versions.first?.ownerReceipt?.message,saved:saved)
    }
    private static func tail(_ value:String,_ limit:Int)->String {
        if value.utf8.count<=limit{return value}
        return "…"+String(decoding:value.utf8.suffix(limit),as:UTF8.self)
    }
}
