import Foundation
import Combine

// Running work keeps its own Desk and receives its own callbacks even when hidden.
// Only the visible desk maintains the recent list.
@MainActor final class AgentRuntime:ObservableObject {
    @Published var allowReviews=false
    let panel=PanelManager()
    let directPanel=PanelManager()
    @Published private(set) var active:Desk
    @Published private(set) var parked=[Desk]()
    @Published private(set) var space:Space
    enum Mode {case normal,safe,paused}
    @Published private(set) var mode:Mode = .normal
    @Published private(set) var directDesk:Desk
    private(set) var started=false
    // Independent of scheduler mode: talking, resuming and opening a project
    // are three different choices after a crash.
    // Standalone Desk adapters can load a project before a host starts.
    @Published private(set) var projectsLoaded=true
    var classicDeferred:Bool {!projectsLoaded} // Compatibility for older probes.
    private(set) var activation=UUID()
    private(set) var runPolicy=UUID()
    @Published private(set) var directWhilePaused=false
    @Published var navigation:ProjectJob?
    func cancelNavigation(){active.cancelBrowse();active.cancelHistory();navigation?.cancel();navigation=nil}
    private var restoration:Task<Void,Never>?
    var hasUnsent:Bool {
        directDesk.draftSaveError != nil || projects.contains{$0.dirty || $0.stagedImage != nil ||
            (($0.temporary || $0.unreadableLibrary) && !$0.goal.isEmpty) || ($0 !== active && !$0.goal.isEmpty)}
    }
    var inProgress:Bool {all.contains{$0.locked} || !space.working.isEmpty || !space.agents.isEmpty}

    var projects:[Desk]{[active]+parked}
    var all:[Desk]{projects+[directDesk]}
    private var awaitingCatalogue=false
    private var defaultTarget:DirectTarget?
    func startAgent(_ requested:Mode,waitForCatalogue:Bool=false){
        guard !started else{return}
        started=true
        mode=requested
        projectsLoaded=false
        let useDefault=waitForCatalogue && !directDesk.hasDirectSelection
        directDesk.bootDirect(defaultModel:Provider())
        if requested == .normal && space.issue != nil {mode = .safe}
        awaitingCatalogue=waitForCatalogue
        if useDefault {defaultTarget=directDesk.directTarget}
        if !waitForCatalogue {startBackground()}
    }
    // Cancelling a normal catalogue bootstrap must not silently start scheduled
    // work, nor leave the mode claiming that it has started.
    func abandonBootstrap(){
        guard awaitingCatalogue else{return}
        awaitingCatalogue=false;defaultTarget=nil
        if mode == .normal {mode = .safe}
        Programs.shared.setSuspended(true)
    }
    func activateProjects(openLast:Bool,returnToChat:Bool=true)async throws {
        guard !projectsLoaded else{return}
        let owner=active,folder=owner.storage,page=activation,policy=runPolicy
        let scope=try space.projectScope()
        let catalogue=try await ProjectIO.run{_ in ProjectCatalogue(folder)}
        let place=catalogue.last(openLast)
        var snapshot:ProjectSnapshot?,failure:String?
        if let place {
            let request=ProjectRead(url:URL(fileURLWithPath:place.path,isDirectory:true),expected:place.location,saved:place)
            do {snapshot=try await ProjectIO.run{try request.read($0)}}
            catch is CancellationError {throw CancellationError()}
            catch {failure=error.localizedDescription}
        }
        try Task.checkCancellation()
        guard !projectsLoaded,active===owner,activation==page,policy==runPolicy,
              folder==owner.storage,try space.projectScope()==scope else{throw Problem("载入期间现场已改变。")}
        owner.restoreCatalogue(catalogue)
        if let snapshot {owner.attempt{try owner.install(snapshot);try owner.restorePlace(place)}}
        if let failure {owner.error=failure}
        if returnToChat {owner.returnToChat()}
        projectsLoaded=true
        if owner.root != nil {owner.scheduleRemember()}
        if awaitingCatalogue {
            awaitingCatalogue=false
            if let defaultTarget,defaultTarget==directDesk.directTarget,!directDesk.hasDirectSelection,
               !directDesk.locked,directDesk.direct.text.isEmpty {directDesk.provider=owner.provider}
            self.defaultTarget=nil
            if mode == .normal && owner.error != nil {mode = .safe}
            startBackground()
        }
    }
    func allowDirectOnly(){
        guard mode == .paused else{return}
        directWhilePaused=true
    }
    private func startBackground(){
        Programs.shared.setSuspended(mode != .normal)
        guard mode == .normal else{return}
        space.start()
        guard space.loop != nil else{
            mode = .safe;Programs.shared.setSuspended(true);return
        }
        let shelf=space.shelf
        restoration=Task{
            guard !Task.isCancelled else{return}
            await Programs.shared.resumeScheduled(shelf)
        }
    }
    private func cancelRestoration(){
        restoration?.cancel();restoration=nil
        for a in space.independents where a.live {
            do {try space.haltAgent(a.id)}catch{space.cancelAgent(a.run);space.issue=error.localizedDescription}
        }
        space.loop?.cancel();space.loop=nil
    }
    func stopBackground(){
        cancelRestoration()
        Programs.shared.stopAll()
    }
    func pause(){
        directPanel.close();panel.close()
        cancelNavigation()
        abandonBootstrap()
        directWhilePaused=false
        runPolicy=UUID()
        mode = .paused
        cancelRestoration()
        Programs.shared.setSuspended(true)
        for desk in all + Array(space.working.values) {desk.stop()}
    }
    func resume()throws{
        guard mode != .normal else{return}
        guard space.working.isEmpty,!all.contains(where:{$0.stopping}) else{
            throw Problem("正在停止，请等本轮收尾后再恢复。")
        }
        directWhilePaused=false
        runPolicy=UUID()
        mode = .normal
        startBackground()
        if mode != .normal {throw Problem(space.issue ?? "后台任务恢复失败")}
    }
    init(_ initial:Desk){
        space=Space(initial.storage)
        active=initial
        directDesk=Desk()
        directDesk.alternateStorage=initial.alternateStorage
        directDesk.rooms=self
        initial.rooms=self
        space.rooms=self
    }
    func replaceLibrary(_ incoming:Space,project next:Desk){
        stopBackground()
        for desk in all{desk.persistence?.cancel()}
        cancelNavigation()
        directPanel.close();panel.close()
        activation=UUID()
        parked=[]
        space=incoming;active=next;next.rooms=self
        incoming.rooms=self
        directDesk=Desk();directDesk.alternateStorage=next.alternateStorage;directDesk.rooms=self
        directDesk.bootDirect(defaultModel:next.provider)
        startBackground()
    }
    func switchSession(from old:Desk,to next:Desk){
        panel.close()
        activation=UUID()
        parked.removeAll{$0 === next}
        if old.root != nil && !old.temporary && (old.locked || old.dirty || old.stagedImage != nil || old.preview || old.hasUpdate || !old.shares.isEmpty || !old.pendingAttachments.isEmpty){
            parked.insert(old,at:0)
        }
        old.showList=false
        next.rooms=self
        next.hasUpdate=false
        active=next
    }
    func finished(_ desk:Desk){
        if desk !== active && desk !== directDesk {
            desk.hasUpdate=true
            objectWillChange.send()
        }
    }
}


// Compatibility spelling for existing views and project adapters.
typealias Rooms = AgentRuntime
