import SwiftUI

struct AccessEditor:View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var space:Space
    @ViewState var draft:Access
    let items:[Kept]
    var requestReason:String?=nil
    @ViewState var initialGrant:UUID?=nil
    @ViewState var capturedGrant=false
    private var currentGrant:UUID? {space.state.grants.first{$0.recipient==draft.recipient && $0.forDirect==draft.forDirect}?.id}
    @ViewState var issue=""
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            Text(draft.forDirect ? "账户长期授权 · 仅小窗":"账户长期授权 · 所有项目").font(.title2.bold())
            Text(draft.recipient.name+" · "+draft.recipient.address).textSelection(.enabled)
            Text(draft.forDirect ? "只交给小窗中的此账户，读取的资料会进入对话记录，已交出的内容无法收回。":"不受项目限制，适用于普通对话与托付，直到更改或撤销。读取的资料会进入对话记录，已交出的内容无法收回。").foregroundStyle(.secondary)
            ScrollView{
                VStack(alignment:.leading,spacing:12){
                    if let reason=requestReason {
                        VStack(alignment:.leading,spacing:6){
                            Label("模型申请的原因",systemImage:"lock").font(.headline)
                            Text(verbatim:reason).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            Text("请自行选择要开放的范围。保存后从下一轮生效。").font(.caption).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(mist,in:RoundedRectangle(cornerRadius:10))
                    }
                    Toggle(draft.forDirect ? "允许提议独立助手和应用内提醒（其他授权也包含此项）":"开通基础托付、独立助手提议与应用内提醒（其他授权也包含此项）",isOn:Binding(get:{draft.delegation==true},set:{draft.delegation=$0}))
                    Toggle("查找和读取所有未撤回的作品，含以后新增的作品",isOn:$draft.works)
                    Toggle("查找和读取所有有效决定",isOn:$draft.decisions)
                    if !draft.forDirect {Toggle("查阅最近项目的活动摘要、原始要求和变更文件名",isOn:$draft.history)}
                    Toggle("创建、布置和更新它自己的作品，移动已授权的作品",isOn:$draft.publish)
                    Text(draft.forDirect ? "小窗不能代替你作决定或启用程序。":"不能代替你作决定或启用程序。更改访问范围会暂停原有托付。").font(.caption)
                    DisclosureGroup("单独开放的项目（包括后续版本）"){
                        ForEach(items.filter{!$0.retired}){v in
                            Toggle(v.label,isOn:Binding(get:{draft.items.contains(v.id)},set:{flag in
                                draft.items.removeAll{$0==v.id};if flag{draft.items.append(v.id)}
                            })).disabled(v.kind == .decision ? draft.decisions:draft.works)
                        }
                    }
                    Divider()
                    DisclosureGroup("允许模型使用的外部接口"){
                        Text("可执行所选请求。写入可能影响真实账户。").font(.caption)
                        ForEach(space.routes){route in
                            Toggle(route.label,isOn:Binding(get:{draft.routes?.contains(route.id)==true},set:{flag in
                                var selected=draft.routes ?? []
                                selected.removeAll{$0==route.id}
                                if flag{selected.append(route.id)}
                                draft.routes=selected
                            }))
                        }
                    }
                    DisclosureGroup("可直接运行的程序 · 只限指定版本"){
                        Text("允许调用下列程序的全部动作，包括授权的网站请求和写操作。更新版本后需重选。").font(.caption)
                        ForEach(items.filter{Programs.shared.enabled($0,space.shelf)}){entry in
                            Toggle(entry.label,isOn:Binding(get:{draft.runnable?.contains(entry.address)==true},set:{flag in
                                var list=draft.runnable ?? []
                                list.removeAll{$0==entry.address}
                                if flag{list.append(entry.address)}
                                draft.runnable=list
                            }))
                        }
                        Button("清空程序调用权限"){draft.runnable=[]}
                    }
                    Text("实时来源 · 只读").fontWeight(.semibold)
                    Text("模型可列出目录、读取 UTF-8 文件及后续变化，包括隐藏文件。只选可以完整交给此模型的目录。").font(.callout).foregroundStyle(.secondary)
                    ForEach(draft.folders){source in
                        HStack{Text(source.path);Spacer();Button("移除"){draft.folders.removeAll{$0.id==source.id}}}
                    }
                    Button("选择来源目录"){
                        let panel=NSOpenPanel()
                        panel.canChooseDirectories=true;panel.canChooseFiles=false
                        guard panel.runModal() == .OK,let url=panel.url else{return}
                        do{
                            let folder=try LiveFolder(url)
                            if !draft.folders.contains(where:{$0.path==folder.path}){draft.folders.append(folder)}
                        }catch{issue=error.localizedDescription}
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if !issue.isEmpty {Text(issue).foregroundStyle(.red)}
            HStack{
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button(draft.any ? "保存长期授权":"撤销账户长期授权"){
                    do{
                        guard capturedGrant,currentGrant==initialGrant else{throw Problem("这份授权已被修改，请关闭后重新打开。")}
                        try space.authorize(draft);dismiss()
                    }catch{issue=error.localizedDescription}
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:580,height:540)
        .onAppear{
            if !capturedGrant {
                initialGrant=draft.any ? draft.id:nil
                capturedGrant=true
            }
        }
    }
}

struct JobForm:View{
    var offer:JobOffer?=nil
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var d:Desk
    @ViewState var instruction=""
    @ViewState var minutes=60
    @ViewState var count=1
    @ViewState var calls=12
    @ViewState var online=true
    @ViewState var folder:UUID?
    @ViewState var path=""
    @ViewState var issue=""
    var body:some View{
        VStack(alignment:.leading,spacing:13){
            Text("交给 OrdinX 继续").font(.title2.bold())
            Text("使用独立对话，原聊天和附件不会自动带入。模型可使用长期授权的材料、程序与外部操作。")
            TextEditor(text:$instruction).font(.body).frame(height:85).padding(6).background(.white)
            Picker("何时工作",selection:$folder){
                Text("到时间就做").tag(nil as UUID?)
                ForEach(d.space.grant(d.provider)?.folders ?? []){source in Text("文件变化 · "+source.title).tag(Optional(source.id))}
            }
            if folder != nil {TextField("相对于来源目录的文件名",text:$path)}
            HStack{
                Text("每");TextField("分钟",value:$minutes,format:.number).frame(width:60)
                Text("分钟"+(folder==nil ? "执行":"检查")+"，最多运行")
                TextField("次数",value:$count,format:.number).frame(width:60);Text("次")
            }
            HStack{
                Text("每次最多调用模型");TextField("上限",value:$calls,format:.number).frame(width:60);Text("次，最长 15 分钟")
            }
            Toggle("本次托付可搜索和读取公开网页（临时浏览器）",isOn:$online)
            Text((d.space.grant(d.provider)?.recipient.label ?? d.provider.modelID)+" · 按当前长期授权执行，可能产生费用。").font(.callout).foregroundStyle(.secondary)
            if !d.space.profiles.contains(where:{$0.id==d.provider.account}){
                Text("此账户只在本次打开期间有效。重启后要继续托付，请先在模型配置里保存账户。").font(.caption).foregroundStyle(.orange)
            }
            if !issue.isEmpty{Text(issue).foregroundStyle(.red)}
            HStack{
                Button("取消"){dismiss()}
                Spacer()
                Button("确认托付"){
                    do{
                        try d.resolveAccount()
                        try d.space.addJob(instruction,provider:d.provider,minutes:minutes,count:count,calls:calls,online:online,folderID:folder,path:path,offer:offer)
                        dismiss()
                    }catch{issue=error.localizedDescription}
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:560).textFieldStyle(.roundedBorder)
        .onAppear{
            if let offer {
                instruction=offer.body;minutes=offer.minutes;calls=offer.calls;count=offer.count
                folder=offer.folder;path=offer.path
            }
        }
    }
}

struct ProgramRecord:Identifiable {
    let id=UUID()
    let date:Date
    let title:String
    let detail:String
}
struct PersonalPanel:View{
    @EnvironmentObject var d:Desk
    @ObservedObject var space:Space
    @ObservedObject var programs=Programs.shared
    @ViewState var editing:Access?
    @ViewState var adding=false
    @ViewState var rebinding:Mandate?
    @ViewState var archiving=false
    @ViewState var external=false
    @ViewState var issue=""
    @ViewState var records=[ProgramRecord]()
    let entries:[Kept]
    let refresh:()->Void
    var permissionsFirst=false
    func attempt(_ work:()throws->Void){do{try work()}catch{issue=error.localizedDescription}}
    func update(){
        records=entries.filter{$0.program != nil}.flatMap{entry in
            programs.history(entry,space.shelf).map{event in
                let action=event["action"] as? String ?? ""
                let result=event["status"] as? String ?? "未知"
                let sites=(event["sites"] as? [String] ?? []).joined(separator:"\n")
                return ProgramRecord(date:Date(timeIntervalSince1970:event["time"] as? Double ?? 0),title:entry.label+" · "+action,detail:result+"\n"+sites)
            }
        }.sorted{$0.date>$1.date}
    }
    @ViewBuilder private var permissions:some View{
                if !space.projectGrants.isEmpty {
                    Text("仅限项目").font(.headline)
                    ForEach(space.projectGrants){grant in
                        HStack{
                            VStack(alignment:.leading){
                                Text(verbatim:grant.title+" · "+grant.operation)
                                Text(verbatim:grant.scope.recipient.label+" · "+grant.scope.project.path).font(.caption).textSelection(.enabled)
                            }
                            Spacer()
                            Button("撤销"){attempt{try space.revokeScoped(grant.id)}}
                        }
                    }
                }
                Text("账户长期授权与运行程序").font(.headline)
                ForEach(space.state.grants.filter{!$0.forDirect}){grant in
                    HStack{
                        Text(grant.recipient.label)
                        Spacer()
                        Button("查看与调整"){editing=grant}
                        Button("撤销"){attempt{try space.authorize(Access(recipient:grant.recipient))}}
                    }
                }
                ForEach(entries){v in
                    if let grant=programs.permission(v,space.shelf){
                        if grant.needsReview {
                            Text(v.label).fontWeight(.medium)
                            ProgramPanel(item:v,shelf:space.shelf).id(v.address)
                        }else{
                            HStack{Text(v.label);Text(programs.status[v.address] ?? "已启用");Spacer()
                                Button("停用"){attempt{try programs.disable(v,space.shelf)}}
                            }
                        }
                    }
                }
    }
    var body:some View{
        ScrollView{
            VStack(alignment:.leading,spacing:15){
                HStack{
                    Text("此刻").font(.title2.bold())
                    Spacer()
                    Button("外部服务"){external=true}
                    Button("迁移"){archiving=true}
                    Button("刷新"){refresh();update()}
                    Button("新托付"){adding=true}.disabled(space.grant(d.provider)==nil)
                    Button("账户长期授权"){
                        attempt{
                            let recipient=try Recipient(d.provider)
                            guard !recipient.name.isEmpty else{throw Problem("请先配置模型")}
                            editing=space.grant(d.provider) ?? Access(recipient:recipient)
                        }
                    }.buttonStyle(.borderedProminent)
                }
                if let problem=space.issue{Text(problem).foregroundStyle(.red)}
                if !issue.isEmpty{Text(issue).foregroundStyle(.red)}
                if space.grant(d.provider)==nil{Text("此账户没有长期授权。项目内可按需申请，不必在这里长期开放。").foregroundStyle(.secondary)}
                if permissionsFirst {permissions;Divider()}
                ForEach(space.state.log.filter(\.attention)){log in
                    VStack(alignment:.leading){
                        Text(log.source+" · "+log.action).fontWeight(.semibold)
                        Text(log.detail).textSelection(.enabled)
                        Button("已读"){attempt{try space.change{s in if let i=s.log.firstIndex(where:{$0.id==log.id}){s.log[i].attention=false}}}}
                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(amber.opacity(0.15),in:RoundedRectangle(cornerRadius:12))
                }
                ForEach(d.rooms?.projects.filter{$0.locked} ?? [],id:\.selfID){desk in
                    HStack{Text(desk.heading);Text(desk.phase);Spacer();Button("停止"){desk.stop()}.disabled(desk.engine==nil)}
                }
                ForEach(space.state.jobs){job in
                    VStack(alignment:.leading,spacing:7){
                        Text(job.instruction).font(.headline)
                        Text(job.recipient.label+" · "+job.stateLabel+" · 剩余 "+String(job.remaining)+" 次").foregroundStyle(.secondary)
                        if job.folder != nil{Text("监听文件 · "+job.path).font(.caption)}
                        if job.networkReviewed==false {
                            Text("升级后已暂停。请核对账户、资料和外部操作，恢复后可能立即执行。")
                                .foregroundStyle(.orange)
                        }
                        Text(job.last).textSelection(.enabled)
                        HStack{
                            if let url=job.context,!job.inFlight {
                                Button("查看原记录"){d.navigate{try await d.visit(url);d.personalSpaceOpen=false}}
                            }
                            if job.paused && !job.inFlight && job.remaining>0 && job.recipient != (try? Recipient(d.provider)) {
                                Button("绑定当前账户"){rebinding=job}
                            }
                            if job.paused && !job.inFlight && job.folder != nil {
                                Menu("重选来源"){
                                    ForEach(space.grant(d.provider)?.folders ?? []){source in
                                        Button(source.path){attempt{try space.rebind(job.id,provider:d.provider,to:source.id)}}
                                    }
                                }.fixedSize()
                            }
                            if job.remaining>0 || job.inFlight{
                                Button(job.paused ? "恢复":"暂停"){attempt{
                                    if job.paused{try d.resolveAccount();try space.resume(job.id,provider:d.provider)}
                                    else{try space.pause(job.id)}
                                }}
                            }
                            Button("结束托付",role:.destructive){attempt{try space.pause(job.id,remove:true)}}
                        }
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading).silver()
                }
                Divider()
                if !permissionsFirst {permissions}
                DisclosureGroup("程序调用 · "+String(records.count)){
                    ForEach(records){row in
                        VStack(alignment:.leading){Text(row.title+" · "+row.date.formatted());Text(row.detail).foregroundStyle(.secondary)}.frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
                DisclosureGroup("个人空间记录 · "+String(space.state.log.count)){
                    ForEach(space.state.log){log in
                        VStack(alignment:.leading){
                            Text(log.action+" · "+log.source+" · "+log.time.formatted())
                            Text(log.detail).textSelection(.enabled).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(6)
                    }
                }
            }.padding(22).frame(maxWidth:830,alignment:.leading)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .onAppear{update()}
        .onChange(of:programs.status){_,_ in update()}
        .sheet(item:$editing){access in AccessEditor(space:space,draft:access,items:(try? space.shelf.heads()) ?? [])}
        .confirmationDialog("将托付交给当前模型账户？新执行使用独立对话，需手动恢复。",isPresented:Binding(get:{rebinding != nil},set:{if !$0{rebinding=nil}}),presenting:rebinding){job in
            Button("确认重新绑定"){attempt{try d.resolveAccount();try space.bindModel(job.id,to:d.provider)}}
        }
        .sheet(isPresented:$external){ServiceSetup(space:space)}
        .sheet(isPresented:$archiving){ArchivePanel().environmentObject(d)}
        .sheet(isPresented:$adding){JobForm().environmentObject(d)}
    }
}

