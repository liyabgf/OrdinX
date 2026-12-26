import Foundation

@MainActor extension AgentRuntime {
    // A switch from this surface must never answer a permission prompt,
    // revoke a running grant, or strand materials on a rootless Desk.
    var navigationIssue:String? {
        let d=active
        if mode != .normal {return "请先在 OX 恢复运行"}
        if d.busy || d.stopping {return "请等当前操作结束"}
        if d.scopePrompt != nil {return "请先在 OX → 智能体任务中核对权限"}
        if d.online.writes || d.online.profile || (d.engine != nil && d.online.canWrite) {
            return "请先结束网页写入"
        }
        if d.dirty || d.stagedImage != nil || d.citation != nil || !d.shares.isEmpty || !d.pendingAttachments.isEmpty || d.error != nil {
            return "请先在 OX → 智能体任务处理修改、材料或错误"
        }
        return nil
    }
}

// Resolve only choices issued for this page. No paths travel on the wire.
// Freeze directory and lock identities once, not at every transcript poll.
@MainActor struct ProjectRoutes {
    private struct Route {
        let id=UUID()
        let url:URL
        let location:AgentLocation
        let title:String
        let hasInput:Bool
    }
    private let blank=UUID()
    private var routes=[Route]()
    init(_ runtime:AgentRuntime){
        let d=runtime.active
        var seen=Set<String>()
        if let location=d.loadedLocation {seen.insert(location.path)}
        func append(_ url:URL,_ location:AgentLocation,_ name:String,_ hasInput:Bool){
            guard seen.insert(location.path).inserted else{return}
            let title=String(decoding:name.utf8.prefix(200),as:UTF8.self)
            routes.append(Route(url:url,location:location,title:title,hasInput:hasInput))
        }
        for item in runtime.parked.prefix(24) {
            if let url=item.root,let location=item.loadedLocation {append(url,location,item.heading,!item.goal.isEmpty)}
        }
        for place in d.recent.prefix(25) where routes.count<24 && place.path.hasPrefix("/") {
            let url=URL(fileURLWithPath:place.path,isDirectory:true)
            guard let location=place.location ?? (try? AgentLocation(url)) else{continue}
            append(url,location,place.title,!place.input.isEmpty || place.pending != nil)
        }
    }
    func choices(in runtime:AgentRuntime)->[ProjectChoice]{
        var result=[ProjectChoice]()
        if runtime.active.root != nil {
            result.append(ProjectChoice(id:blank,title:"新对话",kind:.blank,hasInput:!runtime.active.unsent.isEmpty))
        }
        for route in routes {
            let item=runtime.parked.first{$0.loadedLocation==route.location}
            let kind:ProjectChoice.Kind
            if let item {kind=item.locked ? .running:(item.hasUpdate ? .updated:.parked)}
            else {kind = .recent}
            result.append(ProjectChoice(id:route.id,title:route.title,kind:kind,hasInput:item.map{!$0.goal.isEmpty} ?? route.hasInput))
        }
        return result
    }
    func open(_ id:UUID,in runtime:AgentRuntime,validate:()throws->Void)async throws {
        guard runtime.navigationIssue==nil else{throw Problem("现在不能切换项目。")}
        func checked()throws {
            try validate()
            guard runtime.navigationIssue==nil else{throw Problem("现在不能切换项目。")}
        }
        if id==blank,runtime.active.root != nil {try await runtime.change(validate:checked);return}
        guard let route=routes.first(where:{$0.id==id}) else{throw Problem("项目入口已过期。")}
        try await runtime.change(to:route.url,expected:route.location,validate:checked)
    }
}
