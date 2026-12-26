import SwiftUI

struct OwnerTasks:View {
    @ObservedObject var runtime:AgentRuntime
    @ObservedObject var monitor:MonitorLink
    var notice=""
    @ViewState private var problem=""
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{
                Text("智能体任务").font(.title.bold())
                Spacer()
                Text(runtime.mode == .normal ? "运行中":(runtime.mode == .safe ? "安全启动 · 后台暂停":(runtime.directWhilePaused ? "仅小窗可用":"已暂停")))
            }
            Text("停止只取消本地等待，不会撤销已发生的操作。已发请求仍可能计费。")
                .foregroundStyle(.secondary)
            TimelineView(.periodic(from:.now,by:0.5)){_ in
                Toggle("允许助手分工 · 本次启动，之后的新对话轮次",isOn:$runtime.allowReviews)
                    .disabled(runtime.inProgress)
            }
            Text("普通项目和小窗可并发、多次调用当前模型，无单独数量或费用上限。助手使用独立上下文，可读分配的文字或本轮工具输出片段，可经主模型授权转授、继续分工。已授权自主空间时，主模型可为助手分配跨轮记录和文字工具，同空间共享。单停也会结束依附它的助手。")
                .font(.caption).foregroundStyle(.secondary)
            TimelineView(.periodic(from:.now,by:0.5)){_ in
                let runs=runtime.runs
                ScrollView{
                    ForEach(runs){run in
                        HStack{
                            VStack(alignment:.leading){
                                Text(run.origin.rawValue+" · "+run.title).lineLimit(1)
                                Text(String(run.id.uuidString.prefix(8))+"　"+run.phase).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("停止",role:.destructive){
                                do{try runtime.stopRun(run.id);problem=""}catch{problem=error.localizedDescription}
                            }.disabled(run.stopping)
                        }.padding(8)
                        ReviewRows(run:run,note:{id,text in
                            do{try runtime.noteReview(run.id,id,text);problem="";return true}catch{problem=error.localizedDescription;return false}
                        }){id in
                            do{try runtime.stopReview(run.id,id);problem=""}catch{problem=error.localizedDescription}
                        }
                    }
                    if !notice.isEmpty {
                        Text(verbatim:notice).foregroundStyle(.orange)
                        Text("需要接话？菜单栏 OX → 和我说话 → 恢复，可核对上次的进度。").font(.callout)
                    }
                    if runtime.navigation != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("正在切换项目…")
                            Button("取消切换"){runtime.cancelNavigation()}
                        }
                    }
                    PermissionReview(desk:runtime.active).id(runtime.active.selfID)
                    if runs.isEmpty && runtime.space.independents.isEmpty {Text("暂无执行中的任务").foregroundStyle(.secondary).padding(30)}
                    IndependentRows(space:runtime.space)
                }.frame(maxWidth:.infinity)
            }
            Divider()
            HStack{
                Button(monitor.connected ? "关闭独立状态窗":"打开独立状态窗"){
                    if monitor.connected {monitor.disconnect()}
                    else{do{try monitor.connect(runtime);problem=""}catch{problem=error.localizedDescription}}
                }
                Text("只显示运行模式和任务数").font(.caption).foregroundStyle(.secondary)
            }
            if !problem.isEmpty {Text(problem).foregroundStyle(.red)}
        }.padding(24).frame(minWidth:460,minHeight:340)
    }
}

struct ProjectSettings:View {
    @ObservedObject var rooms:AgentRuntime
    @ObservedObject var desk:Desk
    let close:()->Void
    var body:some View {
        if rooms.active===desk {
            ScrollView{
                Text("项目模型 · "+desk.heading).font(.headline).padding(.top)
                ModelForm(value:desk.provider,onClose:close).environmentObject(desk)
            }.frame(minWidth:535,minHeight:420)
        }else{Text("项目已切换，请重新打开项目模型设置。").padding()}
    }
}

private struct PermissionReview:View {
    @ObservedObject var desk:Desk
    @ViewState private var review:ScopePrompt?
    var body:some View {
        if let message=desk.error {
            HStack {
                Text(verbatim:message).lineLimit(4).textSelection(.enabled).foregroundStyle(.red)
                Button("已核对"){if desk.error==message {desk.error=nil}}
            }
        }
        if desk.selected != desk.base && !desk.pendingDraft && !desk.dirty {
            Button("返回当前稿 v\(desk.base)"){desk.browse(desk.base)}.disabled(desk.locked)
        }
        if let quote=desk.citation {
            Button("移除旧引用 · "+quote.caption){desk.citation=nil;desk.scheduleRemember()}.disabled(desk.locked)
        }
        if !desk.goal.isEmpty && !desk.inputFromWindow {
            let text=desk.goal,revision=desk.composerRevision
            Text("待核对的文字 · 可能包含已提交的内容，接回不会发送")
            ScrollView {Text(verbatim:text).textSelection(.enabled)}.frame(maxHeight:70)
            if text.utf8.count>ProjectFrame.maxText {
                Text("文字超过项目窗口上限，请先复制保存。").foregroundStyle(.orange)
            }else{
                Button("接回文字到项目窗口"){
                    guard desk.composerRevision==revision else{return}
                    desk.restoreInput(text,fromWindow:true);desk.scheduleRemember()
                }.disabled(desk.locked)
            }
        }
        if let prompt=desk.scopePrompt {
            Button("核对项目权限申请…"){review=prompt}
                .sheet(item:$review){value in ScopeCard(desk:desk,prompt:value).id(value.id)}
                .onChange(of:prompt.id){_,_ in review=nil}
        }
    }
}

private struct ReviewRows:View {
    let run:RunStatus
    let note:(Int,String)->Bool
    let stop:(Int)->Void
    @ViewState private var target:Int?
    @ViewState private var drafts=[Int:String]()
    var body:some View {
        ForEach(run.notes.keys.sorted(),id:\.self){id in
            HStack(alignment:.top){
                Text("助手 \(id)").bold()
                Text(verbatim:run.notes[id] ?? "").textSelection(.enabled)
                Spacer()
                if run.reviewing.contains(id){
                    Button("指示"){target=target==id ? nil:id}
                    Button("单停"){stop(id)}.disabled(run.stopping)
                }
            }.font(.caption).padding(.leading,20)
            if target==id {
                HStack {
                    TextField("给助手 \(id) · 仅在下一步送达，勿含秘密",text:Binding(get:{drafts[id] ?? ""},set:{drafts[id]=$0}))
                    Button("排队"){
                        if note(id,drafts[id] ?? ""){drafts[id]=nil;target=nil}
                    }.disabled(!run.reviewing.contains(id) || run.stopping || (drafts[id] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    Button("收起"){target=nil}
                }.padding(.leading,20)
            }
        }
    }
}
