import SwiftUI
import WebKit

@MainActor func settle(_ d:Desk) async throws{
    while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
    if let error=d.error{throw Problem(error)}
}

@MainActor func verifyWork(_ path:URL,port:String,reopen:Bool)async throws{
    let d=Desk()
    let rooms=Rooms(d)
    defer{withExtendedLifetime(rooms){}}
    let model=Provider(address:"http://127.0.0.1:"+port,model:"fixture",key:"synthetic-test-value")
    if reopen {
        d.boot()
        precondition(d.text=="我的标题\n选项二\n手改报价" && d.goal=="明天再说")
        precondition(d.messages.contains{$0.who=="我已取用" && $0.citation?.text=="选项二"})
        guard let source=d.messages.first(where:{$0.result?.id==3})?.result else{throw Problem("candidate provenance missing")}
        precondition(source.inputVersion==2 && source.goal=="试两种讲法" && source.model=="fixture")
        d.provider=model
        d.goal="核对昨天的选择"
        d.send();try await settle(d)
        precondition(d.messages.last?.body=="依据已核对")
        print("reopened with original excerpt, source and draft")
        return
    }
    try d.load(path)
    d.provider=model
    d.browse(d.selected,name:"draft.txt");try await d.waitForBrowse()
    d.text="我的标题\n原句"
    d.selection=TextSelection(range:d.text.range(of:"原句")!)
    d.quoteSelection()
    d.goal="只问这一段"
    d.send();try await settle(d)
    precondition(d.text=="我的标题\n原句" && d.base==0 && d.dirty)
    d.saveFile();try await settle(d)
    precondition(d.base==2)
    d.goal="试两种讲法"
    d.send()
    precondition(d.locked)
    d.text="我的标题\n手改句"
    try await d.blank(false)
    let other=rooms.active
    precondition(other !== d && d.locked && other.root==nil)
    other.goal="另聊一件事"
    other.send();try await settle(other)
    precondition(other.messages.last?.body=="另一件事的答复")
    try await settle(d)
    precondition(rooms.active===other && d.hasUpdate && d.base==2)
    precondition(!other.messages.contains{$0.body.contains("讲法")})
    try await other.visit(path)
    precondition(rooms.active===d && d.text=="我的标题\n手改句" && d.dirty)
    guard let candidate=d.candidate else{throw Problem("missing proposal")}
    precondition(candidate.id==3 && candidate.parent==2)
    d.openResult(candidate)
    precondition(d.reviewing?.id==3)
    let file=try String(contentsOf:candidate.files.appendingPathComponent("draft.txt"),encoding:.utf8)
    let span=file.range(of:"选项二")!
    let fragment=Excerpt(name:"draft.txt",version:candidate.id,text:String(file[span]),offset:NSRange(span,in:file).location)
    d.selection=TextSelection(range:d.text.range(of:"手改句")!)
    d.insert(fragment)
    precondition(d.text=="我的标题\n选项二")
    d.saveFile();try await settle(d)
    precondition(d.base==4 && d.text=="我的标题\n选项二")
    let bad=try? Core.call(["desktop",path.path],["op":"adopt","base":4,"from":3])
    precondition(bad==nil)
    print("parallel turn, unsaved edit, partial take, stale adoption passed")
    d.browse(3);try await d.waitForBrowse()
    d.browse(d.selected,name:"choices.html");try await d.waitForBrowse()
    let page=PageChoice()
    let host=NSHostingView(rootView:Presentation(html:d.text,choice:page))
    let win=NSWindow(contentRect:NSRect(x:0,y:0,width:720,height:480),styleMask:[.borderless],backing:.buffered,defer:false)
    win.contentView=host
    host.layoutSubtreeIfNeeded()
    for _ in 0..<100 {
        if page.web?.isLoading==false{break}
        try await Task.sleep(nanoseconds:30_000_000)
    }
    guard let web=page.web else{throw Problem("missing preview")}
    let clicked=try await web.evaluateJavaScript("document.querySelectorAll('input')[1].click();document.querySelectorAll('input')[1].checked")
    precondition(clicked as? Bool==true)
    let value=try await page.read()
    precondition(value=="先提问题" && d.citation==nil)
    let item=d.preparePage(value,name:d.filename,version:d.selected)
    d.acceptPage(item)
    precondition(d.citation?.text==value && d.engine==nil)
    d.goal="按我选的来"
    d.send();try await settle(d)
    precondition(d.messages.last?.body=="已收到页面选项" && d.base==4)
    win.contentView=nil
    print("WebKit checked option transferred only on user confirmation")
    d.browse(d.base);try await d.waitForBrowse()
    d.goal="请给两份报价"
    d.send()
    while d.locked && d.attempts==0 {try await Task.sleep(nanoseconds:10_000_000)}
    d.text="我的标题\n选项二\n手改报价"
    d.saveFile()
    while d.busy {try await Task.sleep(nanoseconds:10_000_000)}
    precondition(d.locked && d.base==7)
    try await settle(d)
    precondition(d.base==7 && d.candidate?.id==6 && d.text.hasSuffix("手改报价"))
    let ui=NSHostingView(rootView:RoomWindow(rooms:rooms))
    ui.frame=NSRect(x:0,y:0,width:1180,height:760)
    ui.layoutSubtreeIfNeeded()
    if let bitmap=ui.bitmapImageRepForCachingDisplay(in:ui.bounds){
        ui.cacheDisplay(in:ui.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:CommandLine.arguments[3]))
    }
    d.goal="明天再说"
    try d.remember()
    print("model-first quotation does not replace current files")
}
