import SwiftUI

@MainActor final class Renderer:NSObject,NSApplicationDelegate,NSWindowDelegate,ObservableObject {
    @Published var frame:PanelFrame?
    let drawing=Drawing()
    func enable(_ shown:PanelFrame){
        guard !disconnected,let frame,frame.drawingID==shown.drawingID,let code=frame.spec.drawing else{return}
        drawing.start(code,frame.values)
    }
    private var edits=PanelEdits()
    @Published var controlNotice=""
    private var window:NSWindow?
    private var waiting=false
    @Published var draft=""
    @Published var bound:UUID?
    @Published var sending:PanelSend?
    @Published var notice=""
    @Published var disconnected=false
    #if PROBE
    private var replay:PanelSend?
    private var sawStream=false
    #endif
    private var queued:PanelSend?
    func edit(_ text:String){
        if draft.isEmpty {bound=frame?.chat?.offer}
        draft=text;notice=""
    }
    func submit(_ chat:PanelChat){
        guard !disconnected,sending==nil,frame?.chat==chat,chat.offer==bound,chat.restriction==nil,
              !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,draft.utf8.count<=PanelSend.limit else{return}
        let event=PanelSend(event:UUID(),offer:chat.offer,text:draft)
        sending=event;queued=event;notice="正在提交…";poll()
    }
    func lost(){
        drawing.stop()
        guard window != nil else{_exit(0)}
        if draft.isEmpty && sending==nil {_exit(0)}
        // A stranded composer may survive for copy-out, never its program.
        frame?.spec.drawing=nil
        disconnected=true;notice="已断开 · 请复制草稿并核对会话记录，勿重复发送。"
    }
    func set(_ id:String,_ value:String,_ layout:UUID?=nil){
        guard !disconnected,layout==nil || layout==frame?.layout else{return}
        edits.pending[id]=value;frame?.values[id]=value
        poll()
    }
    func poll(){
        guard !waiting,!disconnected else{return}
        let key=edits.pending.keys.sorted().first
        let request=PanelPoll(drawingStatus:frame?.spec.drawing==nil ? nil:drawing.status,send:key==nil ? queued:nil,layout:frame?.layout,seen:frame?.revision,id:key,value:edits.take(key),base:key.flatMap{edits.baseline[$0]})
        if key==nil {queued=nil}
        waiting=true
        DispatchQueue.global().async {
            do{try FileHandle.standardOutput.write(contentsOf:JSONEncoder().encode(request)+Data([10]))}
            catch{DispatchQueue.main.async{self.lost()}}
        }
    }
    private func accept(_ update:PanelFrame?){
        guard !disconnected else{return}
        guard waiting else{_exit(73)}
        waiting=false
        if var update {
            if let message=edits.merge(&update,previous:frame?.layout) {controlNotice=message}
            if update.drawingID != frame?.drawingID {drawing.stop()}
            else{drawing.update(update.values)}
            frame=update
            window?.title="OrdinX · "+update.spec.title
            if update.focus==true {window?.deminiaturize(nil);window?.makeKeyAndOrderFront(nil);NSApp.activate()}
            if let ack=update.ack,ack.event==sending?.event {
                if ack.accepted {draft="";bound=nil;notice="宿主已接收 · 回复以会话记录为准"}
                else {notice="未提交 · 请核对当前会话与发送条件"}
                #if PROBE
                if CommandLine.arguments.last=="direct",replay==nil {
                    precondition(ack.accepted);replay=sending;queued=replay
                }
                #endif
                sending=nil
            }
            #if PROBE
            if CommandLine.arguments.last=="return-path" {verifyReturnPath(update)}
            if CommandLine.arguments.last=="send-project",update.ack?.accepted==true {_exit(109)}
            if CommandLine.arguments.last=="direct",let chat=update.chat {
                if chat.running && chat.transcript.contains("native-stream") {sawStream=true}
                if !chat.running && chat.transcript.contains("native-stream-done") {
                    precondition(sawStream && replay != nil && update.spec.title=="改版" && draft.isEmpty)
                    NSApp.terminate(nil)
                }
            }
            if CommandLine.arguments.last=="reconnect",update.chat?.transcript.contains("native-stream-done")==true && update.spec.title=="改版" {_exit(107)}
            if CommandLine.arguments.last=="exercise" && update.values["light"]=="0" {_exit(105)}
            #endif
            if window==nil {
                let w=NSWindow(contentViewController:NSHostingController(rootView:PanelView(model:self)))
                w.delegate=self;w.isReleasedWhenClosed=false;w.isRestorable=false
                w.styleMask=[.closable,.titled,.resizable,.miniaturizable]
                w.setContentSize(NSSize(width:520,height:640));w.center()
                w.title="OrdinX · "+update.spec.title;window=w;w.makeKeyAndOrderFront(nil)
                NSApp.activate()
                #if PROBE
                if CommandLine.arguments.last=="send-project" {
                    edit("panel-project");submit(update.chat!)
                }
                if CommandLine.arguments.last=="direct" {
                    w.contentView?.layoutSubtreeIfNeeded()
                    edit("panel-direct");submit(update.chat!)
                }
                if CommandLine.arguments.last=="exercise" {
                    w.contentView?.layoutSubtreeIfNeeded()
                    precondition(w.isVisible && update.values["light"]=="80")
                    set("light","43")
                }
                #endif
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+(edits.pending.isEmpty ? 0.16:0.01)){self.poll()}
    }
    // Arm EOF handling before any window or application setup.
    func listen(){
        signal(SIGPIPE,SIG_IGN)
        DispatchQueue.global().async {
            while let line=readLine(){
                do{
                    guard line.utf8.count<PanelFrame.limit else{_exit(71)}
                    let update=try JSONDecoder().decode(PanelFrame?.self,from:Data(line.utf8))
                    DispatchQueue.main.async{self.accept(update)}
                }catch{_exit(71)}
            }
            // EOF must terminate even if AppKit's main thread is wedged.
            let handled=DispatchSemaphore(value:0)
            DispatchQueue.main.async{self.lost();handled.signal()}
            if handled.wait(timeout:.now()+2) == .timedOut {_exit(0)}
        }
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        let menu=NSMenu(),edit=NSMenu(title:"编辑")
        for (label,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu=edit
        NSApp.mainMenu=menu
        poll()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
struct PanelView:View {
    @ObservedObject var model:Renderer
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            if let frame=model.frame,let chat=frame.chat {
                Label(chat.destination,systemImage:"bubble.left.and.bubble.right").font(.callout.bold()).lineLimit(3)
                if chat.full {Text("完全权限已开 · 智能体可操作真实 Mac").foregroundStyle(.orange)}
                let stopHint=chat.running ? " · 停止：OX → 智能体任务":""
                Text(verbatim:model.disconnected ? "已断开 · 可从菜单栏 OX → 和我说话接回对话":chat.status+stopHint+" · 控件值可由当前模型读取").font(.caption).foregroundStyle(.secondary)
                if !model.controlNotice.isEmpty {
                    HStack {
                        Text(model.controlNotice).font(.caption).foregroundStyle(.orange)
                        Button("知道了"){model.controlNotice=""}
                    }
                }
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:16){
                        Text(verbatim:frame.spec.title).font(.title2.bold()).lineLimit(2)
                        if frame.spec.drawing != nil && !model.disconnected {
                            DrawingView(drawing:model.drawing,frame:frame,enable:model.enable).id(frame.drawingID)
                        }
                        items(frame.spec.body)
                    }.padding(6).frame(maxWidth:.infinity,alignment:.leading)
                }.disabled(model.disconnected)
                if !containsChat(frame.spec.body){conversation(chat)}
                Divider()
                composer(chat)
            }
        }.padding(18).frame(minWidth:390,minHeight:440)
    }
    func containsChat(_ list:[PanelSpec.Control])->Bool {
        list.contains{$0.type == .chat || containsChat($0.body ?? [])}
    }
    func conversation(_ chat:PanelChat)->some View {
        ScrollViewReader{proxy in
            ScrollView {
                Text(verbatim:chat.transcript.isEmpty ? "从这里发消息，试试让智能体改造上方布局。":chat.transcript)
                    .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(10)
                Color.clear.frame(height:1).id("end")
            }.onChange(of:chat.transcript,initial:true){proxy.scrollTo("end",anchor:.bottom)}
        }.frame(minWidth:130,minHeight:132,idealHeight:215,maxHeight:300)
            .background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:10))
    }
    func composer(_ chat:PanelChat)->some View {
        let stale = !model.draft.isEmpty && model.bound != chat.offer
        let long=model.draft.utf8.count>PanelSend.limit
        return VStack(alignment:.leading,spacing:8){
            TextField("输入消息 · 关窗不保留草稿",text:Binding(get:{model.draft},set:model.edit),axis:.vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder).messageKeys{model.submit(chat)}.disabled(model.sending != nil && !model.disconnected)
            HStack {
                Text(model.disconnected ? model.notice:long ? "最多 4096 字节":chat.restriction ?? model.notice)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if stale && model.sending==nil {
                    Button("确认当前目标"){model.bound=chat.offer}.disabled(model.disconnected)
                }else{
                    Button(chat.running ? "补充":"发送"){model.submit(chat)}.buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return,modifiers:.command)
                        .disabled(model.disconnected || model.sending != nil || model.draft.isEmpty || long || chat.restriction != nil)
                }
            }
        }
    }
    func items(_ list:[PanelSpec.Control])->some View {
        ForEach(list.indices,id:\.self){i in control(list[i])}
    }
    func control(_ c:PanelSpec.Control)->AnyView {
        let id=c.id ?? "",label=c.text ?? id,layout=model.frame?.layout
        let value=model.frame?.values[id] ?? ""
        switch c.type {
        case .chat:return AnyView(Group{if let chat=model.frame?.chat {conversation(chat)}})
        case .status:return AnyView(Text(verbatim:model.frame?.chat?.status ?? "").font(.callout))
        case .text:return AnyView(Text(verbatim:label).fixedSize(horizontal:false,vertical:true).textSelection(.enabled))
        case .column:return AnyView(VStack(alignment:.leading,spacing:12){items(c.body ?? [])})
        case .row:return AnyView(HStack(spacing:10){items(c.body ?? [])})
        case .dot:
            let palette:[String:Color]=["blue":.blue,"green":.green,"orange":.orange,"pink":.pink,"purple":.purple]
            let color=palette[c.color ?? ""] ?? .teal,size=CGFloat(c.size ?? 96)
            return AnyView(Circle().fill(color.gradient).frame(width:size,height:size).shadow(color:color.opacity(0.45),radius:12)
                .opacity((Double(value) ?? 100)/100).padding(14).frame(maxWidth:.infinity))
        case .slider:
            return AnyView(VStack{HStack{Text(verbatim:label);Spacer();Text(value+"%").monospacedDigit()}
                Slider(value:Binding(get:{Double(model.frame?.values[id] ?? "") ?? 0},set:{model.set(id,String(Int($0.rounded())),layout)}),in:0...100,step:1)
            })
        case .toggle:return AnyView(Toggle(label,isOn:Binding(get:{model.frame?.values[id]=="on"},set:{model.set(id,$0 ? "on":"off",layout)})))
        case .picker:return AnyView(Picker(label,selection:Binding(get:{model.frame?.values[id] ?? ""},set:{model.set(id,$0,layout)})){
            ForEach(c.options ?? [],id:\.self){Text(verbatim:$0).tag($0)}
        })
        case .button:return AnyView(Button(label){model.set(id,c.set ?? "",layout)})
        }
    }
}
@main struct PanelApp {
    @MainActor static func main(){
        let renderer=Renderer()
        renderer.listen()
        #if PROBE
        if CommandLine.arguments.last=="hang" {Thread.sleep(forTimeInterval:30)}
        #endif
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory);app.delegate=renderer
        withExtendedLifetime(renderer){app.run()}
    }
}
