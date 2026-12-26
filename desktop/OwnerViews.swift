import SwiftUI

struct OwnerModel:View {
    @ObservedObject var rooms:Rooms
    @ObservedObject var desk:Desk
    let close:()->Void
    var body:some View {
        if rooms.directDesk === desk {
            ScrollView{
                Text("模型设置 · "+desk.heading).font(.headline).padding(.top)
                ModelForm(value:desk.provider,onClose:close)
                    .environmentObject(desk)
            }.frame(minWidth:535,minHeight:420)
        }else{Text("资料库已切换，请重新打开模型设置。").padding()}
    }
}

struct OwnerAccess:View {
    @ObservedObject var rooms:Rooms
    var body:some View {
        AccessHome(desk:rooms.active,space:rooms.space)
            .environmentObject(rooms.active).id(rooms.active.selfID)
    }
}

struct DirectAccess:View {
    @ObservedObject var rooms:Rooms
    @ObservedObject var desk:Desk
    var body:some View {
        if rooms.directDesk===desk {
            DirectAccessHome(desk:desk,space:rooms.space).environmentObject(desk)
        }else{Text("资料库已切换，请重新打开小窗权限。")}
    }
}
private struct DirectAccessHome:View {
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    @ViewState private var agent=false
    @ViewState private var editing:Access?
    @ViewState private var error=""
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14){
                Text("小窗权限").font(.title2.bold())
                Text("全局模式 · 独立于项目。")
                FullAccessSwitch(desk:desk)
                ComputerControl()
                Divider()
                Button("自主空间…"){agent=true}
                Button("为当前小窗账户选择资料…"){
                    do {
                        let recipient=try Recipient(desk.provider)
                        guard !recipient.name.isEmpty else{throw Problem("请先设置模型。")}
                        editing=space.grant(desk.provider,direct:true) ?? Access(recipient:recipient,directOnly:true)
                    }catch{self.error=error.localizedDescription}
                }
                ForEach(space.state.grants.filter{$0.forDirect}){grant in
                    HStack {
                        Text(grant.recipient.label)
                        Spacer()
                        Button("调整"){editing=grant}
                        Button("撤销"){
                            do {try space.authorize(Access(recipient:grant.recipient,directOnly:true))}
                            catch{self.error=error.localizedDescription}
                        }
                    }
                }
                if !error.isEmpty {Text(error).foregroundStyle(.red)}
                if let e=desk.error,e.contains("Mac 命令"){Text(e).foregroundStyle(.red)}
            }.padding(24).frame(maxWidth:.infinity,alignment:.leading)
        }.frame(minWidth:470,minHeight:360)
        .sheet(isPresented:$agent){AgentPanel(desk:desk,space:space)}
        .sheet(item:$editing){grant in AccessEditor(space:space,draft:grant,items:(try? space.shelf.heads()) ?? [])}
    }
}
private struct AccessHome:View {
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    @ViewState private var agent=false
    @ViewState private var details=false
    @ViewState private var entries=[Kept]()
    @ViewState private var problem:String?
    private func refresh(){
        do{entries=try space.shelf.heads();problem=nil}catch{problem=error.localizedDescription}
    }
    var body:some View {
        Group{
            if !details {
                VStack(alignment:.leading,spacing:20){
                    Text("权限与访问").font(.title.bold())
                    VStack(spacing:16){
                        FullAccessSwitch(desk:desk)
                        ComputerControl()
                        Divider()
                        Button("自主空间…"){agent=true}
                        Button{refresh();details=true}label:{
                            HStack{Text("已授予的权限");Spacer();Image(systemName:"chevron.right").foregroundStyle(.secondary)}
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.font(.title3).padding(20).silver()
                    if let error=desk.error,error.contains("Mac 命令"){Text(error).foregroundStyle(.red)}
                }.frame(maxWidth:430).padding(28)
            }else{
                VStack(alignment:.leading,spacing:0){
                    HStack{
                        Button{details=false}label:{Label("返回",systemImage:"chevron.left")}
                        Text("已授予的权限").font(.title2.bold())
                        Spacer()
                        Button("自主空间…"){agent=true}
                    }.padding([.top,.horizontal],20)
                    Text("Classic · "+((try? Recipient(desk.provider).label) ?? "请设置模型")+"　账户长期授权由同一资料库内的项目共享。")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal,20).padding(.vertical,10)
                    if let problem {Text(problem).foregroundStyle(.red)}
                    Divider()
                    PersonalPanel(space:space,entries:entries,refresh:refresh,permissionsFirst:true)
                }
            }
        }.frame(minWidth:740,maxWidth:.infinity,minHeight:460,maxHeight:.infinity).preferredColorScheme(.light)
        .sheet(isPresented:$agent){AgentPanel(desk:desk,space:space)}
    }
}

struct DirectWindow:View {
    @ObservedObject var rooms:Rooms
    let model:()->Void
    let access:()->Void
    let resume:()->Void
    var classic:((Bool)->Void)?=nil
    var body:some View {
        let desk=rooms.directDesk
        VStack(spacing:0){
            HStack{
                Label("全局模式",systemImage:"bubble.left.fill").font(.headline)
                Spacer()
                Button("模型设置",action:model).help("设置智能体的模型")
                Button("小窗权限",action:access)
            }.padding(14)
            if rooms.classicDeferred {
                VStack(alignment:.leading,spacing:8){
                    Label("Classic 尚未载入 · 可以先在这里说话",systemImage:"lifepreserver").font(.headline)
                    if let classic {
                        HStack{
                            Button("打开 Classic，不载入项目"){classic(false)}
                            Button("打开上次的对话"){classic(true)}
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(Color.accentColor.opacity(0.08))
            }
            if rooms.mode != .normal {
                HStack{
                    if rooms.mode == .paused {
                        if rooms.directWhilePaused {Text("仅小窗可对话，后台仍暂停")}
                        else {
                            Text("全部已暂停")
                            Button("仅启用小窗"){rooms.allowDirectOnly()}
                        }
                    }else{Text("安全启动 · 后台仍暂停")}
                    Spacer()
                    Button("恢复全部…",action:resume)
                }.font(.callout).padding(12).background(Color.orange.opacity(0.12))
            }
            Divider()
            DirectConversation(rooms:rooms,desk:desk,space:rooms.space,access:access).id(desk.selfID)
        }.frame(minWidth:475,minHeight:435)
    }
}
private struct DirectConversation:View {
    @ObservedObject var rooms:Rooms
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    let access:()->Void
    @ViewState private var recovery=false
    private func attempt(_ operation:()throws->Void){
        do{try operation()}catch{desk.direct.issue=error.localizedDescription}
    }
    var body:some View {
        let target=desk.directTarget
        VStack(alignment:.leading,spacing:10){
            HStack{
                Text(desk.provider.modelID.isEmpty ? "请先设置模型":((try? Recipient(desk.provider).label) ?? "请检查模型设置")).lineLimit(1)
                Spacer()
                if desk.computerEnabled {Button("完全权限已开",action:access).foregroundStyle(.orange)}
                if desk.locked {ProgressView().controlSize(.small)}
                Text(desk.locked ? (desk.busy ? "保存中":desk.phase):"").lineLimit(1).layoutPriority(1)
                if let run=target.run {
                    Button("停止",role:.destructive){attempt{try desk.stopDirect(target)}}
                        .disabled(desk.stopping).help("仅停止此任务 · "+String(run.uuidString.prefix(8)))
                }
            }.font(.callout).foregroundStyle(.secondary)
            HStack{
                Button{recovery=true}label:{Label(desk.pendingRecovery ? "恢复 · 有待核对的任务":"恢复",systemImage:"lifepreserver")}
                Spacer()
                if let issue=space.agentProblem {
                    Button("自主空间待核对"){access()}.help(issue).font(.caption)
                }else{
                    Text(desk.agentGrant == nil ? "自主空间未授权":"自主空间已授权").font(.caption).foregroundStyle(.secondary)
                }
            }
            DirectHistory(desk:desk,stream:desk.stream)
            if let problem=desk.draftSaveError {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            if let issue=desk.direct.issue ?? desk.error ?? space.issue {
                HStack{
                    Text(verbatim:issue).lineLimit(4).textSelection(.enabled).foregroundStyle(.red)
                    Spacer()
                    if desk.direct.issue != nil || desk.error != nil {
                        Button("知道了"){
                            if desk.direct.issue != nil {desk.direct.issue=nil}else{desk.error=nil}
                        }
                    }
                }.font(.caption)
            }
            if !desk.waiting.isEmpty {Text("\(desk.waiting.count) 条补充待收录").font(.caption)}
            if let ref=desk.directReference,desk.dialogue.indices.contains(ref.index){
                HStack{
                    Text(verbatim:ref.target==target ? "本轮引用："+desk.dialogue[ref.index].text:"账户或权限已改变，请移除旧引用。")
                        .lineLimit(2).font(.caption)
                    Spacer()
                    Button("移除"){desk.directReference=nil}
                }
            }
            composer(target)
        }.padding(14)
        .sheet(isPresented:$recovery){RecoveryView(desk:desk)}
    }
    private func composer(_ target:DirectTarget)->some View {
        let stale = !desk.direct.text.isEmpty && desk.direct.target != target
        let blocked=stale || !desk.canTalk || (desk.directReference.map{$0.target != target} ?? false) || desk.busy || desk.finishing
        let empty=desk.direct.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        func send(){guard !blocked,!empty else{return};attempt{try desk.submitDirect(target)}}
        return VStack(alignment:.leading,spacing:10){
            TextField(target.run==nil ? "输入文字…":"给原任务补充一句…",text:Binding(get:{desk.direct.text},set:desk.editDirect),axis:.vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder).messageKeys(send)
            HStack{
                Spacer()
                if stale {
                    Button(target.run==nil ? "确认继续对话":"确认补充到此任务"){
                        desk.bindDirect(source:desk.direct.source)
                    }
                }
                Button(target.run==nil ? "发送":"补充",action:send)
                    .keyboardShortcut(.return,modifiers:.command).buttonStyle(.borderedProminent)
                    .disabled(blocked || empty)
            }
        }
    }
}
private struct DirectHistory:View {
    @ObservedObject var desk:Desk
    @ObservedObject var stream:ReplyStream
    var body:some View {
        ScrollViewReader{proxy in
            ScrollView{
                LazyVStack(alignment:.leading,spacing:14){
                    ForEach(desk.messages){line in
                        if line.who != "操作" && line.who != "结果" {
                            VStack(alignment:.leading,spacing:4){
                                Text(line.who).font(.caption.bold()).foregroundStyle(.secondary)
                                Text(verbatim:line.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            }
                        }
                    }
                    if !stream.text.isEmpty {Text(verbatim:stream.text).textSelection(.enabled)}
                    Color.clear.frame(height:1).id("end")
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            }.background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:12))
            .onAppear{proxy.scrollTo("end")}
            .onChange(of:desk.messages.last?.id){_,_ in proxy.scrollTo("end")}
            .onChange(of:stream.text){_,_ in proxy.scrollTo("end")}
        }
    }
}
