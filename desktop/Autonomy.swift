import SwiftUI

struct Autonomy:Codable {
    struct Grant:Codable,Identifiable {
        var id=UUID()
        let recipient:Recipient
        var directOnly:Bool?=nil
        var forDirect:Bool {directOnly==true}
    }
    var charter="你是我的长期个人智能体。你可以在我允许的范围内，利用过去的工作和经验，持续改善帮助我的方式。你的自主空间会跨对话和项目保留，怎样使用它由你决定。"
    var grants=[Grant]()
}
@MainActor extension Space {
    func grantForSpace(_ provider:Provider,direct:Bool=false)->UUID? {
        guard agentProblem==nil,let recipient=try? Recipient(provider),
              profiles.contains(where:{$0.recipient==recipient}) else{return nil}
        return autonomy.grants.first{$0.recipient==recipient && $0.forDirect==direct}?.id
    }
    func setAgentAccess(_ recipient:Recipient,enabled:Bool,direct:Bool=false)throws {
        try changeAgentGrant(recipient,enabled:enabled,direct:direct)
        if !enabled {
            for item in rooms?.all ?? [] where item.isDirect==direct && item.engine != nil && (try? Recipient(item.provider))==recipient {
                item.stop()
            }
        }
        do {try change(SpaceLog(source:"我",action:enabled ? "接入自主空间":"断开自主空间",detail:recipient.label))}
        catch {issue="自主空间权限已更新，个人空间日志未保存。"}
    }
    func agentControl(_ action:String,_ fields:Object=[:])throws->Object{
        let location=try checkedLocation()
        var request=fields
        request["op"]="agent"
        request["action"]=action
        request["identity"]=location.identity
        return try Core.call(["desktop",location.path],request)
    }
}
@MainActor extension Desk {
    func agentRequest()throws ->Object? {
        guard !temporary,!background,let recipient=try? Recipient(provider),
              space.profiles.contains(where:{$0.recipient==recipient}),
              let grant=space.autonomy.grants.first(where:{$0.recipient==recipient && $0.forDirect==isDirect}) else{return nil}
        let location=try space.checkedLocation()
        return ["path":location.path,"identity":location.identity,"grant":grant.id.uuidString,
                "charter":space.autonomy.charter]
    }
    var agentGrant:UUID? {temporary || background ? nil:space.grantForSpace(provider,direct:isDirect)}
}

struct AgentPanel:View {
    @ObservedObject var desk:Desk
    @ObservedObject var space:Space
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab=0
    @ViewState private var charter=""
    @ViewState private var failure:String?
    @ViewState private var version=0
    @ViewState private var head=0
    @ViewState private var names=[String]()
    @ViewState private var changes=[String:String]()
    @ViewState private var caption=""
    @ViewState private var name=""
    @ViewState private var original=""
    @ViewState private var value=""
    @ViewState private var binary=false
    @ViewState private var confirm=""
    @ViewState private var pending:Recipient?
    @ViewState private var loaded:AgentLocation?
    @ViewState private var granting:UUID?
    private var modified:Bool {original != value || charter != space.autonomy.charter}
    private func attempt(_ work:()throws->Void){
        do {failure=nil;try work()}catch{failure=error.localizedDescription}
    }
    private func read(_ file:String)throws {
        guard loaded==space.agentHome?.location else {throw Problem("自主空间已变化，请刷新。") }
        let data=try space.agentControl("read",["version":version,"name":file])
        name=file
        binary=data["text"] as? String == nil
        original=data["text"] as? String ?? ""
        value=original
    }
    private func reload(_ number:Int?=nil)throws {
        let data=try space.agentControl("list",number.map{["version":$0]} ?? [:])
        guard let v=data["version"] as? Int,let last=data["head"] as? Int,let list=data["files"] as? [String] else{throw Problem("无法读取文件列表")}
        let info=data["info"] as? Object
        let by=info?["by"] as? Object
        let who=by?["model"] as? String ?? (by?["restore"] != nil ? "恢复版本":"我")
        let date=(info?["time"] as? Double).map{Date(timeIntervalSince1970:$0).formatted(date:.abbreviated,time:.shortened)}
        caption=v==0 ? "初始空间":who+" · "+(date ?? "")
        loaded=space.agentHome?.location
        names=list;head=last;version=v
        changes=info?["changes"] as? [String:String] ?? [:]
        let file=list.contains(name) ? name : list.first
        name="";original="";value="";binary=false
        if let file {try read(file)}
    }
    private func change(_ action:String)throws {
        guard loaded==space.agentHome?.location else {throw Problem("自主空间已变化，未写入。请复制未保存的文字后刷新。") }
        _=try space.agentControl(action,["version":version,"base":head,"name":name,"text":value])
        if action=="delete"{name=""}
        try reload()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack{
                Text("自主空间").font(.title2.bold())
                Spacer()
                Picker("",selection:$tab){
                    Text("长期委托与访问").tag(0)
                    Text("文件与历史").tag(1)
                }.pickerStyle(.segmented).frame(width:265).disabled(modified)
            }
            if tab==0 {settings} else {files}
            if let failure {Text(failure).foregroundStyle(.red).textSelection(.enabled)}
            HStack{
                if modified {Button("放弃修改"){value=original;charter=space.autonomy.charter}}
                Spacer()
                Button("完成"){dismiss()}.disabled(modified).keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width:760,height:580)
        .interactiveDismissDisabled(modified)
        .onAppear{charter=space.autonomy.charter}
        .onChange(of:tab){_,t in if t==1{attempt{try reload()}}}
        .confirmationDialog(confirm,isPresented:Binding(get:{!confirm.isEmpty},set:{if !$0{confirm=""}}),titleVisibility:.visible){
            if let target=pending {
                Button("允许共享并使用"){attempt{
                    guard granting==space.agentHome?.revision else {throw Problem("自主空间设置有变化，请重新确认。")}
                    try space.setAgentAccess(target,enabled:true,direct:desk.isDirect)
                }}
            }else if version==head {
                Button("删除当前文件",role:.destructive){attempt{try change("delete")}}
            }else{
                Button("恢复为新版本"){attempt{try change("restore")}}
            }
            Button("取消",role:.cancel){}
        }
    }
    private func reconnect()throws {
        let panel=NSOpenPanel()
        panel.message="选择已有的 AgentSpace 目录。核对版本后再接回。"
        panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.canCreateDirectories=false
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let location=try AgentLocation(url)
        let head=try location.inspect()
        if space.agentHome==nil {
            let alert=NSAlert()
            alert.messageText="用选中的目录重建本机绑定？"
            alert.informativeText=location.path+" · v\(head)\n\n原文件历史保留。如有损坏的绑定记录，会单独备份。长期委托将留空，各资料库的模型需重新授权。"
            alert.addButton(withTitle:"重建绑定");alert.addButton(withTitle:"取消")
            if alert.runModal() == .alertFirstButtonReturn {
                try space.recoverAgent(location,head:head)
                charter=space.autonomy.charter
            }
            return
        }
        let home=try space.requireHome()
        let old=home.location
        let previous=(try? old?.inspect()).map{" · v\($0)"} ?? ""
        let detail=old?.identity==location.identity ? "原目录身份一致，保留已有授权。":"接回后，各资料库的模型需要重新授权。接入不同目录也会清除完全权限。"
        let alert=NSAlert()
        alert.messageText="接回这份自主空间？"
        alert.informativeText="当前　"+(old?.path ?? "未绑定")+previous+"\n选中　"+location.path+" · v\(head)\n\n"+detail+"本机长期委托保留。两份历史不会合并，原目录不删除。"
        alert.addButton(withTitle:"接回");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        guard home.revision==space.agentHome?.revision else {throw Problem("设置已变化，请重新选择。")}
        try space.connectAgent(location,head:head)
    }
    private var bindingRow:some View {
        VStack(alignment:.leading,spacing:5){
            HStack{
                let path=space.agentHome?.location?.path
                Image(systemName:"externaldrive")
                Text(path ?? "尚未绑定自主空间").lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(path ?? "可选择已有目录，或新建空空间。")
                Spacer()
                if space.agentHome != nil && path==nil {
                    Button("新建空空间"){attempt{try space.createAgent(confirmed:true)}}
                }
                Button("接回已有空间…"){attempt{try reconnect()}}
                Button("重新检查"){
                    failure=nil;space.loadAgentHome();charter=space.autonomy.charter
                }
            }.disabled(modified)
            if let problem=space.agentProblem {Text(problem).foregroundStyle(.orange).textSelection(.enabled)}
        }.font(.callout)
    }
    private var settings:some View {
        VStack(alignment:.leading,spacing:12){
            bindingRow
            HStack{
                Text("我的长期委托").font(.headline)
                Spacer()
                Button("保存委托"){attempt{try space.saveCharter(charter)}}
                    .disabled(charter==space.autonomy.charter)
            }
            TextEditor(text:$charter).font(.body).padding(6).frame(height:74).disabled(space.agentHome==nil)
                .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.secondary.opacity(0.25)))
            Text("每次普通对话都会向已接入的模型提供这段话。模型可以在空间里留下工具和笔记，并用 START.md 给未来的自己留言。").foregroundStyle(.secondary)
            Divider()
            Text(desk.isDirect ? "小窗 · 允许哪些模型接手":"项目 · 允许哪些模型接手").font(.headline)
            Text("小窗和项目分别授权，接入后读写同一份自主空间和长期委托。关闭会停止该范围内此账户的对话。临时聊天和后台托付始终隔离。").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:10){
                    if space.profiles.isEmpty {Text("在模型设置中保存账户后，即可在这里接入。")}
                    ForEach(space.profiles){profile in
                        Toggle(isOn:Binding(get:{space.autonomy.grants.contains{$0.recipient==profile.recipient && $0.forDirect==desk.isDirect}},set:{enabled in
                            if enabled {
                                pending=profile.recipient;granting=space.agentHome?.revision
                                let action=space.agentHome?.location==nil ? "新建空空间并允许 ":"允许 "
                                confirm=action+profile.title+" 读取长期委托并读写全部现有及今后的自主空间文件？"
                            }
                            else {attempt{try space.setAgentAccess(profile.recipient,enabled:false,direct:desk.isDirect)}}
                        })){
                            Text(profile.title+(desk.provider.account==profile.id ? "  ·  当前":"")).lineLimit(2)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }.toggleStyle(.switch).disabled(modified || (space.agentProblem != nil && !space.autonomy.grants.contains{$0.recipient==profile.recipient && $0.forDirect==desk.isDirect}))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
    private var files:some View {
        VStack(alignment:.leading,spacing:10){
            HStack{
                Button{attempt{try reload(version-1)}}label:{Image(systemName:"chevron.left")}.disabled(version==0).help("上一版")
                Text("v\(version) / \(head)").monospacedDigit()
                Button{attempt{try reload(version+1)}}label:{Image(systemName:"chevron.right")}.disabled(version==head).help("下一版")
                Text(caption).foregroundStyle(.secondary)
                Spacer()
                if version != head {
                    Button("恢复这一版"){pending=nil;confirm="用 v\(version) 的全部文件恢复自主空间？当前版本仍可找回。"}
                }
                Button("刷新到最新"){attempt{try reload()}}
            }.disabled(modified)
            HSplitView{
                ScrollView{
                    VStack(alignment:.leading,spacing:8){
                        ForEach(names,id:\.self){file in
                            Button{attempt{try read(file)}}label:{
                                Text(file).lineLimit(2).truncationMode(.middle)
                                    .frame(maxWidth:.infinity,alignment:.leading).padding(7)
                                    .background(name==file ? mist:Color.clear,in:RoundedRectangle(cornerRadius:7))
                            }.buttonStyle(.plain).disabled(modified).help(file)
                        }
                        if !changes.isEmpty {
                            Divider()
                            Text("本版变化").font(.caption.bold())
                            ForEach(changes.keys.sorted(),id:\.self){file in
                                let verb=["added":"新增","removed":"删除","modified":"修改"][changes[file] ?? ""] ?? ""
                                Text(verb+"  "+file).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minWidth:165,idealWidth:215,maxWidth:300)
                VStack(alignment:.leading){
                    if name.isEmpty{
                        ContentUnavailableView("这里还没有文件",systemImage:"tray",description:Text("已接入的模型可以自行决定留下什么。"))
                    }else{
                        HStack{
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if version==head{
                                Button("删除",role:.destructive){pending=nil;confirm="删除 \(name)？历史版本仍保留。"}.disabled(modified)
                                if !binary {Button("保存"){attempt{try change("save")}}.disabled(!modified)}
                            }
                        }
                        if binary{
                            Text("二进制或超过 2 MB 的文件不在这里编辑。").foregroundStyle(.secondary)
                            Spacer()
                        }else{
                            TextEditor(text:$value).font(.system(.body,design:.monospaced))
                                .disabled(version != head)
                        }
                    }
                }.padding(.leading,12).frame(minWidth:365,maxWidth:.infinity,maxHeight:.infinity)
            }
            Text("删除可从历史恢复。当前版本供已接入账户共享，旧版本只在这里供你查看。").font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor extension AgentLibraryReview {
    func askOwner()->Choice {
        let alert=NSAlert()
        alert.messageText="切换资料库后使用哪一份自主空间？"
        var detail="当前　"+current+"\n"
        if !incoming.isEmpty {detail+="另一份　"+incoming+"\n"}
        detail+="\n"+accounts+"\n目标资料库中的旧授权不会导入。"
        if alternativeHead != nil {detail+="使用另一份将断开各资料库的自主空间授权。原文件保留，历史分开，长期委托沿用本机设置。"}
        alert.informativeText=detail
        var choices=[Choice]()
        if canKeep {alert.addButton(withTitle:"继续原空间");choices.append(.keep)}
        alert.addButton(withTitle:"取消");choices.append(.cancel)
        if alternativeHead != nil {alert.addButton(withTitle:"使用另一份");choices.append(.useIncoming)}
        let index=alert.runModal().rawValue-NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index]:.cancel
    }
}
