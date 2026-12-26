import SwiftUI
import WebKit

@MainActor func verifyShelf(_ path:URL,port:String,phase:String,screen:String)async throws {
    let d=Desk()
    let rooms=Rooms(d)
    defer{withExtendedLifetime(rooms){}}
    let endpoint="http://127.0.0.1:"+port
    d.provider=Provider(address:endpoint,model:phase=="make" ? "creator":"reader",key:"synthetic-test-value")
    if phase=="make"{
        try d.load(path)
        d.goal="create an interactive workspace"
        d.send();try await settle(d)
        guard let proposal=d.candidate else{throw Problem("no page")}
        try d.pinWorkspace(proposal,name:"studio.html",title:"试讲空间")
        precondition(d.currentWorkspaces.count==1 && d.currentWorkspaces[0].title=="试讲空间")
        try d.openWorkspace(d.currentWorkspaces[0])
        precondition(d.workspaceFull && d.workspace?.file=="studio.html" && d.base==0)
        try d.openWorkspace(d.currentWorkspaces[0],side:true)
        precondition(d.workspaceOnRight && !d.workspaceFull)
        let reopened=Desk()
        try reopened.load(path)
        precondition(reopened.currentWorkspaces==d.currentWorkspaces)
        d.browse(proposal.id);try await d.waitForBrowse()
        d.browse(d.selected,name:"studio.html");try await d.waitForBrowse()
        precondition(d.preview)
        try d.renameWorkspace(d.currentWorkspaces[0],title:"改名后的试讲")
        precondition(d.currentWorkspaces.first?.title=="改名后的试讲")
        try d.removeWorkspace(d.currentWorkspaces[0])
        precondition(d.currentWorkspaces.isEmpty)
        precondition(d.text.contains("ordinx:restore"))
    }
    let shelf=d.shelf
    let page=PageChoice()
    let entry=try shelf.heads().first{$0.kind == .page}
    let count=try shelf.heads().count
    precondition(count==(phase=="make" ? 0:3))
    print("isolated collection head count",count)
    let html=entry?.body ?? d.text
    let host=NSHostingView(rootView:Presentation(html:html,choice:page,saved:entry?.pageState))
    let win=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:410),styleMask:[.borderless],backing:.buffered,defer:false)
    win.contentView=host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(nanoseconds:450_000_000)
    guard let web=page.web else{throw Problem("missing WebKit")}
    if phase=="make"{
        _=try await web.evaluateJavaScript("document.querySelector('input').click();document.querySelector('select').selectedIndex=1;document.querySelector('button').click();true")
        let snapshot=try await page.snapshot()
        precondition(snapshot.contains("beta") && !snapshot.contains("PRIVATE"))
        let pageItem=try shelf.save(Kept(kind:.page,title:"两种开场",body:d.text,origin:"讲稿 · v1",pageState:snapshot))
        let decision=try shelf.save(Kept(kind:.decision,title:"分享范围",body:"只供内部试讲",origin:"我"))
        _=try shelf.save(Kept(kind:.text,title:"私人笔记",body:"PRIVATE-TEXT",origin:"我"))
        precondition(pageItem.revision==1 && decision.revision==1)
        try d.remember()
        print("independent page, owner decision and note saved")
        return
    }
    guard var kept=entry,var rule=try shelf.heads().first(where:{$0.kind == .decision}) else{throw Problem("no saved items")}
    let restored=try await web.evaluateJavaScript("document.querySelector('input').checked && document.querySelector('select').selectedIndex===1 && document.querySelector('output').textContent==='beta'")
    precondition(restored as? Bool==true && page.failure==nil)
    let value=try await page.read()
    precondition(value.contains("方案二") && value.contains("周末"))
    try d.useSavedSelection(kept,value:value)
    precondition(d.citation?.kept==kept.address && d.engine==nil)
    d.citation=nil
    _=try await web.evaluateJavaScript("document.querySelector('input').click();true")
    kept.pageState=try await page.snapshot()
    kept=try shelf.save(kept)
    precondition(kept.revision==2)
    try d.queue(kept)
    try d.queue(rule)
    let selectedAccount=d.provider
    d.provider.model="different"
    do{_=try d.sharedMaterial();throw Problem("unexpected grant")}catch{precondition(error.localizedDescription.contains("模型或接口"))}
    d.provider=selectedAccount
    d.goal="review from a new conversation"
    d.send();try await settle(d)
    precondition(d.messages.last?.body=="read the saved page and decision" && d.shares.isEmpty)
    try d.remember()
    let events=try Activity.load(d.recent).0
    guard let record=events.first else{throw Problem("missing receipt")}
    precondition(record.offered.count==2 && record.opened.count==2)
    try d.queue(rule)
    let old=rule
    rule.retired=true
    rule=try shelf.save(rule)
    let stale=try? shelf.save(old)
    precondition(stale==nil && rule.revision==2)
    d.goal="never send this"
    d.send()
    precondition(d.engine==nil && d.error?.contains("撤回")==true)
    d.shares=[]
    d.error=nil
    d.goal="another turn"
    d.send();try await settle(d)
    precondition(d.messages.last?.body=="no shelf tool now")
    var racing=try shelf.save(Kept(kind:.decision,title:"试讲前提",body:"WITHDRAW-ME",origin:"我"))
    try d.queue(racing)
    d.goal="revoke before read"
    d.send()
    while d.engine != nil && !d.phase.hasPrefix("等待") {try await Task.sleep(nanoseconds:10_000_000)}
    precondition(d.engine != nil)
    racing.retired=true
    try shelf.save(racing)
    try await settle(d)
    precondition(d.messages.last?.body=="revocation verified")
    try d.remember()
    let facts=try Activity.load(d.recent).0
    precondition(facts.contains{$0.title=="revoke before read" && $0.offered.count==1 && $0.opened.isEmpty})
    print("in-flight revocation blocked before read")
    var replacement=Kept(kind:.page,title:"同名也单独保留",body:kept.body+"<!-- v3 -->",origin:"另一段对话 · v4",pageState:kept.pageState)
    replacement=try shelf.newVersion(replacement,of:kept)
    let next=try shelf.save(replacement)
    let revisions=try shelf.all().filter{$0.id==kept.id}
    precondition(next.revision==3 && next.title==kept.title && revisions.count==3 && revisions.contains(kept))
    let view=NSHostingView(rootView:PersonalSpacePanel().environmentObject(d))
    let boardWin=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:565),styleMask:[.borderless],backing:.buffered,defer:false)
    boardWin.contentView=view
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(nanoseconds:480_000_000)
    if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds){
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:screen))
    }
    print("different model, no original project, web state, revision, stale grant and read receipts passed")
}
