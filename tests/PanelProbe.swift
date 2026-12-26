import SwiftUI
import WebKit

@MainActor func checkPanels() async throws {
    let fm=FileManager.default
    guard let path=ProcessInfo.processInfo.environment["ORDINX_TEST_STORAGE"],
          path.hasPrefix("/"),
          URL(fileURLWithPath:path).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath:NSHomeDirectory()).resolvingSymlinksInPath().appendingPathComponent("storage").path else{throw Problem("请使用隔离测试目录")}
    let home=URL(fileURLWithPath:path).appendingPathComponent("panels")
    try fm.createDirectory(at:home,withIntermediateDirectories:true)
    let d=Desk()
    d.alternateStorage=home
    d.root=home
    d.versions=[Version(id:0,state:"imported",files:home,parent:0,changes:[:])]
    for name in ["alpha","beta"]{
        let file=name+".html"
        try ("<main>"+name+"</main><input>").write(to:home.appendingPathComponent(file),atomically:true,encoding:.utf8)
        d.files.append(file)
        d.workspaceShortcuts.append(WorkspaceShortcut(title:name,project:home.path,version:0,file:file))
    }
    let sample="## 第一个问题\n\n一段**加粗**的中文。\n\n|材料|结果|\n|---|---|\n|A|确认|\n\n~~~\nlet answer = 42\n~~~"
    for i in 0..<18{
        d.messages.append(Line("我","第 \(i) 次提问"))
        d.messages.append(Line("OrdinX",sample))
    }
    let host=NSHostingView(rootView:Surface().environmentObject(d))
    let win=NSWindow(contentRect:NSRect(x:0,y:0,width:1250,height:760),styleMask:[.borderless],backing:.buffered,defer:false)
    win.contentView=host
    defer{d.persistence?.cancel();withExtendedLifetime(win){}}
    func walk(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{walk($0)}}
    func settleLayout(_ ms:Int=160)async throws{
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(ms))
        host.layoutSubtreeIfNeeded()
    }
    func texts()->[NSTextView]{
        walk(host).compactMap{$0 as? NSTextView}.filter{view in
            guard !view.isEditable,!view.isHiddenOrHasHiddenAncestor,!view.visibleRect.isEmpty,!view.string.isEmpty else{return false}
            return view.convert(view.bounds,to:host).intersects(host.bounds)
        }
    }
    try await settleLayout(300)
    guard let scroll=walk(host).compactMap({$0 as? NSScrollView}).max(by:{($0.documentView?.frame.height ?? 0)<($1.documentView?.frame.height ?? 0)}),let doc=scroll.documentView else{throw Problem("missing transcript")}
    func gap()->CGFloat{doc.bounds.height-scroll.documentVisibleRect.maxY}
    guard let code=texts().first(where:{$0.string.contains("let answer")}),code.frame.width>70,code.frame.height<65 else{throw Problem("code layout")}
    var raw=""
    for i in 0..<40{
        let part="第 \(i) 组\n\n~~~\nlet answer = 42\n~~~\n\n"
        raw+=part
        for character in part {d.stream.append(String(character))}
        try await settleLayout(53)
        guard !texts().isEmpty else{throw Problem("blank stream at \(i)")}
        if i==6 {
            guard let live=texts().first(where:{$0.string.hasPrefix("第 0 组")}) else{throw Problem("missing live reply")}
            live.setSelectedRange(NSRange(location:1,length:3))
        }
        if i==7 {
            guard texts().contains(where:{$0.string.hasPrefix("第 0 组") && $0.selectedRange().length==3}) else{throw Problem("stream selection")}
        }
    }
    try await settleLayout()
    print("stream gap",gap(),"characters",raw.count)
    guard d.stream.text==raw,abs(gap())<4 else{throw Problem("stream did not follow")}
    d.messages.append(Line("OrdinX",raw));d.stream.replace("")
    try await settleLayout(300)
    print("settled gap",gap())
    guard abs(gap())<4,!texts().isEmpty else{throw Problem("final did not follow")}
    let clip=scroll.contentView
    func moveUp(){
        NotificationCenter.default.post(name:NSScrollView.willStartLiveScrollNotification,object:scroll)
        clip.scroll(to:NSPoint(x:0,y:max(0,clip.bounds.minY-440)))
        scroll.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name:NSScrollView.didEndLiveScrollNotification,object:scroll)
    }
    moveUp()
    try await settleLayout()
    let y=clip.bounds.minY
    d.stream.append(String(repeating:"还有新的消息\n",count:50))
    try await settleLayout(300)
    print("manual delta",clip.bounds.minY-y,"distance to end",gap())
    guard abs(clip.bounds.minY-y)<3,gap()>400 else{throw Problem("new text interrupted reading")}
    let before=clip.bounds.minY
    d.personalSpaceOpen=true
    try await settleLayout()
    d.personalSpaceOpen=false
    try await settleLayout()
    guard walk(host).contains(where:{$0===scroll}),abs(clip.bounds.minY-before)<3 else{throw Problem("reading position lost")}
    let a=d.workspaceShortcuts[0], b=d.workspaceShortcuts[1]
    func page(_ expected:String)async throws->WKWebView{
        for _ in 0..<40{
            try await settleLayout(35)
            if let w=walk(host).compactMap({$0 as? WKWebView}).first,
               let result=try? await w.evaluateJavaScript("document.querySelector('main').innerText") as? String,result==expected{return w}
        }
        throw Problem("wrong workspace "+expected)
    }
    try d.openWorkspace(a)
    let web=try await page("alpha")
    let width=web.bounds.width
    _=try await web.evaluateJavaScript("document.querySelector('input').value='edited'")
    d.workspaceOnRight=true
    try await settleLayout(220)
    let side=try await page("alpha")
    let value=try await side.evaluateJavaScript("document.querySelector('input').value")
    print("full -> side",width,side.bounds.width,"retained",side===web,value as Any)
    guard width>side.bounds.width,web===side,value as? String=="edited" else{throw Problem("lost workspace")}
    try d.openWorkspace(b,side:true)
    _=try await page("beta")
    d.returnToChat()
    try await settleLayout()
    guard !texts().isEmpty,d.workspace==nil else{throw Problem("blank after return")}
    print("panel round trip passed")
    d.stream.replace("")
    var mixed=[Line]()
    for i in 0..<175{
        mixed.append(Line("我","测试提问 \(i)"))
        let body=i%13==0 ? String(repeating:sample+"\n\n",count:7):"第 \(i) 次回答"
        mixed.append(Line("OrdinX",body+(i==174 ? "\n\nTAIL_350_VISIBLE":"")))
    }
    d.messages=mixed
    NotificationCenter.default.post(name:Notification.Name("OrdinX.testLatest"),object:d.stream)
    try await settleLayout(300)
    func lastTextVisible(_ marker:String)->Bool{
        for view in texts() where view.string.contains(marker) {
            guard let container=view.textContainer,let manager=view.layoutManager else{continue}
            let range=(view.string as NSString).range(of:marker)
            let glyphs=manager.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
            let rect=manager.boundingRect(forGlyphRange:glyphs,in:container)
            if !rect.isEmpty && view.convert(rect,to:doc).intersects(scroll.documentVisibleRect){return true}
        }
        return false
    }
    func jump(_ percent:CGFloat,_ marker:String)async throws{
        NotificationCenter.default.post(name:NSScrollView.willStartLiveScrollNotification,object:scroll)
        clip.scroll(to:NSPoint(x:0,y:(doc.bounds.height-clip.bounds.height)*percent))
        scroll.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name:NSScrollView.didEndLiveScrollNotification,object:scroll)
        try await settleLayout(110)
        print("pre jump",percent,marker,"gap",gap(),"visible",lastTextVisible(marker));fflush(stdout)
        guard !lastTextVisible(marker) else{throw Problem("没有离开末条消息")}
        NotificationCenter.default.post(name:Notification.Name("OrdinX.testLatest"),object:d.stream)
        try await settleLayout(180)
        guard lastTextVisible(marker) else{throw Problem("回到最新后未显示末尾文字 \(percent), gap \(gap())")}
    }
    for size in [NSSize(width:1250,height:760),NSSize(width:995,height:690),NSSize(width:1460,height:910)]{
        win.setContentSize(size)
        try await settleLayout()
        for from:CGFloat in [0,0.1,0.59,0.88,0.25,0.60]{try await jump(from,"TAIL_350_VISIBLE")}
    }
    d.stream.append(String(repeating:"新的回复\n",count:100)+"LIVE_END")
    try await settleLayout()
    try await jump(0.4,"LIVE_END")
    d.stream.append("\nLIVE_NEXT")
    try await settleLayout()
    guard lastTextVisible("LIVE_NEXT") else{throw Problem("jump did not resume follow")}
    d.messages.append(Line("OrdinX",d.stream.text+"\n\nFORMATTED_END"))
    d.stream.replace("")
    try await settleLayout(230)
    guard lastTextVisible("FORMATTED_END") else{throw Problem("lost formatted end")}
    print("18 long-history jumps + live jump, continuation and formatted end visible")
}
