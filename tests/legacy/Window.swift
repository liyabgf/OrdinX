import SwiftUI
import UniformTypeIdentifiers
private struct AgentNavigationLabel:View {
    @ObservedObject var space:Space
    var body:some View {
        if let problem=space.agentProblem {
            Label("自主空间待核对",systemImage:"exclamationmark.triangle").help(problem)
        }else{Label("自主空间",systemImage:"externaldrive")}
    }
}
struct NavigationSidebar:View{
    @EnvironmentObject var d:Desk
    @Binding var expanded:Bool
    @ViewState private var titleEditing:WorkspaceShortcut?
    @ViewState private var editedTitle=""
    @ViewState private var shortcutError:String?
    @ViewState private var showAutonomy=false
    var body:some View{
        VStack(alignment:.leading,spacing:8){
            HStack{
                if expanded {Text("OrdinX").font(.title3.bold())}
                Spacer()
                Button{expanded.toggle()}label:{Image(systemName:expanded ? "sidebar.left":"sidebar.right")}
                    .buttonStyle(.plain).help(expanded ? "收起导航":"展开导航")
            }.padding(.bottom,8)
            if expanded{
                ScrollView{
                VStack(alignment:.leading,spacing:10){
                Button{d.returnToChat()}label:{Label("对话",systemImage:"bubble.left")}
                Button{d.navigate{try await d.blank(false)}}label:{Label("新对话",systemImage:"square.and.pencil")}.disabled(d.busy)
                Button{d.showList.toggle()}label:{Label("最近对话",systemImage:"clock.arrow.circlepath")}
                    .popover(isPresented:$d.showList){RecentList()}.disabled(d.busy)
                if d.browsing != nil && d.pane == .talk {Button("取消读取"){d.cancelBrowse()}}
                if let rooms=d.rooms,rooms.navigation != nil {
                    Button("取消切换"){rooms.cancelNavigation()}
                }
                if let rooms=d.rooms,!rooms.parked.isEmpty{
                    Divider()
                    Text("正在进行").font(.caption).foregroundStyle(.secondary)
                    ForEach(rooms.parked,id:\.selfID){item in
                        Button{d.navigate{try await rooms.change(to:item.root,expected:item.loadedLocation)}}label:{
                            Label(item.heading,systemImage:item.locked ? "hourglass":"bubble.left")
                                .lineLimit(1)
                        }.help(item.heading)
                    }
                }
                Divider()
                Menu{
                    Button("打开已有项目"){d.choose(create:false)}
                    Button("新建空项目"){d.newProject()}
                    Button("导入材料文件夹"){d.choose(create:true)}
                }label:{Label(d.root.map{$0.lastPathComponent} ?? "项目",systemImage:"folder")}
                if d.root != nil && (!d.files.isEmpty || d.versions.contains(where:{ $0.hasChanges || $0.state=="edited" || $0.state=="stopped" || $0.state=="restored"})){
                    Button{let show=d.pane == .talk || d.workspace != nil;d.returnToChat();if show{d.pane = .split}}label:{Label(d.pane == .talk ? "文件与产物":"回到对话",systemImage:"sidebar.right")}
                }
                Divider()
                HStack{
                    Button{d.personalSpaceOpen.toggle();d.rightSidebar=false}
                        label:{Label("个人空间",systemImage:"square.grid.2x2")}.keyboardShortcut("b",modifiers:[.command,.shift])
                    Menu{
                        Button("全界面打开"){d.personalSpaceOpen=true;d.rightSidebar=false}
                        Button("在右侧边栏打开"){d.returnToChat();d.rightSidebar=true}
                    }label:{Image(systemName:"ellipsis").frame(width:24,height:24)}.menuStyle(.borderlessButton)
                }
                Button{showAutonomy=true}label:{AgentNavigationLabel(space:d.space)}
                Button{d.pending=nil;d.sheet="peers"}label:{Label("连接",systemImage:"point.3.connected.trianglepath.dotted")}.disabled(d.root==nil)
                if !d.temporary && (!d.currentWorkspaces.isEmpty || d.hasPages){
                    Divider()
                    HStack {
                        Text("工作空间").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if d.hasPages {
                            Menu {
                                ForEach(d.availablePages){entry in
                                    Button(entry.title+" · v"+String(entry.version)){
                                        d.attempt{try d.pinWorkspace(entry.source,name:entry.title)}
                                    }
                                }
                            } label:{Image(systemName:"plus")}.menuStyle(.borderlessButton).fixedSize().help("添加工作空间入口")
                        }
                    }
                    ForEach(d.currentWorkspaces){workspace in
                        HStack(spacing:2){
                            Button{d.attempt{try d.openWorkspace(workspace)}}label:{
                                Label(workspace.title,systemImage:"rectangle.on.rectangle").lineLimit(1)
                            }.help(workspace.file)
                            Menu{
                                Button("重命名"){editedTitle=workspace.title;titleEditing=workspace}
                                Button("在右侧边栏打开"){d.attempt{try d.openWorkspace(workspace,side:true)}}
                                Button("从左侧移除"){d.attempt{try d.removeWorkspace(workspace)}}
                            }label:{Image(systemName:"ellipsis").frame(width:20,height:22)}.menuStyle(.borderlessButton)
                        }
                    }
                }
                }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Spacer()
            }else{Spacer()}
        }.padding(expanded ? 14:8).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).buttonStyle(.plain)
            .sheet(isPresented:$showAutonomy){
                AgentPanel(desk:d,space:d.space)
            }
            .sheet(item:$titleEditing){entry in
                VStack(alignment:.leading,spacing:14){
                    Text("重命名空间").font(.title3.bold())
                    TextField("名称",text:$editedTitle).textFieldStyle(.roundedBorder)
                    if let shortcutError{Text(shortcutError).foregroundStyle(.red)}
                    HStack{Button("取消"){titleEditing=nil}.keyboardShortcut(.cancelAction);Spacer();Button("保存"){
                        do{try d.renameWorkspace(entry,title:editedTitle);titleEditing=nil}
                        catch{shortcutError=error.localizedDescription}
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)}
                }.padding(22).frame(width:360)
            }
    }
}
private struct WorkspacePage:View {
    @EnvironmentObject var d:Desk
    let entry:WorkspaceShortcut
    let version:Version
    var url:URL {version.files.appendingPathComponent(entry.file,isDirectory:false)}
    @StateObject private var page=PageChoice()
    @ViewState private var html:String?
    @ViewState private var failure:String?
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:10){
                Button{d.returnToChat()}label:{Label("返回对话",systemImage:"chevron.left")}
                Text(entry.title).font(.headline).lineLimit(1)
                Spacer()
                Button(d.workspaceOnRight ? "全界面":"右侧打开"){d.workspaceOnRight.toggle()}
            }.buttonStyle(.plain).padding(12)
            Divider()
            if let problem=failure ?? page.failure {
                Text(problem).padding()
            }else if let html {
                Presentation(html:html,choice:page)
            }else{ProgressView().frame(maxHeight:.infinity)}
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .task(id:url){
            do {
                let item=version,name=entry.file,binding=d.binding
                let content=try await ProjectIO.run(ProjectIO.browsing){job in
                    if let binding {return try binding.checked(job){try item.workspacePage(name)}}
                    return try item.workspacePage(name)
                }
                try Task.checkCancellation()
                html=content
            }catch{if !Task.isCancelled{failure=error.localizedDescription}}
        }
    }
}
struct ModelPicker:View{
    @EnvironmentObject var d:Desk
    var body:some View{
        Menu{
            if !d.provider.modelID.isEmpty {Text(d.provider.modelID)}
            ForEach(d.space.profiles){profile in
                Button(profile.title){
                    d.attempt{try d.selectModel(profile)}
                }
            }
            Divider()
            Button("模型设置…"){d.sheet="model"}
        }label:{
            Label(d.provider.modelID.isEmpty ? "配置模型":d.provider.modelID,systemImage:"cpu")
        }.lineLimit(1).frame(maxWidth:150).disabled(d.locked).help("切换已保存的模型，或打开模型设置")
    }
}
struct Surface:View {
    @EnvironmentObject var d:Desk
    @ViewState var dropping=false
    @AppStorage("OrdinX.navigation.expanded") var leftNavigation=true
    var body:some View {
        HSplitView{
            NavigationSidebar(expanded:$leftNavigation)
                .frame(minWidth:leftNavigation ? 160:collapsedNavigationWidth,
                       idealWidth:leftNavigation ? expandedNavigationWidth:collapsedNavigationWidth,
                       maxWidth:leftNavigation ? 420:collapsedNavigationWidth)
            GeometryReader{area in
                ZStack{
                    Conversation(composerPreferredWidth:area.size.width/2)
                        .opacity(d.personalSpaceOpen ? 0:1)
                        .disabled(d.personalSpaceOpen)
                        .accessibilityHidden(d.personalSpaceOpen)
                    if d.personalSpaceOpen {PersonalSpacePanel()}
                }
            }.frame(minWidth:620,idealWidth:970)
        }.frame(minWidth:960,minHeight:600)
        .background(LinearGradient(colors:[.white,Color(red:0.94,green:0.95,blue:0.96),Color(red:0.86,green:0.89,blue:0.92)],startPoint:.topLeading,endPoint:.bottomTrailing))
        .foregroundStyle(ink).tint(ink).preferredColorScheme(.light)
        .sheet(item:Binding(get:{d.scopePrompt},set:{if $0==nil,let p=d.scopePrompt {d.resolveScope(p)}})){p in
            ScopeCard(desk:d,prompt:p).id(p.id)
        }
        .sheet(item:$d.accessEditor){access in
            AccessEditor(space:d.space,draft:access,items:(try? d.shelf.heads()) ?? [],requestReason:d.accessContext)
        }
        .sheet(item:$d.serviceOffer){offer in ServiceSetup(suggestion:offer,space:d.space)}
        .sheet(item:$d.offer){offer in JobForm(offer:offer).environmentObject(d)}
        .confirmationDialog("有同名文件，要怎样保留？",isPresented:Binding(get:{d.collision != nil},set:{if !$0 {DispatchQueue.main.async{d.collision=nil}}}),titleVisibility:.visible,presenting:d.collision){url in
            Button("更新为新版，保留旧版"){d.resolveCollision(url,replace:true)}
            Button("两份都留"){d.resolveCollision(url,replace:false)}
            Button("取消",role:.cancel){d.collision=nil}
        }
        .sheet(item:$d.saving){entry in
            KeepForm(value:entry,commit:{item,previous in
                let final=try previous.map{try d.shelf.newVersion(item,of:$0)} ?? item
                let saved=try d.shelf.save(final)
                if let previous{Programs.shared.stop(previous)}
                d.shares.removeAll{$0.id==saved.id}
            },targets:d.saveTargets)
        }
        .sheet(item:$d.reviewing){v in CandidateReader(version:v).environmentObject(d)}
        .sheet(isPresented:Binding(get:{!d.sheet.isEmpty},set:{if !$0{d.sheet=""}})){
            if d.sheet=="model"{ModelForm(value:d.provider)}else{Connections(proposal:d.pending ?? [:])}
        }
        .sheet(isPresented:Binding(get:{!d.importSummary.isEmpty},set:{if !$0{d.importSummary=[]}})){
            VStack(alignment:.leading,spacing:12){
                Text("副本已导入").font(.headline)
                Text("以下 "+String(d.importSummary.count)+" 项未复制，原文件夹保持不变。")
                ScrollView{
                    Text(d.importSummary.joined(separator:"\n")).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:220)
                HStack{Spacer();Button("打开项目"){d.importSummary=[]}.keyboardShortcut(.defaultAction)}
            }.padding(22).frame(width:460)
        }
        .alert("OrdinX",isPresented:Binding(get:{d.error != nil},set:{_ in d.error=nil})){
            Button("知道了"){d.error=nil}
        }message:{Text(d.error ?? "")}
        .overlay{if dropping{RoundedRectangle(cornerRadius:12).stroke(ink,lineWidth:4).allowsHitTesting(false)}}
        .onDrop(of:[UTType.fileURL],isTargeted:$dropping){items in
            guard items.count==1,let item=items.first else{d.error="请每次拖入一个文件";return false}
            let project=d.root,target=d.editTarget
            item.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier){data,_ in
                guard let data,let url=URL(dataRepresentation:data,relativeTo:nil) else{return}
                DispatchQueue.main.async{
                    guard d.root==project,d.editTarget==target else{return}
                    if project==nil && url.hasDirectoryPath{d.newProject(source:url)}
                    else{d.attach(url)}
                }
            }
            return true
        }
    }
}
struct ReplyActions:View{
    @EnvironmentObject var d:Desk
    let line:Line
    var body:some View{
        HStack(spacing:14){
            CopyTextButton(text:line.body)
            Button{d.retain(line.body)}label:{Label("存为文件",systemImage:"doc.badge.plus")}.disabled(d.locked || d.dirty)
            if !d.temporary {
                Button{d.recordLine(line,kind:.text)}label:{Label("收藏",systemImage:"bookmark")}
                Button{d.recordLine(line,kind:.decision)}label:{Label("记作决定",systemImage:"pin")}
            }
        }.buttonStyle(.plain).font(.caption)
    }
}
struct Transcript:View {
    @EnvironmentObject var d:Desk
    let line:Line
    var body:some View{
        if line.who=="我" {
            ClassicBubble(text:line.body){
                if let ref=line.citation{
                    Button{d.inspecting=ref}label:{Label(ref.caption,systemImage:"quote.opening").lineLimit(1)}
                    Text(ref.text).lineLimit(2).font(.callout).foregroundStyle(.secondary)
                }
                if let data=line.imageData,let photo=NSImage(data:data){
                    Image(nsImage:photo).resizable().scaledToFit().frame(maxHeight:150)
                }
            }
                .contextMenu{
                    Button("放回输入框"){d.goal=line.body}.disabled(!d.goal.isEmpty || d.locked)
                    if !d.temporary {
                        Button("记作我的决定"){d.recordLine(line,kind:.decision)}
                        Button("收藏文字"){d.recordLine(line,kind:.text)}
                    }
                }
        }else if !line.steps.isEmpty {
            let issues=line.steps.filter{$0.unsuccessful}.count
            let count=line.steps.filter{$0.who=="操作"}.count
            let status=issues>0 ? " · "+String(issues)+" 项失败或中断":""
            DisclosureGroup("操作记录 · "+String(count)+" 次"+status){
                ForEach(line.steps){step in
                    VStack(alignment:.leading,spacing:6){
                        Text(step.body).fontWeight(.medium)
                        if let detail=step.detail{Text(detail)}
                        if let output=step.output {OutputReader(output:output).id(output)}
                    }.font(.system(.caption,design:.monospaced)).textSelection(.enabled).padding(6).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.foregroundStyle(issues>0 ? Color.orange:Color.secondary).font(.callout)
        }else{
            VStack(alignment:.leading,spacing:9){
                HStack{Mark(size:25);Text(line.who).fontWeight(.semibold)}
                SelectableText(line.body,font:.systemFont(ofSize:15),lineSpacing:4)
                if line.accessReason != nil && !d.temporary{
                    if d.matchesRequest(line){
                        HStack{
                            Button("审阅权限"){d.showAccess(line)}.buttonStyle(.borderedProminent)
                            Text("更改从下一轮生效").foregroundStyle(.secondary).font(.caption)
                        }
                    }else{
                        Text(line.accessTarget.map{"请切回发起申请的账户 · "+$0.label} ?? "无法确认申请账户，请从输入框核对当前模型权限。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if line.who=="停止" && line.body.contains("HTTP"){
                    Button("检查模型配置"){d.sheet="model"}.disabled(d.locked)
                }
                if let result=line.result {
                    if !d.temporary {
                        let pages=result.pages
                        ForEach(pages.prefix(5),id:\.self){name in
                            HStack {
                                Button{d.attempt{try d.openInteractiveCandidate(result,name)}}label:{
                                    Label("打开工作空间 · "+name,systemImage:"rectangle.expand.vertical").lineLimit(1)
                                }
                                Menu("更多"){
                                    Button("在右侧打开"){d.attempt{try d.openInteractiveCandidate(result,name,side:true)}}
                                    Button("固定到左侧"){d.attempt{try d.pinWorkspace(result,name:name)}}
                                    Button("另存到个人空间"){d.keepCandidate(result,name:name)}
                                }.fixedSize()
                            }
                        }
                        if pages.count>5 {
                            Menu("其他页面 · \(pages.count-5)"){
                                ForEach(pages.dropFirst(5),id:\.self){name in
                                    Menu(name){
                                        Button("打开工作空间"){d.attempt{try d.openInteractiveCandidate(result,name)}}
                                        Button("在右侧打开"){d.attempt{try d.openInteractiveCandidate(result,name,side:true)}}
                                        Button("固定到左侧"){d.attempt{try d.pinWorkspace(result,name:name)}}
                                        Button("另存到个人空间"){d.keepCandidate(result,name:name)}
                                    }
                                }
                            }.fixedSize()
                        }
                        let documents=result.documents
                        if !documents.isEmpty{
                            Menu("保存到个人空间"){
                                ForEach(documents,id:\.self){name in Button(name){d.keepCandidate(result,name:name)}}
                            }.fixedSize()
                        }
                    }
                    HStack{
                        Button("查看依据与取用"){d.reviewing=result}
                        if !d.dirty && !d.locked {
                            Button("打开候选"){d.browse(result.id,reveal:true)}
                        }
                    }
                }
                if let ref=line.citation {Button("查看取用原句"){d.inspecting=ref}}
                if let service=line.external,!d.temporary{
                    Button("核对接口"){d.serviceOffer=service}
                }
                if let offer=line.suggestion {
                    if d.space.state.confirmed?.contains(offer.id)==true {Text("已确认过，可在个人空间查看记录").font(.caption)}
                    else{Button("查看与确认"){d.offer=offer}}
                }
                if let proposal=line.proposal{Button("查看接入建议"){d.pending=proposal;d.sheet="peers"}}
            }
        }
    }
}
private struct AccessControlButton:View {
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    var body:some View {
        let notice=desk.pendingAccess
        let title=notice == nil ? "当前模型的访问范围":"有权限申请，点击查看原因"
        Button{desk.showAccess()}label:{
            Image(systemName:space.grant(desk.provider)==nil ? "lock":"lock.open")
                .frame(width:22,height:22)
                .overlay(alignment:.topTrailing){
                    if notice != nil{Circle().fill(amber).frame(width:8,height:8)}
                }
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}
struct Conversation:View{
    var composerPreferredWidth:CGFloat=580
    @FocusState private var composing:Bool
    @ViewState private var dropping=false
    @ViewState private var conversationWidth:CGFloat=0
    @EnvironmentObject var d:Desk
    var body:some View{
        let target=d.projectTarget
        let stale=d.needsProjectConfirmation(target)
        VStack(spacing:0){
            ProgressLine()
            HSplitView{
                TranscriptScroll(stream:d.stream)
                    .frame(width:d.workspaceFull ? conversationWidth:nil)
                    .frame(minWidth:d.workspaceFull ? 0:300,idealWidth:d.workspaceFull ? 0:620,maxWidth:d.workspaceFull ? 0:.infinity)
                    .clipped().allowsHitTesting(!d.workspaceFull).accessibilityHidden(d.workspaceFull)
                if let entry=d.workspace,let version=d.versions.first(where:{$0.id==entry.version}){
                    let url=version.files.appendingPathComponent(entry.file,isDirectory:false)
                    WorkspacePage(entry:entry,version:version).id(url).frame(minWidth:280,idealWidth:500)
                }else if d.rightSidebar {
                    PersonalSpacePanel(compact:true).frame(minWidth:340,idealWidth:460)
                }else if d.root != nil && d.pane == .split{
                    Work().frame(minWidth:400,idealWidth:560)
                }
            }
            if d.workspaceFull,let line=d.messages.last,line.who=="OrdinX" || line.who=="停止"{
                Button{d.workspaceOnRight=true}label:{
                    Label(line.body,systemImage:"bubble.left").lineLimit(1)
                }.buttonStyle(.plain).padding(.horizontal,12)
            }
            if d.workspace==nil,let v=d.candidate,d.pane == .talk && !d.pendingDraft && d.suggestedCopy==nil{
                Button("查看候选 v\(v.id)"){d.openResult(v)}.disabled(d.locked)
            }
            if d.workspace==nil && d.pendingDraft && d.pane == .talk {
                Button("查看草稿"){d.rightSidebar=false;d.pane = .split}.buttonStyle(.borderedProminent)
            }
            if !d.waiting.isEmpty{Text("待送达 · \(d.waiting.count) 条补充").font(.caption)}
            VStack(spacing:10){
                ConversationSource()
                MaterialStrip()
                TextField(d.pendingDraft ? "告诉我下一步怎么改…":(d.engine==nil ? "继续追问，或告诉我想改哪里…":"补充一句…"),text:Binding(get:{d.goal},set:d.editProjectText),axis:.vertical).lineLimit(2...7).textFieldStyle(.plain)
                    .focused($composing)
                    .background(ComposerReturn(active:composing,send:{if !stale {d.send(at:target)}},paste:{d.pasteImage()}))
                    .help("回车发送，Shift + 回车换行")
                HStack{
                    Button{let stamp=d.editTarget,panel=NSOpenPanel();if panel.runModal() == .OK,let url=panel.url,d.editTarget==stamp{d.attach(url)}}label:{Image(systemName:"paperclip")}.buttonStyle(.plain).disabled(d.locked).help("添加附件").accessibilityLabel("添加附件").keyboardShortcut("a",modifiers:[.command,.shift])
                    Spacer()
                    WebControl(net:d.online,busy:d.locked,temporary:d.temporary)
                    if !d.temporary {ComputerControl().labelStyle(.iconOnly)}
                    ModelPicker()
                    if !d.temporary && !d.provider.modelID.isEmpty{
                        AccessControlButton(desk:d,space:d.space)
                    }
                    if let run=target.identity.run{Button("停止并接手",role:.destructive){d.attempt{try d.rooms?.stopRun(run)}}}
                    if stale {
                        Button(target.identity.run==nil ? "确认发送目标":"确认补充目标"){
                            d.typingTarget=target;d.objectWillChange.send()
                        }
                    }else{
                        Button(d.pendingDraft ? "从草稿继续" : (d.engine==nil ? "发送":"补充")){d.send(at:target)}.buttonStyle(.borderedProminent).keyboardShortcut(.return,modifiers:.command).disabled(d.busy || d.preparingImage || d.goal.isEmpty || d.stopping)
                    }
                }
            }.padding(12).silver(18).padding(12)
                .frame(maxWidth:conversationWidth>0 ? min(max(460,composerPreferredWidth),conversationWidth):composerPreferredWidth)
                .frame(maxWidth:.infinity,alignment:.center)
            .onDrop(of:[UTType.fileURL],isTargeted:$dropping){items in
                guard items.count==1,let item=items.first else{return false}
                let stamp=d.editTarget
                item.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier){data,_ in
                    guard let data,let url=URL(dataRepresentation:data,relativeTo:nil) else{return}
                    DispatchQueue.main.async{if stamp==d.editTarget {d.attach(url)}}
                }
                return true
            }
            .onChange(of:d.editorRevision){_,_ in d.scheduleRemember()}
            .onChange(of:d.goal){_,_ in d.scheduleRemember()}
            .onChange(of:d.selection){_,_ in d.scheduleRemember()}
            .onChange(of:d.pane){_,_ in d.scheduleRemember()}
            .sheet(item:$d.inspecting){item in
                VStack(alignment:.leading,spacing:14){
                    Text(item.caption).font(.headline)
                    ScrollView{Text(item.text).textSelection(.enabled).lineSpacing(6)}
                    HStack{
                        Button("关闭"){d.inspecting=nil}.keyboardShortcut(.cancelAction)
                        Spacer()
                        if item.kind==nil {
                            Button("回到原句"){d.inspecting=nil;d.showSource(item)}.disabled(d.locked || d.dirty)
                        }else{Text(item.kind ?? "").foregroundStyle(.secondary)}
                    }
                }.padding(24).frame(width:490,height:340)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .onGeometryChange(for:CGFloat.self,of:{$0.size.width},action:{conversationWidth=$0})
    }
}

// Multiline fields consume Return before SwiftUI onSubmit. Only intercept it
// in the focused composer and leave active input-method composition to AppKit.
private struct ComposerReturn:NSViewRepresentable {
    let active:Bool
    let send:()->Void
    let paste:()->Void
    func makeNSView(context:Context)->NSView{Monitor()}
    func updateNSView(_ view:NSView,context:Context){
        (view as? Monitor)?.send=active ? send:nil
        (view as? Monitor)?.paste=active ? paste:nil
    }
    static func dismantleNSView(_ view:NSView,coordinator:()){
        (view as? Monitor)?.send=nil
        (view as? Monitor)?.paste=nil
    }
    final class Monitor:NSView{
        private var token:Any?
        var paste:(()->Void)?
        var send:(()->Void)? {
            didSet{
                if send==nil,let token{
                    NSEvent.removeMonitor(token)
                    self.token=nil
                }else if send != nil && token==nil{
                    token=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
                        guard let self,let send=self.send,let window=self.window,
                              event.window===window,
                              let editor=window.firstResponder as? NSTextView,editor.isFieldEditor,
                              !editor.hasMarkedText() else{return event}
                        let flags=event.modifierFlags.intersection([.shift,.command,.option,.control])
                        if event.keyCode==9 && flags == .command,let paste=self.paste,
                           NSImage(pasteboard:NSPasteboard.general) != nil {
                            paste();return nil
                        }
                        guard event.keyCode==36 || event.keyCode==76 else{return event}
                        if flags == .shift {editor.insertNewlineIgnoringFieldEditor(nil);return nil}
                        guard flags.isEmpty else{return event}
                        if !event.isARepeat {send()}
                        return nil
                    }
                }
            }
        }
    }
}

struct MaterialStrip:View{
    @EnvironmentObject var d:Desk
    var body:some View{
        if !d.shares.isEmpty{
            ScrollView(.horizontal,showsIndicators:false){
                HStack{
                    Text("本轮可读").font(.caption)
                    ForEach(d.shares){share in
                        HStack{
                            Text(share.item.label).font(.caption).lineLimit(1)
                            Button{d.shares.removeAll{$0.id==share.id}}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.plain).help("移除")
                        }.padding(6).background(mist,in:Capsule())
                    }
                }
            }.fixedSize(horizontal:false,vertical:true)
        }
        if let ref=d.citation{
            HStack{
                Button{d.inspecting=ref}label:{
                    Label((ref.kind.map{$0+" · "} ?? "")+ref.name+" · "+ref.text,systemImage:"quote.opening").lineLimit(1)
                }.buttonStyle(.plain)
                Spacer()
                Button("移除"){d.citation=nil;d.scheduleRemember()}
            }.padding(8).background(mist,in:RoundedRectangle(cornerRadius:9))
        }
        if d.preparingImage {
            HStack {
                Text("正在准备图片…").font(.callout)
                Spacer()
                Button("取消读取"){d.cancelBrowse()}
            }
        }
        if let data=d.stagedImage,let image=NSImage(data:data){
            HStack{
                Text("附件").font(.caption).foregroundStyle(.secondary)
                Image(nsImage:image).resizable().scaledToFit().frame(width:80,height:62)
                Text(d.stagedName+" · 随消息发送").lineLimit(2)
                Spacer()
                Button("移除"){d.stagedImage=nil}
            }
        }
        if !d.pendingAttachments.isEmpty{
            ScrollView(.horizontal,showsIndicators:false){
                HStack{
                    Text("附件").font(.caption).foregroundStyle(.secondary)
                    ForEach(d.pendingAttachments,id:\.self){name in
                        Label(name,systemImage:"doc").font(.caption).lineLimit(1)
                            .padding(6).background(mist,in:Capsule())
                    }
                }
            }.fixedSize(horizontal:false,vertical:true)
        }
    }
}
struct RecentList:View{
    @EnvironmentObject var d:Desk
    @ViewState var query=""
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            Text("最近对话").font(.title3.bold())
            if !d.unsent.isEmpty {
                Button("继续未发出的新对话"){d.showList=false;d.navigate{try await d.blank(false)}}
            }
            TextField("搜索对话或文件名",text:$query)
            ScrollView{
                ForEach(d.recent.filter{query.isEmpty || ($0.title+$0.file).localizedCaseInsensitiveContains(query)}){p in
                    Button{d.showList=false;d.navigate{try await d.visit(URL(fileURLWithPath:p.path,isDirectory:true))}}label:{
                        VStack(alignment:.leading){
                            Text(p.title).lineLimit(1)
                            Text(p.input.isEmpty ? p.file:"还有未发出的文字").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(8)
                    }.buttonStyle(.plain)
                }
            }
        }.padding(18).frame(width:320,height:340)
    }
}

struct RoomWindow:View{
    @ObservedObject var rooms:Rooms
    var body:some View{
        Surface().environmentObject(rooms.active).id(ObjectIdentifier(rooms.active))
    }
}
struct OtherWork:View{
    @ObservedObject var item:Desk
    let open:()->Void
    var body:some View{
        Button(action:open){
            HStack(spacing:6){
                if item.locked{ProgressView().controlSize(.small)}
                else{Circle().fill(item.hasUpdate ? amber:Color.secondary).frame(width:6,height:6)}
                Text(item.heading).lineLimit(1)
                Text(item.locked ? item.phase:(item.hasUpdate ? "有新结果":(item.dirty ? "手稿":"继续"))).foregroundStyle(.secondary).lineLimit(1)
            }.font(.caption).padding(.horizontal,10).padding(.vertical,6).background(mist,in:Capsule())
        }.buttonStyle(.plain)
    }
}
