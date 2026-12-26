import Foundation
import Darwin

// One registry per runtime surface (direct / foreground project). The default
// slot remains the OX menu destination. Slot names are never file paths.
@MainActor final class PanelManager {
    private var links=["main":PanelLink()]
    private var main:PanelLink {links["main"]!}
    func focusIfConnected(_ d:Desk)->Bool {main.focusIfConnected(d)}
    func openDirect(_ d:Desk)throws {try main.openDirect(d)}
    func close(){
        for link in links.values {link.close()}
        links=["main":PanelLink()]
    }
    #if PROBE
    var scenario:String {get{main.scenario} set{main.scenario=newValue}}
    var process:Process? {main.process}
    func process(_ name:String)->Process? {links[name]?.process}
    func scenario(_ name:String,_ value:String){links[name]?.scenario=value}
    func testFrame(_ name:String)->PanelFrame? {links[name]?.testFrame}
    #endif
    func handle(_ args:Object,desk:Desk,project:ProjectScope?=nil)throws->Object {
        guard let op=args["op"] as? String else{throw PanelSpec.Fault.invalid}
        var items=[Object]()
        for key in links.keys.sorted() {
            let link=links[key]!
            if var row=link.summary(desk) {
                row["slot"]=key;items.append(row)
            }else if key != "main" {links.removeValue(forKey:key)}
        }
        if op=="panel_windows" {return ["items":items,"limit":6]}
        guard let key=(args["slot"] ?? "main") as? String,(1...48).contains(key.utf8.count),
              !key.contains(where:{$0.isWhitespace || $0.isNewline}),
              key.rangeOfCharacter(from:.controlCharacters)==nil else{throw Problem("面板 slot 应为 1–48 字节，无空格或控制字符。")}
        let existing=links[key]
        if existing==nil && links.count>=6 && (op=="panel_show" || op=="panel_restore") {
            throw Problem("已满：main 和五个额外位置。请先核对 panel_windows。")
        }
        let link=existing ?? PanelLink()
        var result=try link.handle(args,desk:desk,project:project)
        if op=="panel_export" {return result}
        if op=="panel_delete" && key != "main" {links.removeValue(forKey:key)}
        else if existing==nil && result["queued"] as? Bool==true {links[key]=link}
        result["slot"]=key
        return result
    }
}

@MainActor final class PanelLink {
    private var stoppedID:UUID?
    func summary(_ d:Desk)->Object? {
        if child?.isRunning==false {park()}
        if let session,!session.owns(d) {close()}
        if let (binding,spec,_)=bookmark {
            guard binding.owns(d),let stoppedID else{close();return nil}
            return ["open":false,"id":stoppedID.uuidString,"title":spec.title]
        }
        guard let frame else{return nil}
        var row:Object=["open":true,"id":frame.revision.uuidString,"title":frame.spec.title,"rendered":seen==frame.revision]
        if frame.spec.drawing != nil {row["drawingStatus"]=seen==frame.revision ? drawingStatus:"pending"}
        return row
    }
    private func park(){
        guard let session,let frame,session.valid else{close();return}
        session.retire()
        let saved=(session,frame.spec,frame.values)
        close();bookmark=saved;stoppedID=UUID()
    }
    private var session:PanelSession?
    private var focus=false
    private var previous:PanelChat?
    // A stopped slot can be reopened within this host lifetime. Never
    // retain an event, draft, offer, transcript or receipt in this bookmark.
    private var bookmark:(PanelSession,PanelSpec,[String:String])?
    func focusIfConnected(_ d:Desk)->Bool {
        guard child?.isRunning==true,session?.owns(d)==true else{return false}
        focus=true;return true
    }
    func openDirect(_ d:Desk)throws {
        if focusIfConnected(d){return}
        if child?.isRunning==false {park()}
        if let (binding,layout,values)=bookmark,binding.owns(d) {
            let next=try PanelSession(d)
            try launch();session=next;frame=PanelFrame(spec:layout,values:values);bookmark=nil
            return
        }
        bookmark=nil
        let spec:Object=["title":"和我一起设计","body":[["type":"chat"]]]
        _=try handle(["op":"panel_show","input":spec],desk:d)
    }
    private var frame:PanelFrame?
    private var drawingStatus="pending"
    private var seen:UUID?
    private var child:Process?
    private var pump:Task<Void,Never>?
    private var response:Task<Void,Never>?
    private var reader:FileHandle?,writer:FileHandle?
    private var input=Data(),output=Data()
    #if PROBE
    var process:Process? {child}
    var testFrame:PanelFrame? {frame}
    var scenario=""
    #endif
    func close(){
        pump?.cancel();pump=nil
        response?.cancel();response=nil
        try? writer?.close();try? reader?.close()
        reader=nil;writer=nil;input=Data();output=Data()
        bookmark=nil;stoppedID=nil;session=nil;frame=nil;seen=nil;focus=false;previous=nil
        child=nil
    }
    func handle(_ args:Object,desk:Desk,project:ProjectScope?=nil)throws->Object {
        guard let op=args["op"] as? String else{throw PanelSpec.Fault.invalid}
        let row=summary(desk)
        if op=="panel_read" {
            guard let row,let spec=frame?.spec ?? bookmark?.1 else{return ["open":false]}
            var result=row
            result["values"]=frame?.values ?? bookmark?.2
            result["spec"]=try object(JSONEncoder().encode(spec))
            return result
        }
        let revision=row?["id"] as? String
        guard args["id"] as? String == revision
        else{throw Problem("面板已改变，请先 panel_read 核对。")}
        if op=="panel_close" || op=="panel_delete" {
            guard revision != nil else{throw Problem("没有这个面板。")}
            if op=="panel_delete" {close();return ["open":false,"deleted":true]}
            if frame != nil {park()}
            return summary(desk) ?? ["open":false]
        }
        if op=="panel_focus",let revision,focusIfConnected(desk) {
            return ["queued":true,"id":revision]
        }
        if op=="panel_restart" || op=="panel_focus" {
            guard let spec=frame?.spec ?? bookmark?.1,let values=frame?.values ?? bookmark?.2 else{throw Problem("没有这个面板。")}
            let binding=try PanelSession(desk,project:project)
            // launch() changes the live connection only after process.run succeeds.
            try launch();session=binding
            let next=PanelFrame(spec:spec,values:values)
            frame=next
            return ["queued":true,"id":next.revision.uuidString,"values":values]
        }
        if op=="panel_export" {
            guard let spec=frame?.spec ?? bookmark?.1 else{throw Problem("请先打开面板。") }
            var layout=try object(JSONEncoder().encode(spec))
            if args["values"] as? Bool==true {layout["values"]=frame?.values ?? bookmark?.2}
            guard try encoded(layout).count<=16384 else{throw PanelSpec.Fault.invalid}
            return layout
        }
        let restore=op=="panel_restore"
        guard op=="panel_show" || restore,let data=args["input"] as? Object,try encoded(data).count<=16384 else{throw Problem("请提供不超过 16 KiB 的面板。")}
        let spec:PanelSpec
        if !restore,data["body"]==nil,let current=frame?.spec ?? bookmark?.1 {
            guard !data.isEmpty,data.keys.allSatisfy({["title","values"].contains($0)}) else{throw PanelSpec.Fault.invalid}
            var patched=current
            if let title=data["title"] {
                guard let value=title as? String else{throw PanelSpec.Fault.invalid}
                patched.title=value
            }
            spec=patched
        }else{
            // Check tree depth before recursive Codable construction on the host.
            func check(_ list:Any?,_ depth:Int)throws {
                guard depth<=5,let rows=list as? [Object],rows.count<=64 else{throw PanelSpec.Fault.invalid}
                for row in rows {
                    guard row.keys.allSatisfy({["type","text","id","options","set","color","size","body"].contains($0)}) else{throw PanelSpec.Fault.invalid}
                    if let children=row["body"] {try check(children,depth+1)}
                }
            }
            guard data.keys.allSatisfy({["title","body","values","drawing"].contains($0)}) else{throw PanelSpec.Fault.invalid}
            try check(data["body"],1)
            spec=try JSONDecoder().decode(PanelSpec.self,from:encoded(data))
        }
        let fields=try spec.domains()
        guard let changes=(data["values"] ?? [String:String]()) as? [String:String],changes.keys.allSatisfy({fields[$0] != nil}) else{throw PanelSpec.Fault.invalid}
        let previousBindings=(frame?.spec ?? bookmark?.1)?.bindings
        let bindings=spec.bindings
        var values=[String:String]()
        for (key,domain) in fields {
            let value=changes[key] ?? (restore || previousBindings?[key] != bindings[key] ? nil:(frame?.values ?? bookmark?.2)?[key]) ?? domain.initial
            guard domain.accepts(value) else{throw PanelSpec.Fault.invalid}
            values[key]=value
        }
        var next=PanelFrame(spec:spec,values:values)
        if !restore,let frame,previousBindings==bindings {
            next.layout=frame.layout
            // Script changes end local consent, not unrelated native edits.
            if (frame.spec.drawing ?? "").utf8.elementsEqual((spec.drawing ?? "").utf8) {next.drawingID=frame.drawingID}
        }
        guard try JSONEncoder().encode(next).count<32768 else{throw PanelSpec.Fault.invalid}
        if child==nil {
            let binding=try PanelSession(desk,project:project)
            try launch();session=binding;bookmark=nil
        }
        if restore {focus=true}
        frame=next
        return ["queued":true,"id":next.revision.uuidString,"values":values]
    }
    private func launch()throws {
        let process=Process(),commands=Pipe(),frames=Pipe()
        process.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ox-panel")
        process.environment=["PATH":"/usr/bin:/bin"]
        process.standardInput=frames;process.standardOutput=commands;process.standardError=FileHandle.nullDevice
        #if PROBE
        process.arguments=[scenario]
        #endif
        let tx=frames.fileHandleForWriting,rx=commands.fileHandleForReading
        guard fcntl(tx.fileDescriptor,F_SETNOSIGPIPE,1)==0,fcntl(tx.fileDescriptor,F_SETFL,O_NONBLOCK)==0,
              fcntl(rx.fileDescriptor,F_SETFL,O_NONBLOCK)==0 else{throw Problem("无法连接面板。")}
        try process.run()
        close()
        child=process;reader=rx;writer=tx
        pump=Task{[weak self] in
            var deadline=ContinuousClock.now.advanced(by:.seconds(10))
            while !Task.isCancelled {
                guard let self,self.child===process else{return}
                guard process.isRunning else{self.park();return}
                guard self.session?.valid==true else{self.close();return}
                guard ContinuousClock.now<deadline else{self.park();return}
                do {if try self.step(){deadline=ContinuousClock.now.advanced(by:.seconds(10))}}
                catch{self.park();return}
                try? await Task.sleep(for:.milliseconds(20))
            }
        }
    }
    private func step()throws->Bool {
        let bad=PanelSpec.Fault.invalid
        guard let reader,let writer,let session,frame != nil else{throw bad}
        if response != nil {return false}
        if output.isEmpty {
            var bytes=[UInt8](repeating:0,count:8192)
            let n=Darwin.read(reader.fileDescriptor,&bytes,bytes.count)
            if n<0 && (errno==EAGAIN || errno==EINTR){return false}
            if n==0 {return false}
            guard n>0,input.count+n<=32768 else{throw bad}
            input.append(contentsOf:bytes.prefix(n))
            guard let end=input.firstIndex(of:10) else{return true}
            guard end==input.count-1 else{throw bad}
            let poll=try JSONDecoder().decode(PanelPoll.self,from:input)
            guard poll.version==2,poll.send==nil || poll.id==nil else{throw bad}
            input=Data();seen=poll.seen
            drawingStatus=poll.drawingStatus ?? "pending"
            response=Task{[weak self] in
                do {
                    try await session.checkLocation()
                    guard !Task.isCancelled else{return}
                    let ack:PanelAck?
                    if let event=poll.send {ack=try session.send(event)}else{ack=nil}
                    guard let self,self.session===session,!Task.isCancelled else{return}
                    try self.respond(poll,ack,session)
                    self.response=nil
                }catch{if self?.session===session {self?.close()}}
            }
            return true
        }
        let n=output.withUnsafeBytes{Darwin.write(writer.fileDescriptor,$0.baseAddress,$0.count)}
        if n<0 && (errno==EAGAIN || errno==EINTR){return false}
        guard n>0 else{throw bad}
        output.removeFirst(n);return true
    }
    private func respond(_ poll:PanelPoll,_ ack:PanelAck?,_ session:PanelSession)throws {
        guard var current=frame else{throw PanelSpec.Fault.invalid}
        try current.apply(poll)
        if current.revision != frame?.revision {
            frame=current;frame?.editConflict=nil
        }
        // Chat deltas and acknowledgements never invalidate a tool revision.
        current.ack=ack
        current.chat=try session.snapshot()
        current.focus=focus
        let unchanged=seen==current.revision && previous==current.chat && !focus && ack==nil
        previous=current.chat;focus=false
        output = unchanged ? Data("null".utf8):try JSONEncoder().encode(current)
        output.append(10)
        guard output.count<=PanelFrame.limit else{throw PanelSpec.Fault.invalid}
    }
}
