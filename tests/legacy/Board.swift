import SwiftUI
import WebKit

struct KeepForm:View {
    @Environment(\.dismiss) var dismiss
    @ViewState var value:Kept
    let commit:(Kept,Kept?)throws->Void
    var targets:[Kept]=[]
    @ViewState private var previous:Kept?
    @ViewState private var error=""
    var body:some View {
        VStack(alignment:.leading,spacing:15){
            Text(value.kind == .decision ? "我的决定":"留下"+value.kind.rawValue).font(.title2.bold())
            Text(value.origin).foregroundStyle(.secondary).lineLimit(2)
            if !targets.isEmpty {
                Menu(previous.map{"作为「"+$0.title+"」的新版"} ?? "另存一份"){
                    Button("另存一份"){previous=nil}
                    Divider()
                    ForEach(targets){target in
                        Button(target.label+" · "+target.origin){previous=target}
                    }
                }
            }
            if previous==nil {TextField("名称",text:$value.title).textFieldStyle(.roundedBorder)}
            else{Text("原版仍然保留，可从版本菜单恢复。").font(.caption)}
            TextEditor(text:$value.body)
                .font(value.kind == .page ? .system(.callout,design:.monospaced):.body)
                .padding(8).background(.white,in:RoundedRectangle(cornerRadius:10))
            if value.kind == .page {
                Text("修改源码会移除旧交互状态，原版仍保留。").font(.caption).foregroundStyle(.secondary)
            }
            if let program=value.program{
                DisclosureGroup("包含同名程序 · 保存后需单独启用"){
                    ScrollView{Text(program).textSelection(.enabled).font(.caption.monospaced())}.frame(maxHeight:70)
                    Button("只保存页面"){value.program=nil}
                }
            }
            if let state=value.pageState{
                DisclosureGroup("随页面保存的状态"){
                    ScrollView{Text(state).textSelection(.enabled).font(.caption.monospaced())}.frame(maxHeight:100)
                    Button("只留页面源码"){value.pageState=nil}
                }
            }
            Text(value.kind == .decision ? "只有本人能确认决定。已获决定访问权的模型可以读取。":"这份副本可独立打开。已获同类长期授权的模型可以读取。")
                .foregroundStyle(.secondary).font(.callout)
            if !error.isEmpty{Text(error).foregroundStyle(.red)}
            HStack{
                Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button(value.kind == .decision ? "确认决定":(value.revision==0 && previous==nil ? "存到个人空间":"存为新版")){
                    do{try commit(value,previous);dismiss()}catch{self.error=error.localizedDescription}
                }.buttonStyle(.borderedProminent)
            }
        }.onChange(of:value.body){_,_ in
            if value.kind == .page {value.pageState=nil}
        }.padding(24).frame(width:580,height:490).interactiveDismissDisabled()
    }
}

struct PersonalSpacePanel:View {
    enum Tab:String,CaseIterable {case now="此刻",home="常用",saved="我留下的",decisions="我的决定",history="发生过的"}
    var compact=false
    @EnvironmentObject var d:Desk
    @ViewState private var tab:Tab = .now
    @ViewState private var entries=[Kept]()
    @ViewState private var events=[Activity]()
    @ViewState private var activityRequest=UUID()
    @ViewState private var loadingActivity=false
    @ViewState private var missing=[String]()
    @ViewState private var item:Kept?
    @ViewState private var event:Activity?
    @ViewState private var filter=""
    @ViewState private var form:Kept?
    @ViewState private var error:String?
    @ViewState private var retiring=false
    @ViewState private var proposed:String?
    @StateObject private var page=PageChoice()
    var visible:[Kept]{
        let groups=Dictionary(grouping:entries,by:\.id)
        let heads=groups.compactMap{$0.value.max{$0.revision<$1.revision}}
        return heads.filter{($0.kind == .decision)==(tab == .decisions) && (filter.isEmpty || ($0.title+$0.origin+$0.body).localizedCaseInsensitiveContains(filter))}.sorted{$0.date>$1.date}
    }
    var matching:[Activity]{
        events.filter{filter.isEmpty || ([$0.title,$0.place.title,$0.recipient]+$0.offered+$0.changes).joined(separator:" ").localizedCaseInsensitiveContains(filter)}
    }
    func attempt(_ work:()throws->Void){do{try work()}catch{self.error=error.localizedDescription}}
    func reload(){
        attempt{
            entries=try d.shelf.all()
            activityRequest=UUID()
            selectFirst()
        }
    }
    // Opening the shelf must not synchronously replay every recent project.
    private func loadActivity()async {
        guard tab == .history else{return}
        let request=activityRequest
        var places=d.recent
        if let root=d.root,!places.contains(where:{$0.path==root.path}){
            places.append(Place(path:root.path,title:d.heading,file:d.filename,base:d.base,version:d.selected,pane:d.pane.rawValue,input:"",range:nil,citation:nil,location:d.loadedLocation))
        }
        loadingActivity=true
        defer{if !Task.isCancelled && request==activityRequest {loadingActivity=false}}
        do {
            let source=places
            let result=try await ProjectIO.run(ProjectIO.browsing){try Activity.load(source,job:$0)}
            guard !Task.isCancelled,request==activityRequest,tab == .history else{return}
            (events,missing)=result
            event=matching.first
        }catch is CancellationError {}catch{if !Task.isCancelled {self.error=error.localizedDescription}}
    }
    func selectFirst(){item=visible.first;event=matching.first}
    func save(_ entry:Kept)throws{
        var ownerEdit=entry
        ownerEdit.creator=nil;ownerEdit.joint=nil
        let stored=try d.shelf.save(ownerEdit)
        if entry.revision>0 { Programs.shared.stop(entry) }
        if entry.retired && entry.kind != .decision {try d.space.place(entry,"shelf")}
        entries.insert(stored,at:0)
        filter=""
        tab=stored.kind == .decision ? .decisions:.saved
        item=stored
        d.shares.removeAll{$0.id==stored.id}
    }
    func create(_ kind:Kept.Kind){
        form=Kept(kind:kind,title:"",body:"",origin:"在个人空间新建")
    }
    func row(_ title:String,_ subtitle:String,_ symbol:String,_ selected:Bool,action:@escaping()->Void)->some View{
        Button(action:action){
            HStack(alignment:.top,spacing:10){
                Image(systemName:symbol).frame(width:20)
                VStack(alignment:.leading,spacing:4){
                    Text(title).lineLimit(2).fontWeight(selected ? .semibold:.regular)
                    Text(subtitle).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
            }.padding(11).background(selected ? Color.white:.clear,in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain)
    }
    var navigation:some View{
        VStack(alignment:.leading,spacing:12){
            TextField("搜索名称、内容或来源",text:$filter).textFieldStyle(.roundedBorder)
            ScrollView{
                LazyVStack(alignment:.leading,spacing:5){
                    if tab == .history{
                        ForEach(matching){record in
                            row(record.title,record.state+" · "+record.place.title,"clock",record.id==event?.id){event=record}
                        }
                    }else{
                        ForEach(visible){entry in
                            row(entry.title,entry.retired ? "已撤回":entry.kind.rawValue+" · 第 "+String(entry.revision)+" 版",entry.kind.icon,entry.id==item?.id){item=entry}
                        }
                    }
                }
            }
            if tab != .history{
                Button{create(tab == .decisions ? .decision:.text)}label:{
                    Label(tab == .decisions ? "记下决定":"新建笔记",systemImage:"plus")
                }
            }
        }.padding(16).frame(width:245).background(Color.gray.opacity(0.06))
    }
    var body:some View{
        VStack(spacing:0){
            HStack{
                Text("个人空间").font(.title2.bold())
                Spacer()
                if compact{
                    Menu(tab.rawValue){ForEach(Tab.allCases,id:\.self){t in Button(t.rawValue){tab=t}}}.fixedSize()
                }else{
                    Picker("我的内容",selection:$tab){
                        ForEach(Tab.allCases,id:\.self){t in Text(t.rawValue).tag(t)}
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:460)
                }
                Spacer()
                Button(compact ? "收起":"返回"){d.personalSpaceOpen=false;d.rightSidebar=false}.keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            HStack(spacing:0){
                if tab == .home{
                    PinnedView(space:d.space,entries:entries){entry in
                        tab = .saved
                        DispatchQueue.main.async{item=entry}
                    }
                }else if tab == .now{
                    PersonalPanel(space:d.space,entries:entries,refresh:reload)
                }else{
                navigation
                Divider()
                Group{
                    if tab == .history && loadingActivity {ProgressView("正在读取记录…")}
                    else if tab == .history,let event {activity(event)}
                    else if tab != .history,let item {detail(item)}
                    else{
                        VStack(spacing:13){
                            Text(filter.isEmpty ? (tab == .history ? "还没有可核对的记录":"这里由你决定留下什么"):"没有匹配项").font(.title3.bold())
                            if tab == .saved{Text("可以收藏一段回答，或从文件预览里保存交互页。")}
                            if tab == .decisions{Text("你确认的要求与取舍可以跨对话引用。")}
                            if tab == .history && !missing.isEmpty{Text("部分来源无法打开").foregroundStyle(.orange)}
                        }.foregroundStyle(.secondary)
                    }
                }.padding(22).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(LinearGradient(colors:[.white,Color(red:0.92,green:0.94,blue:0.96)],startPoint:.topLeading,endPoint:.bottomTrailing))
        .foregroundStyle(ink).tint(ink).preferredColorScheme(.light)
        .onAppear{
            if d.space.state.log.contains(where:{$0.attention}){tab = .now}
            else if !d.space.state.left.isEmpty || !d.space.state.right.isEmpty{tab = .home}
            else if d.space.state.grants.contains(where:{!$0.forDirect}){tab = .saved}
            reload()
        }
        .onReceive(d.space.$state){_ in
            if let updated=try? d.shelf.all(),updated != entries{
                entries=updated
                if let selected=item,!updated.contains(where:{$0.address==selected.address}){selectFirst()}
            }
        }
        .onChange(of:item?.address){_,_ in page.failure=nil;proposed=nil}
        .task(id:tab == .history ? activityRequest:nil){await loadActivity()}
        .onChange(of:tab){_,next in
            if next != .history {loadingActivity=false;event=nil;events=[];missing=[]}
            filter="";selectFirst()
        }
        .onChange(of:filter){_,_ in selectFirst()}
        .sheet(item:$form){entry in KeepForm(value:entry,commit:{entry,_ in try save(entry)})}
        .alert("个人空间",isPresented:Binding(get:{error != nil},set:{if !$0{error=nil}})){
            Button("知道了"){error=nil}
        }message:{Text(error ?? "")}
        .confirmationDialog("撤回后不能再从个人空间交给模型。历史版本保留，已经发出的内容无法收回。",isPresented:$retiring,titleVisibility:.visible){
            Button("确认撤回",role:.destructive){if var entry=item {entry.retired=true;attempt{try save(entry)}}}
        }
    }

    func detail(_ entry:Kept)->some View{
        let versions=entries.filter{$0.id==entry.id}.sorted{$0.revision>$1.revision}
        let current=versions.first?.revision==entry.revision
        return VStack(alignment:.leading,spacing:12){
            HStack{
                Text(entry.title).font(.title2.bold()).lineLimit(2)
                Spacer()
                Menu("第 \(entry.revision) 版"){
                    ForEach(versions,id:\.revision){v in
                        Button("第 \(v.revision) 版 · "+v.date.formatted(date:.abbreviated,time:.shortened)){item=v}
                    }
                }.fixedSize()
            }
            Text(entry.origin+" · "+entry.date.formatted(date:.abbreviated,time:.shortened)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if entry.kind == .page{
                Presentation(html:entry.body,choice:page,saved:entry.pageState,target:current && !entry.retired && entry.program != nil ? ButtonTarget(item:entry,shelf:d.shelf):nil).id(entry.address)
                    .clipShape(RoundedRectangle(cornerRadius:12))
                if let message=page.failure {Text(message).foregroundStyle(.red)}
            }else{
                ScrollView{Text(entry.body).textSelection(.enabled).lineSpacing(6).frame(maxWidth:.infinity,alignment:.leading).padding(16)}
                    .frame(maxWidth:.infinity,maxHeight:.infinity).background(.white,in:RoundedRectangle(cornerRadius:12))
            }
            if current && !entry.retired && entry.program != nil {
                ProgramPanel(item:entry,shelf:d.shelf).id(entry.address)
            }
            if entry.retired{Text("已撤回 · 只供回看").foregroundStyle(.secondary)}
            else if current {
                if entry.kind == .page {
                    HStack{
                        Button("保存当前状态"){
                            Task{
                                do{
                                    let state=try await page.snapshot()
                                    guard item?.address==entry.address else{return}
                                    var next=entry;next.pageState=state;form=next
                                }catch{self.error=error.localizedDescription}
                            }
                        }
                        Button("引用我的选择"){
                            Task{
                                do{let result=try await page.read();if item?.address==entry.address{proposed=result}}
                                catch{self.error=error.localizedDescription}
                            }
                        }.disabled(d.locked)
                    }
                }
                Text(entry.kind == .page ? "加入本轮后可按需读取页面、配套程序及已保存的页面状态。请先保存刚做的修改。":"加入本轮只对这轮有效，长期访问范围另行设置。").font(.caption).foregroundStyle(.secondary)
            }
            HStack{
                Button("导出"){attempt{try export(entry)}}
                if current && !entry.retired {
                    if entry.kind != .decision{
                        Menu("固定"){
                            Button("左侧"){attempt{try d.space.place(entry,"left");tab = .home}}
                            Button("右侧"){attempt{try d.space.place(entry,"right");tab = .home}}
                            Button("取消固定"){attempt{try d.space.place(entry,"shelf")}}
                        }.fixedSize()
                    }
                    Button(entry.kind == .page ? "编辑源码":"编辑"){form=entry}
                    Button("撤回",role:.destructive){retiring=true}
                    Spacer()
                    Button("加入本轮"){attempt{try d.queue(entry);d.personalSpaceOpen=false}}.buttonStyle(.borderedProminent).disabled(d.locked)
                }else{
                    Spacer()
                    Button("恢复为新版"){
                        guard var restored=versions.first else{return}
                        restored.title=entry.title;restored.body=entry.body;restored.pageState=entry.pageState;restored.program=entry.program;restored.retired=false
                        form=restored
                    }
                }
            }
        }.sheet(isPresented:Binding(get:{proposed != nil},set:{if !$0{proposed=nil}})){
            VStack(alignment:.leading,spacing:16){
                Text("将这些选择放回对话？").font(.title3)
                ScrollView{Text(proposed ?? "").textSelection(.enabled)}
                HStack{
                    Button("取消"){proposed=nil}
                    Spacer()
                    Button("放进输入框"){
                        attempt{try d.useSavedSelection(entry,value:proposed ?? "");proposed=nil;d.personalSpaceOpen=false}
                    }
                }
            }.padding(22).frame(width:440,height:320)
        }
    }
    func export(_ entry:Kept)throws {
        let panel=NSSavePanel()
        panel.nameFieldStringValue="OrdinX-"+String(entry.id.uuidString.prefix(8))+"-v"+String(entry.revision)
        guard panel.runModal() == .OK,let url=panel.url else{return}
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        if let program=entry.program {try Data(program.utf8).write(to:url.appendingPathComponent("index.js"),options:.withoutOverwriting)}
        let name=entry.kind == .page ? "index.html":"content.txt"
        try Data(entry.body.utf8).write(to:url.appendingPathComponent(name),options:.withoutOverwriting)
        try JSONEncoder().encode(entry).write(to:url.appendingPathComponent("version.json"),options:.withoutOverwriting)
    }
    func activity(_ record:Activity)->some View{
        VStack(alignment:.leading,spacing:16){
            HStack{
                Text(record.state).font(.title2.bold())
                Spacer()
                Text(record.date.formatted(date:.abbreviated,time:.standard)).foregroundStyle(.secondary)
                Button("刷新"){reload()}
            }
            Text(record.place.title+" · v"+String(record.number)).fontWeight(.medium)
            ScrollView{
                VStack(alignment:.leading,spacing:14){
                    Text(record.title).font(.title3).textSelection(.enabled)
                    if !record.recipient.isEmpty{Label(record.recipient,systemImage:"cpu").textSelection(.enabled)}
                    if record.metrics != nil || record.reportedUsage != nil {
                        VStack(alignment:.leading,spacing:6){
                            Text("本轮验收摘要").font(.headline)
                            Text(record.audit).textSelection(.enabled)
                            Text("只统计已记录的执行与服务报告，不代表实际扣费或外部送达。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let stop=record.stop {Text(Provider.stopText(stop))}
                    if !record.network.isEmpty{
                        Text("联网记录").bold()
                        Text(record.network.joined(separator:"\n")).textSelection(.enabled)
                    }
                    if !record.changes.isEmpty{
                        Text("发生变化的文件").bold()
                        Text(record.changes.joined(separator:"\n"))
                    }
                    if !record.offered.isEmpty{
                        Text("允许本轮读取").bold()
                        Text(record.offered.joined(separator:"\n"))
                        Text("已由读取工具返回").bold()
                        Text(record.opened.isEmpty ? "没有可核实的读取回执":record.opened.joined(separator:"\n"))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if !missing.isEmpty {Text("有 \(missing.count) 处来源暂时无法读取。").foregroundStyle(.secondary)}
            Button("打开所属对话"){
                d.navigate{try await d.visit(URL(fileURLWithPath:record.place.path));d.personalSpaceOpen=false}
            }
        }
    }
}

struct PinnedView:View {
    @ObservedObject var space:Space
    let entries:[Kept]
    let open:(Kept)->Void
    @ViewState var error=""
    func column(_ ids:[UUID],_ side:String)->some View{
        LazyVStack(spacing:18){
            ForEach(ids,id:\.self){id in
                if let item=entries.filter({$0.id==id}).max(by:{$0.revision<$1.revision}),!item.retired{
                    PinnedItem(item:item,shelf:space.shelf,open:{open(item)},arrange:{action in
                        do{
                            if action=="up" || action=="down"{try space.move(id,by:action=="up" ? -1:1)}
                            else{try space.place(item,action)}
                        }catch{self.error=error.localizedDescription}
                    },side:side).id(item.address)
                }
            }
        }.frame(maxWidth:.infinity)
    }
    var body:some View{
        ScrollView{
            if !error.isEmpty{Text(error).foregroundStyle(.red)}
            if space.state.left.isEmpty && space.state.right.isEmpty{
                VStack(spacing:14){
                    Image(systemName:"rectangle.split.2x1").font(.largeTitle)
                    Text("把常用的东西放在手边").font(.title2.bold())
                    Text("从「我留下的」固定一项，或给模型布置权限，直接告诉它你想怎么放。")
                }.padding(.vertical,120)
            }else{
                HStack(alignment:.top,spacing:16){
                    column(space.state.left,"left")
                    column(space.state.right,"right")
                }.padding(18)
            }
        }.background(GridPaper())
    }
}

struct PinnedItem:View{
    let item:Kept
    let shelf:Shelf
    let open:()->Void
    let arrange:(String)->Void
    let side:String
    @StateObject private var page=PageChoice()
    var body:some View{
        VStack(alignment:.leading,spacing:10){
            HStack{
                Image(systemName:item.kind.icon)
                Text(item.title).font(.headline).lineLimit(1)
                Spacer()
                Button("展开"){open()}
                Menu("移动"){
                    Button(side=="left" ? "移到右侧":"移到左侧"){arrange(side=="left" ? "right":"left")}
                    Button("上移"){arrange("up")}
                    Button("下移"){arrange("down")}
                    Button("取消固定"){arrange("shelf")}
                }.fixedSize()
            }
            if item.kind == .page{
                Presentation(html:item.body,choice:page,saved:item.pageState,target:item.program==nil ? nil:ButtonTarget(item:item,shelf:shelf))
                    .frame(height:300).clipShape(RoundedRectangle(cornerRadius:9))
                if let issue=page.failure{Text(issue).foregroundStyle(.red)}
                if item.program != nil{ProgramPanel(item:item,shelf:shelf)}
            }else{
                Text(item.body).textSelection(.enabled).lineSpacing(5).frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(14).silver()
    }
}
struct SpaceButton:View{
    @EnvironmentObject var d:Desk
    @ObservedObject var space:Space
    var body:some View{
        Button{d.personalSpaceOpen=true}label:{
            HStack(spacing:5){
                Label("个人空间",systemImage:"square.grid.2x2")
                let count=space.state.log.filter(\.attention).count
                if count>0{Text(String(count)).font(.caption.bold()).padding(4).background(amber,in:Circle())}
            }
        }.keyboardShortcut("b",modifiers:[.command,.shift]).fixedSize()
    }
}
