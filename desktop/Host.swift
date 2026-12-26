import SwiftUI

#if !PROBE || OWNER_PREVIEW
@main struct Ordin {
    @MainActor static func main(){
        let app=NSApplication.shared
        #if OWNER_PREVIEW
        precondition(ProcessInfo.processInfo.environment["ORDINX_TEST_STORAGE"] != nil)
        #endif
        let host=OwnerHost(rooms:Rooms(Desk()))
        app.setActivationPolicy(.regular)
        app.delegate=host
        withExtendedLifetime(host){app.run()}
    }
}
#endif

@MainActor final class OwnerHost:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let rooms:Rooms
    let monitor=MonitorLink()
    let projectLink=ProjectLink()
    private(set) var projectLoad:Task<Void,Never>?
    private var projectNotice=""
    private var status:NSStatusItem?
    #if PROBE
    var statusMenuForProbe:NSMenu?{status?.menu}
    #endif
    private let defaults:UserDefaults
    private var panels=[Panel:NSWindow]()
    private var settingsTargets=[Panel:ObjectIdentifier]()
    enum Panel:String {case connect="OrdinX · 接入直连面板",projectModel="项目模型设置",tasks="智能体 · 任务",safe="OrdinX · 安全启动",direct="和我说话",model="模型设置",access="权限与访问",directAccess="小窗权限"}
    init(rooms:Rooms,defaults:UserDefaults = .standard){
        self.rooms=rooms;self.defaults=defaults
        super.init()
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        let args=ProcessInfo.processInfo.arguments
        let safe=args.contains("--safe-mode") || args.contains("--rescue") || NSEvent.modifierFlags.contains(.shift)
            || defaults.bool(forKey:"OrdinX.unclean") || defaults.bool(forKey:"OrdinX.deferClassic")
        defaults.set(true,forKey:"OrdinX.unclean")
        if safe {defaults.set(true,forKey:"OrdinX.deferClassic")}
        // Record the attempt before booting either surface, even on a fast crash.
        defaults.synchronize()
        let paused=defaults.bool(forKey:"OrdinX.paused")
        let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status=item
        item.button?.title="OX"
        item.button?.toolTip="OrdinX · 和我说话"
        menus()
        let quiet=args.contains("--agent-only") || defaults.bool(forKey:"OrdinX.agentOnly")
        let surface:ProjectSurface = args.contains("--writing") ? .writing : args.contains("--project-window") ? .project : .classicChat
        projectLink.closed={ [weak self] notice in
            guard let self else{return}
            self.menus()
            if let notice {self.reportProject(notice)}
        }
        let restore = !safe && !paused && !quiet
        rooms.startAgent(paused ? .paused:(safe ? .safe:.normal),waitForCatalogue:restore && rooms.space.issue==nil)
        menus()
        if safe || rooms.mode != .normal {showClassic();return}
        if quiet {return}
        if surface == .project {tasks()}
        openSurface(surface)
    }
    private func loadProjects(_ last:Bool,returnToChat:Bool=true,then:@escaping @MainActor ()->Void){
        if rooms.projectsLoaded {then();return}
        projectLoad?.cancel()
        projectLoad=Task{[weak self] in
            guard let self else{return}
            do {try await self.rooms.activateProjects(openLast:last,returnToChat:returnToChat)}
            catch {
                guard !Task.isCancelled else{return}
                self.projectLoad=nil
                self.rooms.abandonBootstrap()
                self.menus()
                self.reportProject("无法核对资料库。请检查位置后重新打开项目。")
                return
            }
            guard !Task.isCancelled else{return}
            self.projectLoad=nil
            self.menus()
            then()
        }
        menus()
    }
    @objc func cancelLoad(){projectLoad?.cancel();projectLoad=nil;rooms.abandonBootstrap();menus();tasks()}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{false}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{
        if rooms.started {showClassic()}
        return false
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        guard rooms.started else{return .terminateNow}
        if rooms.inProgress {
            if !rooms.space.agents.isEmpty {tasks()}else if !rooms.space.working.isEmpty {access()}else if !rooms.directDesk.locked {showClassic()}
            let alert=NSAlert()
            alert.messageText="还有工作正在执行或保存"
            alert.informativeText="可从菜单栏 OX → 智能体任务停止对应任务，或选择「暂停全部」。正在保存的内容请等保存完成后再退出。"
            alert.runModal()
            return .terminateCancel
        }
        if rooms.hasUnsent {
            let alert=NSAlert()
            alert.messageText="还有未保存的修改、图片或未发文字"
            alert.informativeText=rooms.directDesk.draftSaveError != nil
                ? "小窗草稿保存异常。请取消退出，从菜单栏 OX → 和我说话核对并复制未保存的文字。选择「放弃并退出」会丢失未保存的内容。"
                : "已保存的小窗草稿会保留。临时聊天和保存失败的文字会丢失。"
            alert.addButton(withTitle:rooms.directDesk.draftSaveError == nil ? "返回查看":"取消退出")
            alert.addButton(withTitle:"放弃并退出")
            if alert.runModal() != .alertSecondButtonReturn {
                if rooms.directDesk.draftSaveError == nil {
                    if let other=rooms.parked.first(where:{$0.dirty || $0.stagedImage != nil || !$0.goal.isEmpty}) {
                        rooms.active.navigate{try await self.rooms.change(to:other.root,expected:other.loadedLocation)}
                    }
                    showClassic()
                }
                return .terminateCancel
            }
        }
        guard !rooms.inProgress else{return .terminateCancel}
        do{
            if !rooms.classicDeferred && !rooms.active.unreadableLibrary {try rooms.active.remember()}
            try rooms.active.clearTemp()
        }catch{rooms.active.error=error.localizedDescription;showClassic();return .terminateCancel}
        projectLoad?.cancel();rooms.cancelNavigation()
        rooms.stopBackground()
        return .terminateNow
    }
    func applicationWillTerminate(_ notification:Notification){
        projectLoad?.cancel();rooms.cancelNavigation()
        rooms.directPanel.close();rooms.panel.close()
        projectLink.disconnect()
        monitor.disconnect()
        if let status{NSStatusBar.system.removeStatusItem(status)}
        if (!rooms.classicDeferred && rooms.active.root != nil && !rooms.active.temporary) || (rooms.classicDeferred && rooms.mode == .normal && defaults.bool(forKey:"OrdinX.agentOnly")) {
            defaults.removeObject(forKey:"OrdinX.deferClassic")
        }
        defaults.removeObject(forKey:"OrdinX.unclean")
    }
    func windowWillClose(_ notification:Notification){
        guard let window=notification.object as? NSWindow,
              let panel=panels.first(where:{$0.value===window})?.key else{return}
        panels[panel]=nil
        settingsTargets[panel]=nil
    }
    private func show<V:View>(_ panel:Panel,_ width:CGFloat,_ height:CGFloat,@ViewBuilder content:()->V){
        let window:NSWindow
        if let existing=panels[panel]{window=existing}
        else{
            window=NSWindow(contentViewController:NSHostingController(rootView:content()))
            window.title=panel.rawValue
            // A minimized chat would create a second entry in the Dock.
            if panel == .direct {
                window.styleMask=[.titled,.resizable]
                window.standardWindowButton(.closeButton)?.isHidden=true
                window.standardWindowButton(.miniaturizeButton)?.isHidden=true
                window.standardWindowButton(.zoomButton)?.isHidden=true
                window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
                window.level = .floating
            }else{
                window.styleMask=[.titled,.closable,.resizable,.miniaturizable]
                if panel == .model || panel == .projectModel || panel == .directAccess {window.level = .floating}
            }
            window.isReleasedWhenClosed=false
            window.isRestorable=false
            window.isExcludedFromWindowsMenu = panel == .direct
            window.delegate=self
            window.setContentSize(NSSize(width:width,height:height))
            window.center()
            panels[panel]=window
        }
        NSApp.activate()
        if window.isMiniaturized{window.deminiaturize(nil)}
        window.makeKeyAndOrderFront(nil)
    }
    @objc func chooseDirectPanel(){
        if rooms.directPanel.focusIfConnected(rooms.directDesk){return}
        panels[.connect]?.close()
        show(.connect,430,235){
            PanelConnection(runtime:rooms){[weak self] in self?.openDirectPanel()}
        }
    }
    @objc func openDirectPanel(){
        do {try rooms.directPanel.openDirect(rooms.directDesk);panels[.connect]?.close()}
        catch {
            panels[.connect]?.close()
            show(.connect,430,235){PanelConnection(runtime:rooms,issue:"未能连接，请核对运行状态和配套渲染器。"){
                [weak self] in self?.openDirectPanel()
            }}
        }
    }
    @objc func talk(){
        if let chat=panels[.direct],chat.isVisible,!NSApp.isHidden {
            chat.orderOut(nil)
            return
        }
        show(.direct,540,590){
            DirectWindow(rooms:rooms,model:{[weak self] in self?.model()},
                         access:{[weak self] in self?.directAccess()},resume:{[weak self] in self?.resume()},
                         classic:{[weak self] last in self?.openClassic(last)})
        }
    }
    private func settingsDesk(_ panel:Panel)->Desk {
        let desk=rooms.directDesk
        if settingsTargets[panel] != desk.selfID {panels[panel]?.close()}
        settingsTargets[panel]=desk.selfID
        return desk
    }
    @objc func model(){
        let desk=settingsDesk(.model)
        show(.model,550,650){
            OwnerModel(rooms:rooms,desk:desk){[weak self] in self?.panels[.model]?.close()}
        }
    }
    @objc func access(){
        show(.access,830,630){OwnerAccess(rooms:rooms)}
    }
    private func directAccess(){
        let desk=settingsDesk(.directAccess)
        show(.directAccess,610,510){DirectAccess(rooms:rooms,desk:desk)}
    }
    func showClassic(){
        // Dock and launch share the main entry. Don't build Surface or load the index in recovery.
        if rooms.classicDeferred && !defaults.bool(forKey:"OrdinX.deferClassic"){tasks();return}
        if rooms.classicDeferred {
            show(.safe,660,360){
                VStack(spacing:18){
                    Text("Classic 暂未载入").font(.title.bold())
                    Text("为避免再次出错，尚未读取项目列表和上次的对话。")
                    HStack{
                        Button("打开 Classic，不载入项目"){[weak self] in self?.blankClassic()}
                        Button("打开上次的对话"){[weak self] in self?.restoreClassic()}
                    }
                    Button("查看任务"){[weak self] in self?.tasks()}
                    Text("需要帮助？点屏幕右上角菜单栏的 OX → 和我说话。")
                        .foregroundStyle(.secondary)
                }.padding(32).frame(minWidth:520,maxWidth:.infinity,minHeight:260,maxHeight:.infinity)
            }
            return
        }
        if projectLink.connected {projectLink.focus();return}
        if !projectNotice.isEmpty {tasks();return}
        openClassicChat()
    }
    private func openClassic(_ last:Bool){
        guard !projectLink.connected else{projectLink.focus();return}
        panels[.safe]?.close()
        loadProjects(last){[weak self] in
            guard let self else{return}
            self.rooms.active.returnToChat()
            if last && self.rooms.active.error==nil {self.defaults.removeObject(forKey:"OrdinX.deferClassic")}
            self.menus()
            self.openClassicChat()
        }
    }
    @objc func restoreClassic(){openClassic(true)}
    @objc func blankClassic(){openClassic(false)}
    private func reportProject(_ message:String){
        projectNotice=message
        panels[.tasks]?.close()
        tasks()
    }
    @objc func openProjectWindow(){openSurface(.project)}
    @objc func openWriting(){openSurface(.writing)}
    @objc func openClassicChat(){openSurface(.classicChat)}
    private func openSurface(_ surface:ProjectSurface){
        guard !projectLink.connected else{return}
        if !rooms.projectsLoaded {
            guard rooms.mode == .normal,!defaults.bool(forKey:"OrdinX.deferClassic") else{tasks();return}
            loadProjects(true){[weak self] in
                guard let self else{return}
                guard self.rooms.mode == .normal else{self.reportProject("项目或后台状态待核对，请检查任务。");return}
                self.openSurface(surface)
            }
            return
        }
        menus()
        do {
            guard rooms.active.error==nil else{reportProject("请在任务窗核对项目错误后再接入。");return}
            try projectLink.connect(rooms,surface:surface)
            if !projectNotice.isEmpty {projectNotice="";panels[.tasks]?.close()}
        }catch{reportProject("\(surface.title)不可用。请核对项目与程序文件；菜单栏仍可使用。")}
        menus()
    }
    @objc func disconnectProject(){projectLink.disconnect();menus()}
    @objc func projectModel(){
        guard rooms.projectsLoaded else{return}
        let desk=rooms.active
        if settingsTargets[.projectModel] != desk.selfID {panels[.projectModel]?.close()}
        settingsTargets[.projectModel]=desk.selfID
        show(.projectModel,550,650){
            ProjectSettings(rooms:rooms,desk:desk){[weak self] in self?.panels[.projectModel]?.close()}
        }
    }
    @objc func tasks(){
        show(.tasks,560,490){OwnerTasks(runtime:rooms,monitor:monitor,notice:projectNotice)}
    }
    @objc func toggleLaunch(){
        defaults.set(!defaults.bool(forKey:"OrdinX.agentOnly"),forKey:"OrdinX.agentOnly")
        menus()
    }
    @objc func pause(){
        defaults.set(true,forKey:"OrdinX.paused")
        projectLoad?.cancel();projectLoad=nil
        rooms.pause();menus()
    }
    @objc func resume(){
        let alert=NSAlert()
        alert.messageText="恢复运行？"
        alert.informativeText="已启用的定时程序和到期托付会恢复。已经停止的对话不会自动重发。"
        alert.addButton(withTitle:"恢复运行");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        do{try rooms.resume();defaults.removeObject(forKey:"OrdinX.paused")}
        catch{
            let failure=NSAlert(error:error)
            failure.runModal()
        }
        menus()
    }
    private func actions(statusMenu:Bool=false)->NSMenu {
        let menu=NSMenu(title:"OrdinX")
        func action(_ name:String,_ selector:Selector,_ shortcut:String=""){
            menu.addItem(withTitle:name,action:selector,keyEquivalent:shortcut).target=self
        }
        if statusMenu {action("和我说话",#selector(OwnerHost.talk))}
        action("接入直连面板…",#selector(OwnerHost.chooseDirectPanel))
        action("模型设置…",#selector(OwnerHost.model),",")
        action("权限与访问…",#selector(OwnerHost.access))
        menu.addItem(.separator())
        action("智能体任务…",#selector(OwnerHost.tasks))
        if projectLoad != nil {action("取消载入项目",#selector(OwnerHost.cancelLoad))}
        if projectLink.connected {action("断开\(projectLink.surface.title)（尚未保存的输入会丢失）",#selector(OwnerHost.disconnectProject))}
        else if rooms.started && (rooms.projectsLoaded || (rooms.mode == .normal && !defaults.bool(forKey:"OrdinX.deferClassic"))) {
            let suffix=rooms.projectsLoaded ? "…":"（载入上次对话）…"
            action(ProjectSurface.classicChat.title+suffix,#selector(OwnerHost.openClassicChat))
            if !statusMenu {action(ProjectSurface.writing.title+suffix,#selector(OwnerHost.openWriting))}
            action(ProjectSurface.project.title+suffix,#selector(OwnerHost.openProjectWindow))
        }
        if rooms.started && rooms.projectsLoaded {action("项目模型设置…",#selector(OwnerHost.projectModel))}
        action("暂停全部",#selector(OwnerHost.pause))
        if rooms.mode != .normal {action("恢复运行…",#selector(OwnerHost.resume))}
        let quiet=defaults.bool(forKey:"OrdinX.agentOnly")
        action("启动时只运行智能体",#selector(OwnerHost.toggleLaunch))
        menu.items.last?.state=quiet ? .on:.off
        if rooms.started && rooms.classicDeferred && projectLoad==nil {
            action("打开 Classic（不载入上个项目）",#selector(OwnerHost.blankClassic))
            if defaults.bool(forKey:"OrdinX.deferClassic") || rooms.mode != .normal {
                action("打开上次的 Classic 对话",#selector(OwnerHost.restoreClassic))
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:"隐藏 OrdinX",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h").target=NSApp
        menu.addItem(withTitle:"退出 OrdinX",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target=NSApp
        return menu
    }
    private func menus(){
        status?.menu=actions(statusMenu:true)
        let bar=NSMenu()
        func add(_ menu:NSMenu){bar.addItem(withTitle:menu.title,action:nil,keyEquivalent:"").submenu=menu}
        add(actions())
        let edit=NSMenu(title:"编辑")
        for (label,selector,shortcut) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),
                                         ("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(selector),keyEquivalent:shortcut)
        }
        add(edit)
        let windows=NSMenu(title:"窗口")
        windows.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        add(windows)
        NSApp.mainMenu=bar
        NSApp.windowsMenu=windows
    }
}

// Owner-only landing view. No renderer or project needs to load to show it.
private struct PanelConnection:View {
    @ObservedObject var runtime:AgentRuntime
    var issue:String?=nil
    let connect:()->Void
    var body:some View {
        PanelDestination(runtime:runtime,desk:runtime.directDesk,space:runtime.space,issue:issue,connect:connect)
            .id(runtime.directDesk.selfID)
    }
}
private struct PanelDestination:View {
    @ObservedObject var runtime:AgentRuntime
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    let issue:String?
    let connect:()->Void
    var body:some View {
        let target=desk.directTarget
        VStack(alignment:.leading,spacing:12){
            Label("未连接 · 直连面板",systemImage:"rectangle.on.rectangle").font(.headline)
            Text("接回「和我说话」的会话和最近消息，不载入项目。")
            Text(verbatim:target.recipient?.label ?? "请在 OX 设置模型").lineLimit(2)
            if target.full != nil {Text("完全权限已开 · 可操作真实 Mac").foregroundStyle(.orange)}
            if let issue {Text(issue).foregroundStyle(.red)}
            HStack {
                if runtime.mode == .paused {Text("请先在 OX 恢复运行")}
                else if desk.provider.modelID.isEmpty {Text("请先在 OX 设置模型")}
                Spacer()
                Button("接入当前直连会话"){
                    if runtime.directDesk===desk && desk.directTarget==target {connect()}
                }.buttonStyle(.borderedProminent)
                    .disabled(runtime.mode == .paused || desk.provider.modelID.isEmpty || target.recipient==nil)
            }
        }.padding(22).frame(minWidth:410,minHeight:210)
    }
}
