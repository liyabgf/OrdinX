import SwiftUI

// Hold specific boundaries, not a stopwatch race against local disk speed.
@MainActor func verifyProjectIO(_ host:OwnerHost,_ event:Notification,_ controls:()->Void)async throws {
    let runtime=host.rooms,link=host.projectLink
    let folder=runtime.active.storage,index=folder.appendingPathComponent("library.json")
    let source=folder.appendingPathComponent("origin"),url=folder.appendingPathComponent("project")
    let fm=FileManager.default
    func wait(_ condition:()->Bool)async throws {
        for _ in 0..<400 {
            if condition(){return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Problem("Project I/O probe timed out")
    }
    func stored()throws->Library {try JSONDecoder().decode(Library.self,from:Data(contentsOf:index))}
    func drainWrites()async throws {try await ProjectIO.run(ProjectIO.writes){_ in ()}}
    try fm.createDirectory(at:source,withIntermediateDirectories:false)
    try Data("before".utf8).write(to:source.appendingPathComponent("a.txt"))
    try Data("甲乙丙".utf8).write(to:source.appendingPathComponent("b.txt"))
    _=try Core.call(["init",source.path,url.path])
    let place=Place(path:url.path,title:"Fixture",file:"b.txt",base:0,version:0,pane:Pane.split.rawValue,
                    input:"",range:[1,1],citation:nil,location:try AgentLocation(url))
    let seed=Library(places:[place],address:"",model:"",streaming:false)
    try JSONEncoder().encode(seed).write(to:index)
    let reads=ProjectIO.reads,writes=ProjectIO.writes
    defer{reads.isSuspended=false;writes.isSuspended=false;host.applicationWillTerminate(event)}
    reads.isSuspended=true
    host.applicationDidFinishLaunching(event)
    try await wait{reads.operationCount>0}
    let boot=host.projectLoad!
    controls()
    host.cancelLoad()
    await boot.value
    precondition(!runtime.projectsLoaded && !link.connected && runtime.active.recent.isEmpty)
    precondition(runtime.mode == .safe && runtime.space.loop==nil)
    reads.isSuspended=false
    // Cancelling the initial catalogue suspends all entry surfaces equally.
    try runtime.resume()
    host.openProjectWindow()
    await host.projectLoad?.value
    try await wait{link.lastFrame != nil}
    host.disconnectProject()
    let original=runtime.active
    precondition(original.filename=="b.txt" && original.text=="甲乙丙" && original.hasSelection)
    print("controls and cancellation before catalogue load; restored selected file and UTF-16 range")

    // Simulate a worker already blocked inside an uninterruptible read.
    let job=ProjectJob(),entered=DispatchSemaphore(value:0),release=DispatchSemaphore(value:0)
    let blocked=Task {try await ProjectIO.run(job:job){_ in
        dispatchPrecondition(condition:.notOnQueue(.main))
        entered.signal();release.wait();return 42
    }}
    try await wait{entered.wait(timeout:.now()) == .success}
    job.cancel()
    do{_=try await blocked.value;preconditionFailure()}catch is CancellationError {}
    release.signal()
    try await wait{reads.operationCount==0}
    print("cancelled waiter returned before blocked worker, late completion discarded")

    // A real independent window starts reading, disconnects and is replaced.
    try await runtime.change()
    let blank=runtime.active
    let activation=runtime.activation
    link.scenario="slow-open"
    reads.isSuspended=true
    host.openProjectWindow()
    try await wait{runtime.navigation != nil && reads.operationCount>0}
    controls()
    host.disconnectProject()
    try await wait{runtime.navigation==nil}
    link.scenario="interleave"
    host.openProjectWindow()
    try await wait{link.lastFrame != nil}
    let replacement=link.child!
    reads.isSuspended=false
    try await wait{reads.operationCount==0}
    precondition(link.connected && link.child===replacement && link.lastFrame?.page==activation && runtime.active===blank)
    host.disconnectProject()
    print("disconnect during open cannot switch or answer the replacement connection")

    // Supersede one navigation with another while the reader is unavailable.
    reads.isSuspended=true
    let old=Task {try await runtime.change(to:url)}
    try await wait{runtime.navigation != nil && reads.operationCount>0}
    try await runtime.change()
    let current=runtime.active
    do{try await old.value;preconditionFailure()}catch is CancellationError {}
    reads.isSuspended=false
    try await wait{reads.operationCount==0}
    precondition(current !== blank && current.root==nil && current===runtime.active)

    // Stop right before staging. New Classic input and a newer synchronous
    // flush win over a stale save, including on disk.
    let channel=try ProjectChannel(runtime)
    let offer=try await channel.respond(ProjectPoll()).offer
    try await drainWrites()
    writes.isSuspended=true
    let pending=Task {try await channel.respond(ProjectPoll(command:.init(offer:offer,operation:.save("obsolete"))))}
    try await wait{writes.operationCount>0}
    controls()
    current.editProjectText("newer")
    try current.remember()
    writes.isSuspended=false
    let stale=try await pending.value
    let saved=try stored()
    precondition(stale.ack == .rejected && saved.unsent=="newer" && current.goal=="newer" && current.windowInput==nil)
    print("superseded navigation discarded; control windows and newer Classic flush win over delayed save")

    try await drainWrites()
    writes.isSuspended=true
    let switching=Task {try await runtime.change(to:url)}
    try await wait{writes.operationCount>0}
    let moved=folder.appendingPathComponent("moved")
    try fm.moveItem(at:url,to:moved);try fm.copyItem(at:moved,to:url)
    writes.isSuspended=false
    do{try await switching.value;preconditionFailure()}catch is Problem {}
    let unchanged=try stored()
    precondition(unchanged==saved && runtime.active===current)
    try fm.removeItem(at:url);try fm.moveItem(at:moved,to:url)
    // An in-place edit leaves the lock and folder identities unchanged.
    // It must still invalidate a snapshot waiting on the library writer.
    try await drainWrites()
    writes.isSuspended=true
    let beforeEdit=Task {try await runtime.change(to:url)}
    try await wait{writes.operationCount>0}
    _=try Core.call(["desktop",url.path],["op":"edit","base":0,"name":"a.txt","text":"after"])
    writes.isSuspended=false
    do{try await beforeEdit.value;preconditionFailure()}catch is Problem {}
    let untouched=try stored()
    precondition(untouched==saved && runtime.active===current)
    print("in-place version advance during staging invalidated the stale read")
    try await runtime.change(to:url)
    let restored=runtime.active
    precondition(restored.base==1 && restored.text=="after" && restored.unsent=="newer")
    try await drainWrites()
    let leftovers=try fm.contentsOfDirectory(atPath:folder.path).filter{$0.hasPrefix(".library-")}
    precondition(leftovers.isEmpty)
    print("swap between read and commit rejected, original recovered, no abandoned stages")
    try await verifyOperations(host,controls)
    try await verifyIndependentWrites(runtime,controls)
    try await saveDuringTurn(host,controls)
    try await largeJournal(runtime,controls)
}

@MainActor private func verifyOperations(_ host:OwnerHost,_ controls:()->Void)async throws {
    let runtime=host.rooms,d=runtime.active,url=d.root!,fm=FileManager.default
    let browse=ProjectIO.browsing,commits=ProjectIO.commits
    defer{browse.isSuspended=false;commits.isSuspended=false;ProjectIO.reads.isSuspended=false}
    func wait(_ condition:()->Bool)async throws {
        for _ in 0..<500 {
            if condition(){return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Problem("Project operation timed out: "+(d.error ?? ""))
    }
    browse.isSuspended=true
    d.browse(0,name:"a.txt")
    try await wait{browse.operationCount>0}
    controls()
    d.browse(1,name:"b.txt")
    browse.isSuspended=false
    try await d.waitForBrowse()
    precondition(d.selected==1 && d.text=="甲乙丙" && d.filename=="b.txt" && d.error==nil)
    browse.isSuspended=true
    d.browse(0)
    try await wait{browse.operationCount>0}
    d.text="first save"
    browse.isSuspended=false
    try await d.waitForBrowse()
    precondition(d.text=="first save" && d.dirty && d.selected==1)
    commits.isSuspended=true
    d.saveFile(at:d.editTarget)
    try await wait{commits.operationCount>0}
    d.text="edited while committing"
    controls()
    ProjectIO.reads.isSuspended=true
    commits.isSuspended=false
    try await wait{ProjectIO.reads.operationCount>0}
    d.text="edited again while refreshing"
    ProjectIO.reads.isSuspended=false
    try await wait{!d.busy}
    let disk=try String(contentsOf:url.appendingPathComponent("versions/2/files/b.txt"),encoding:.utf8)
    precondition(disk=="first save" && d.original==disk && d.text=="edited again while refreshing" && d.dirty && d.base==2)
    d.saveFile()
    try await wait{!d.busy}
    precondition(d.base==3 && !d.dirty && d.previous==disk && d.error==nil)
    print("superseded file/version reads; edits retained across commit and refresh, clean second save")

    // Unrequested old journals are not retained. Include a malformed tail,
    // multibyte text crossing a read boundary, and a large raw output.
    let total=100
    let payload=String(repeating:"甲",count:24000)
    let raw=Data(repeating:65,count:1_048_576)
    for n in 4...total {
        let dir=url.appendingPathComponent("versions/\(n)")
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        try encoded(["base":3,"state":"conversation"]).write(to:dir.appendingPathComponent("receipt.json"))
        var block:[Object]=[["role":"user","content":"turn-\(n)"],["role":"assistant","content":payload]]
        if n==total {
            try fm.createDirectory(at:dir.appendingPathComponent("output"),withIntermediateDirectories:false)
            try raw.write(to:dir.appendingPathComponent("output/1"))
            block.append(["role":"tool","content":"{\"result\":{\"output\":1,\"bytes\":1048576}}"])
        }
        var log=try encoded(["block":block]);log.append(contentsOf:[10,0xe7])
        try log.write(to:dir.appendingPathComponent("history.jsonl"))
    }
    // Exercises both lazy change maps and an old active candidate: a newer
    // candidate prevents the earlier one being loaded just for targeting.
    for n in [60,61] {
        let dir=url.appendingPathComponent("versions/\(n)")
        let files=dir.appendingPathComponent("files")
        try fm.createDirectory(at:files,withIntermediateDirectories:false)
        try Data("example".utf8).write(to:files.appendingPathComponent("demo.html"))
        try encoded(["base":3,"state":"review","changes":["demo.html":"added"]]).write(to:dir.appendingPathComponent("receipt.json"))
    }
    try await runtime.change()
    try await runtime.change(to:url)
    let next=runtime.active
    precondition(next.versions.first{$0.id==60}!.deferredChanges && next.candidate?.pages==["demo.html"])
    precondition(next.historyStart==77 && next.messages.first?.body=="turn-77")
    precondition(next.messages.filter{$0.body==payload}.count==24)
    let output=next.messages.last!.output!
    let binding=next.binding!
    let chunk=try await ProjectIO.run(browse){try binding.read(output,at:32768,job:$0)}
    precondition(chunk.count==32768 && chunk==raw.prefix(32768) && next.messages.last!.detail!.utf8.count<100)
    let channel=try ProjectChannel(runtime)
    let identity=ProjectIO.identity
    identity.isSuspended=true
    defer{identity.isSuspended=false}
    let stalled=Task{try await channel.respond(ProjectPoll())}
    try await wait{identity.operationCount>0}
    controls()
    stalled.cancel()
    do{_=try await stalled.value;preconditionFailure()}catch is CancellationError {}
    identity.isSuspended=false
    let frame=try await channel.respond(ProjectPoll())
    precondition(frame.trimmed)
    print("owner controls and cancellation while awaiting project-window identity; same channel resumed")
    browse.isSuspended=true
    next.earlier()
    try await wait{browse.operationCount>0}
    controls()
    next.cancelHistory()
    precondition(next.historyJob==nil && next.historyStart==77)
    next.earlier()
    browse.isSuspended=false
    try await wait{next.historyJob==nil}
    precondition(next.historyStart==53 && next.messages.first?.body=="turn-53" && next.messages.filter{$0.body==payload}.count==48)
    precondition(next.messages.first{$0.result?.id==60}?.result?.pages==["demo.html"])
    next.browse(60);try await next.waitForBrowse()
    precondition(next.text=="example" && next.preview && next.version?.changedFiles==["demo.html"])
    next.browse(3);try await next.waitForBrowse()
    browse.isSuspended=true
    next.earlier();next.browse(0)
    try await wait{browse.operationCount>=2}
    try await runtime.change()
    browse.isSuspended=false
    try await wait{browse.operationCount==0}
    precondition(next.historyJob==nil && next.browsing==nil && next.selected==3 && next.historyStart==53 && runtime.active.root==nil)
    print("97 journal fixture: 24 loaded, 24 requested; split UTF-8, torn tail, output range, controls and switch while frozen passed")
    try await verifyCandidate(runtime,url,controls)
}

// Synthetic receipt rather than a tool call: works where nested sandboxed
// shell processes cannot start. Adoption and edits still use the real core.
@MainActor private func verifyCandidate(_ runtime:AgentRuntime,_ url:URL,_ controls:()->Void)async throws {
    let dir=url.appendingPathComponent("versions/101"),files=dir.appendingPathComponent("files")
    try FileManager.default.createDirectory(at:files,withIntermediateDirectories:true)
    var changes=["b.txt":"modified","a.txt":"removed"]
    try Data("候选文本".utf8).write(to:files.appendingPathComponent("b.txt"))
    for i in 0..<256 {
        let name="note-\(i).md"
        try Data(name.utf8).write(to:files.appendingPathComponent(name))
        changes[name]="added"
    }
    try encoded(["base":3,"state":"review","changes":changes]).write(to:dir.appendingPathComponent("receipt.json"))
    try await runtime.change(to:url)
    let d=runtime.active
    guard let candidate=d.candidate,let binding=d.binding else{throw Problem("missing review")}
    precondition(candidate.changedFiles.count==257 && !candidate.changedFiles.contains("a.txt"))
    try await verifyReadOnly(runtime,files)
    let document=try await ProjectIO.run(ProjectIO.browsing){try binding.document(candidate,name:"b.txt",job:$0)}
    precondition(document.contents=="候选文本")
    d.browse(candidate.id,name:"b.txt");try await d.waitForBrowse()
    precondition(d.pendingDraft && d.previous=="edited again while refreshing")
    d.selection=TextSelection(range:d.text.range(of:"文本")!)
    d.takeSelection();try await d.waitForBrowse()
    precondition(d.dirty && d.text=="edited again while refreshing\n文本" && d.compare)
    let source=d.picked!
    d.discardEdit()
    let target=d.editTarget
    d.browse(3);try await d.waitForBrowse()
    d.confirmVersion(target)
    precondition(!d.busy && d.error != nil && d.base==3)
    d.error=nil
    d.showSource(source);try await d.waitForBrowse()
    precondition(d.selected==101 && d.hasSelection && d.pendingDraft)
    d.confirmVersion(d.editTarget)
    controls()
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    precondition(d.base==102 && d.text=="候选文本" && d.error==nil)
    d.browse(3,name:"b.txt");try await d.waitForBrowse()
    d.confirmVersion(d.editTarget)
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    precondition(d.base==103 && d.text=="edited again while refreshing" && d.error==nil)
    let copy=url.deletingLastPathComponent().appendingPathComponent("copy.txt")
    d.text="in progress"
    d.export(to:copy,at:d.editTarget)
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    let exported=try String(contentsOf:copy,encoding:.utf8)
    precondition(exported==d.text && d.dirty && d.error==nil)
    d.text="must not replace"
    d.export(to:copy,at:d.editTarget)
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    let after=try String(contentsOf:copy,encoding:.utf8)
    precondition(after==exported && d.dirty && d.error != nil)
    d.error=nil;d.discardEdit()
    d.attach(copy)
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    precondition(d.base==104 && d.pendingAttachments==["copy.txt"] && d.text==exported)
    d.pendingAttachments=[]
    d.attach(copy)
    precondition(d.collision==copy && d.pendingAttachments.isEmpty)
    d.text="after prompt"
    d.resolveCollision(copy,replace:true)
    precondition(!d.busy && d.base==104 && d.text=="after prompt" && d.error != nil)
    d.error=nil;d.discardEdit()
    d.attach(copy);d.resolveCollision(copy,replace:false)
    while d.busy {try await Task.sleep(for:.milliseconds(10))}
    precondition(d.base==105 && d.pendingAttachments==[d.filename] && d.filename != "copy.txt" && d.text==exported)
    d.pendingAttachments=[]
    let image=copy.deletingLastPathComponent().appendingPathComponent("example.png")
    let png=Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    try png.write(to:image)
    ProjectIO.browsing.isSuspended=true
    d.attach(image)
    precondition(d.preparingImage && d.windowInput==nil)
    do{try d.submitProject("not without image",at:d.projectTarget);preconditionFailure()}catch is Problem {}
    d.cancelBrowse()
    precondition(!d.preparingImage && d.stagedImage==nil)
    ProjectIO.browsing.isSuspended=false
    d.attach(image);try await d.waitForBrowse()
    precondition(d.stagedImage?.prefix(8)==png.prefix(8) && d.stagedName=="example.png")
    d.stagedImage=nil
    print("attachment confirmed after commit only; stale replace refused, keep-both name and PNG prepare passed")
    print("257 candidate files; excerpt/UTF-16, stale target refusal, adoption and historical restore passed")
}

// Hold the post-commit read, not the core or the transport. A live turn
// finishes while busy=true, so only the saver can collect both receipts.
@MainActor private func saveDuringTurn(_ host:OwnerHost,_ controls:()->Void)async throws {
    let runtime=host.rooms,link=host.projectLink,storage=runtime.active.storage
    let url=storage.appendingPathComponent("overlap")
    _=try Core.call(["init",storage.appendingPathComponent("origin").path,url.path])
    try await runtime.change(to:url)
    let d=runtime.active
    let provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[2],model:"fixture",streaming:true,anonymous:true)
    try runtime.space.keep(provider,nickname:"overlap")
    d.provider=provider
    try runtime.space.setAgentAccess(Recipient(provider),enabled:true)
    _=try runtime.space.agentControl("save",["name":"START.md","base":0,"text":"project-home"])
    func wait(_ condition:()->Bool)async throws {
        for _ in 0..<600 {
            if condition(){return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Problem("Timeout during parallel edit: "+(d.error ?? d.phase))
    }
    try d.submitProject("save-during-turn",at:d.projectTarget)
    let run=d.engine!.runID
    try await wait{!d.stream.text.isEmpty}
    let reads=ProjectIO.reads
    defer{reads.isSuspended=false}
    reads.isSuspended=true
    d.text="parallel edit"
    d.saveFile(at:d.editTarget)
    try await wait{reads.operationCount>0}
    precondition(d.savingText && d.engine?.runID==run)
    d.text="continued editing"
    link.scenario="observe";host.openProjectWindow()
    let child=link.child!
    try await wait{!link.connected}
    precondition(child.terminationStatus==79 && link.lastFrame?.run==run && d.busy)
    controls()
    try await wait{d.engine==nil}
    precondition(d.busy && d.runReceipt?["run_id"] as? String==run.uuidString)
    reads.isSuspended=false
    try await wait{!d.busy}
    precondition(d.error==nil && d.base==2 && d.selected==2 && d.original=="parallel edit" && d.text=="continued editing" && d.dirty)
    precondition(d.messages.filter{$0.body=="第一段完成"}.count==1 && d.versions.map(\.id)==[2,1,0])
    // A foreign advance must fail closed, not rebase the draft automatically.
    _=try Core.call(["desktop",url.path],["op":"edit","base":2,"name":d.filename,"text":"foreign edit"])
    d.saveFile()
    try await wait{!d.busy}
    let status=try Core.call(["status",url.path])
    precondition(d.error != nil && d.dirty && d.base==2 && d.text=="continued editing" && status["latest"] as? Int==3)
    d.error=nil;d.discardEdit()
    print("client exit and turn completion during paused save refresh, preserved both receipts, refused stale write")
}

// Use a fresh volume fixture and write outside MainActor. ru_maxrss is a
// process high-water mark (bytes on Darwin), not a per-project allocation.
@MainActor private func largeJournal(_ runtime:AgentRuntime,_ controls:()->Void)async throws {
    let folder=runtime.active.storage,url=folder.appendingPathComponent("large")
    let count=1024,width=131072
    let largeText=String(repeating:String(repeating:"x",count:ProjectTextPage.width-1)+"😀甲",count:80)
    let pages=ProjectTextPage(largeText,number:0).count
    precondition(largeText.utf8.count>ProjectTextPage.automaticLayout && pages>1)
    precondition((0..<pages).map{ProjectTextPage(largeText,number:$0).text}.joined()==largeText)
    try await ProjectIO.run {job in
        let source=folder.appendingPathComponent("large-source")
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:false)
        try Data("before".utf8).write(to:source.appendingPathComponent("a.txt"))
        try Data(largeText.utf8).write(to:source.appendingPathComponent("large.txt"))
        _=try Core.call(["init",source.path,url.path])
        let log=try encoded(["block":[["role":"assistant","content":String(repeating:"x",count:width)]]])
        let receipt=try encoded(["base":0,"state":"conversation","answer":String(repeating:"x",count:width)])
        let request=try encoded(["request":["goal":String(repeating:"y",count:8192)]])
        for n in 1...count {
            try job.check()
            try autoreleasepool {
                let dir=url.appendingPathComponent("versions/\(n)",isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
                try request.write(to:dir.appendingPathComponent("request.json",isDirectory:false))
                try receipt.write(to:dir.appendingPathComponent("receipt.json",isDirectory:false))
                try log.write(to:dir.appendingPathComponent("history.jsonl",isDirectory:false))
            }
        }
    }
    func peak()->Int {
        var usage=rusage()
        precondition(getrusage(RUSAGE_SELF,&usage)==0)
        return Int(usage.ru_maxrss)/1024
    }
    let before=peak()
    try await runtime.change(to:url)
    let d=runtime.active,opened=peak()
    func check(_ amount:Int){
        precondition(d.historyStart==count+1-amount && d.messages.count==amount && d.messages.allSatisfy{$0.body.utf8.count==width})
    }
    check(24)
    precondition(d.versions.first{$0.id==1}?.goal?.count==30)
    d.earlier();controls()
    while d.historyJob != nil {try await Task.sleep(for:.milliseconds(10))}
    check(48)
    let expanded=peak()
    d.browse(0,name:"large.txt")
    try await d.waitForBrowse()
    precondition(d.text==largeText && !d.dirty && d.filename=="large.txt")
    print("large file: full text distinct from paged preview, UTF-8 across page boundaries recovered")
    print("128 MiB across 1024 journals: retained 3 then 6 MiB of reply bodies; host peak RSS (KiB) before/open/earlier: \(before)/\(opened)/\(expanded)")
}

@MainActor private func verifyReadOnly(_ runtime:AgentRuntime,_ files:URL)async throws {
    let d=runtime.active,edit=d.editTarget,goal=d.goal
    let channel=try ProjectChannel(runtime)
    let initial=try await channel.respond(ProjectPoll())
    guard let root=initial.catalogue else{throw Problem("no catalogue")}
    func page(_ key:UUID)async throws->BrowsePage {
        let reply=try await channel.respond(ProjectPoll(browse:key))
        precondition(reply.offer==initial.offer && reply.ack==nil && reply.catalogue==root)
        precondition(trySize(reply)<ProjectFrame.maxReply)
        return reply.result!
    }
    let shortcuts=try await page(root)
    let accepted=try await page(shortcuts.current!)
    let original=try await page(accepted.rows.first{$0.title=="b.txt"}!.id)
    precondition(original.text=="edited again while refreshing")
    let versions=try await page(root)
    precondition(versions.candidate != nil)
    precondition(versions.rows.count==24 && versions.rows.first?.title=="v101 · 候选")
    let next=try await page(versions.next!)
    let old=try await page(next.rows.first{$0.title=="v60 · 候选"}!.id)
    let html=try await page(old.rows.first!.id)
    precondition(html.text=="example")
    let stale=try await page(versions.rows.first!.id)
    precondition(stale.rows.isEmpty && stale.text==nil)
    let binary=files.appendingPathComponent("00.bin"),nested=files.appendingPathComponent("00")
    let fm=FileManager.default
    try fm.createDirectory(at:nested,withIntermediateDirectories:false)
    try Data([0,1]).write(to:binary)
    let large=String(repeating:"文",count:24000)
    try Data(large.utf8).write(to:nested.appendingPathComponent("large.txt"))
    try fm.createSymbolicLink(at:nested.appendingPathComponent("skip"),withDestinationURL:binary)
    func directory()async throws->BrowsePage {
        let entries=try await page(root)
        return try await page(entries.candidate!)
    }
    var list=try await directory()
    precondition(list.rows[0].detail=="已移除" && !list.rows[0].available && list.rows[1].detail=="修改")
    while let id=list.next {list=try await page(id)}
    let refused=try await page(list.rows.first{$0.title=="00.bin"}!.id)
    precondition(refused.text==nil)
    list=try await page(refused.back!)
    let sub=try await page(list.rows.first{$0.title=="00/"}!.id)
    precondition(sub.rows.count==1)
    let first=try await page(sub.rows.first!.id)
    let second=try await page(first.next!)
    let again=try await page(second.previous!)
    precondition(first.text!+second.text! == large && again.text==first.text)
    try Data("replaced".utf8).write(to:nested.appendingPathComponent("large.txt"),options:.atomic)
    let replaced=try await page(again.next!)
    precondition(replaced.text==nil)
    let plain=try await channel.respond(ProjectPoll())
    precondition(plain.result==nil && plain==initial)
    try fm.removeItem(at:nested);try fm.removeItem(at:binary)
    for surface in [ProjectSurface.classicChat,.writing] {
        let link=ProjectLink();link.scenario="browse"
        try link.connect(runtime,surface:surface)
        let child=link.child!
        for _ in 0..<400 where link.connected {try await Task.sleep(for:.milliseconds(10))}
        precondition(!child.isRunning && child.terminationStatus==90)
    }
    precondition(d.editTarget==edit && d.goal==goal)
    let pending=try await directory()
    ProjectIO.browsing.isSuspended=true
    let inFlight=Task {try await channel.respond(ProjectPoll(browse:pending.rows[1].id))}
    for _ in 0..<100 where ProjectIO.browsing.operationCount==0 {try await Task.sleep(for:.milliseconds(10))}
    precondition(ProjectIO.browsing.operationCount>0)
    d.editProjectText("changed")
    ProjectIO.browsing.isSuspended=false
    let expired=try await inFlight.value
    precondition(expired.result==nil && expired.catalogue != root)
    d.editProjectText(goal)
    print("independent Classic and writing read candidate; old version, removed row, binary, symlink, pagination, UTF-8 and expired cursor passed")
}
private func trySize(_ frame:ProjectFrame)->Int {(try! JSONEncoder().encode(frame)).count}

@MainActor private func verifyIndependentWrites(_ runtime:AgentRuntime,_ controls:()->Void)async throws {
    let home=runtime.active.storage,url=home.appendingPathComponent("reviews")
    _=try Core.call(["init",home.appendingPathComponent("origin").path,url.path])
    let dir=url.appendingPathComponent("versions/1"),files=dir.appendingPathComponent("files")
    try FileManager.default.createDirectory(at:files,withIntermediateDirectories:true)
    let b=files.appendingPathComponent("b.txt")
    try Data("新提案".utf8).write(to:b)
    try Data("extra".utf8).write(to:files.appendingPathComponent("c.txt"))
    // The incomplete receipt deliberately omits a deletion and an addition.
    try encoded(["base":0,"state":"review","changes":["b.txt":"modified"]]).write(to:dir.appendingPathComponent("receipt.json"))
    try await runtime.change(to:url)
    let d=runtime.active,queue=ProjectIO.commits
    defer{ReviewProposal.approve=false;queue.isSuspended=false}
    func wait(_ test:()->Bool)async throws {
        for _ in 0..<500 {
            if test(){return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Problem("review timeout: "+(d.error ?? ""))
    }
    let channel=try ProjectChannel(runtime)
    func page(_ key:UUID)async throws->BrowsePage {
        let result=try await channel.respond(ProjectPoll(browse:key))
        return result.result!
    }
    func list()async throws->BrowsePage {
        let f=try await channel.respond(ProjectPoll())
        return try await page(f.catalogue!)
    }
    func compare(_ n:Int)async throws->ReviewSubmission {
        let l=try await list()
        let dir=try await page(l.rows.first{$0.title.hasPrefix("v\(n) ·")}!.id)
        let diff=try await page(dir.compare!)
        precondition(diff.rows.count==3 && Set(diff.rows.map(\.detail))==["新增","修改","移除"])
        return ReviewSubmission(ticket:diff.action!.ticket)
    }
    let first=try await compare(1)
    let cancelled=try await channel.respond(ProjectPoll(submit:first))
    precondition(cancelled.outcome!.message.contains("取消") && d.base==0)
    ReviewProposal.approve=true
    let stale=try await compare(1)
    d.text="must keep"
    let rejected=try await channel.respond(ProjectPoll(submit:stale))
    precondition(rejected.outcome!.committed==nil && d.text=="must keep" && d.base==0)
    d.discardEdit()
    let changed=try await compare(1)
    try Data("replaced".utf8).write(to:b,options:.atomic)
    let mismatch=try await channel.respond(ProjectPoll(submit:changed))
    precondition(mismatch.outcome!.committed==nil && d.base==0 && d.error != nil)
    let status=try Core.call(["status",url.path]);precondition(status["latest"] as? Int==1)
    d.error=nil
    try Data("新提案".utf8).write(to:b,options:.atomic)
    let link=ProjectLink();link.scenario="review-kill"
    queue.isSuspended=true
    try link.connect(runtime,surface:.classicChat)
    let child=link.child!
    try await wait{d.busy && queue.operationCount>0}
    let ticket=d.reviewNotice!.ticket
    controls()
    try Data().write(to:Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("exit-now"))
    try await wait{!link.connected}
    precondition(d.busy && d.base==0 && child.terminationStatus==97)
    queue.isSuspended=false
    try await wait{!d.busy}
    precondition(d.base==2 && d.reviewNotice?.committed==2 && d.reviewNotice?.ticket==ticket)
    try await runtime.change();try await runtime.change(to:url)
    precondition(runtime.active.reviewNotice==nil && runtime.active.base==2)
    link.scenario="review-reconnect";try link.connect(runtime,surface:.writing)
    let reader=link.child!
    try await wait{!link.connected};precondition(reader.terminationStatus==96)
    print("_exit(97) after owner confirmation; host committed once, writing recovered adoption from disk")
    let fresh=try ProjectChannel(runtime)
    func read(_ key:UUID?)async throws->BrowsePage {
        let result=try await fresh.respond(ProjectPoll(browse:key));return result.result!
    }
    let replay=try await fresh.respond(ProjectPoll(submit:ReviewSubmission(ticket:ticket)))
    precondition(replay.outcome?.committed==2 && replay.outcome?.ticket==ticket && runtime.active.base==2)
    let l=try await read(replay.catalogue)
    let old=try await read(l.rows.last!.id)
    let diff=try await read(old.compare)
    let restored=try await fresh.respond(ProjectPoll(submit:.init(ticket:diff.action!.ticket)))
    precondition(restored.outcome?.committed==3 && runtime.active.base==3)
    let all=try await read(restored.catalogue),current=try await read(all.current)
    let file=try await read(current.rows.first{$0.title=="b.txt"}!.id)
    precondition(file.text=="甲乙丙" && file.action!.editing)
    let edited="我改了 📝"
    let checkpoint=try await fresh.respond(ProjectPoll(checkpoint:DraftRequest(ticket:file.draft!.ticket,revision:nil,body:DraftBody(text:edited))))
    let edit=ReviewSubmission(ticket:file.action!.ticket,revision:checkpoint.saved!.revision!)
    // Now drop the waiter *after* the receipt was written but before refresh.
    let reads=ProjectIO.reads
    try await wait{reads.operationCount==0}
    reads.isSuspended=true
    defer{reads.isSuspended=false}
    let pending=Task {try await fresh.respond(ProjectPoll(submit:edit))}
    try await wait{runtime.active.busy && reads.operationCount>0}
    let record=try object(Data(contentsOf:url.appendingPathComponent("versions/4/receipt.json")))
    precondition((record["owner_action"] as? Object)?["id"] as? String==edit.ticket.uuidString)
    pending.cancel();_=await pending.result;reads.isSuspended=false
    try await wait{!runtime.active.busy}
    precondition(runtime.active.text==edited && runtime.active.base==4)
    let reconnect=try ProjectChannel(runtime)
    let repeatEdit=try await reconnect.respond(ProjectPoll(submit:edit))
    let final=try Core.call(["status",url.path])
    precondition(repeatEdit.outcome?.committed==4 && final["latest"] as? Int==4)
    let late=try await reconnect.respond(ProjectPoll(submit:ReviewSubmission(ticket:ticket)))
    precondition(late.outcome?.committed==2 && runtime.active.base==4)
    print("actual comparison, cancel, stale editor, replacement, restore, edit, post-receipt disconnect and replay after later commits passed")
    link.scenario="checkpoint-kill";try link.connect(runtime,surface:.classicChat)
    let writer=link.child!
    try await wait{!link.connected}
    guard writer.terminationStatus==102 else{throw Problem("checkpoint writer exited \(writer.terminationStatus)")}
    try await runtime.change();try await runtime.change(to:url)
    link.scenario="checkpoint-resume";try link.connect(runtime,surface:.writing)
    let resumed=link.child!
    try await wait{!link.connected}
    guard resumed.terminationStatus==103 else{throw Problem("checkpoint reader exited \(resumed.terminationStatus)")}
    precondition(runtime.active.base==4 && runtime.active.text==edited && runtime.active.goal.isEmpty)
    print("checkpoint: Classic _exit(102) → reopen → writing text, selection and scroll; no version")
    try await verifyFileDrafts(runtime,url)

}

@MainActor private func verifyFileDrafts(_ runtime:AgentRuntime,_ url:URL)async throws {
    func resume(_ channel:ProjectChannel)async throws->BrowsePage {
        let f=try await channel.respond(ProjectPoll())
        precondition(f.result==nil && f.saved==nil)
        let root=try await channel.respond(ProjectPoll(browse:f.catalogue))
        let list=try await channel.respond(ProjectPoll(browse:root.result!.drafts))
        let r=try await channel.respond(ProjectPoll(browse:list.result!.rows.first!.id))
        return r.result!
    }
    let a=try ProjectChannel(runtime),b=try ProjectChannel(runtime)
    let first=try await resume(a),other=try await resume(b)
    var value=first.draft!.body
    value.text+=" 接着写"
    func save(_ c:ProjectChannel,_ p:BrowsePage,_ body:DraftBody?)async throws->DraftReply {
        let result=try await c.respond(ProjectPoll(checkpoint:DraftRequest(ticket:p.draft!.ticket,revision:p.draft!.revision,body:body)))
        return result.saved!
    }
    let invalid=try await save(a,first,DraftBody(text:String(repeating:"x",count:DraftBody.limit+1)))
    let saved=try await save(a,first,value)
    let stale=try await save(b,other,DraftBody(text:"stale"))
    let drop=try await save(b,other,nil)
    precondition(!invalid.success && saved.success && !stale.success && !drop.success)
    let different=try await a.respond(ProjectPoll(submit:ReviewSubmission(ticket:first.action!.ticket,revision:first.draft!.revision)))
    precondition(different.outcome?.committed==nil && runtime.active.base==4)
    let changed=String(repeating:"新版。",count:8000)
    runtime.active.commit(.save("b.txt",changed,nil))
    while runtime.active.busy {try await Task.sleep(for:.milliseconds(10))}
    precondition(runtime.active.base==5)
    let rejected=try await a.respond(ProjectPoll(submit:ReviewSubmission(ticket:first.action!.ticket,revision:saved.revision)))
    precondition(rejected.outcome?.committed==nil && runtime.active.text==changed)
    let c=try ProjectChannel(runtime),conflict=try await resume(c)
    let page=conflict.draft!
    precondition(page.conflict && page.live==changed && page.base==4 && page.body==value && page.current==5)
    ReviewProposal.approve=false
    let cancel=try await c.respond(ProjectPoll(submit:ReviewSubmission(ticket:conflict.action!.ticket,revision:page.revision)))
    precondition(cancel.outcome?.message.contains("取消")==true && runtime.active.base==5)
    ReviewProposal.approve=true
    let again=try await resume(c)
    value.text+="\n"+changed
    let merged=try await save(c,again,value)
    precondition(merged.success)
    let accepted=try await c.respond(ProjectPoll(submit:ReviewSubmission(ticket:again.action!.ticket,revision:merged.revision)))
    precondition(accepted.outcome?.committed==6 && runtime.active.text==value.text)
    let prior=try String(contentsOf:url.appendingPathComponent("versions/5/files/b.txt"),encoding:.utf8)
    precondition(prior==changed)
    let root=try await c.respond(ProjectPoll(browse:accepted.catalogue))
    let list=try await c.respond(ProjectPoll(browse:root.result!.drafts))
    precondition(list.result!.rows.isEmpty)
    let version=try await c.respond(ProjectPoll(browse:list.catalogue))
    let dir=try await c.respond(ProjectPoll(browse:version.result!.current))
    let file=try await c.respond(ProjectPoll(browse:dir.result!.rows.first{$0.title=="b.txt"}!.id))
    precondition(file.result!.next != nil && file.result!.draft!.body.text==value.text)
    print("checkpoint CAS, oversize, stale publish, conflict + cancel, manual merge and full long text round trip passed")
    // Candidate v1 omitted a.txt. Preserve its draft even after adoption
    // elsewhere removes the only live path. No implicit creation on resume.
    let versions=try await c.respond(ProjectPoll(browse:file.catalogue))
    let current=try await c.respond(ProjectPoll(browse:versions.result!.current))
    let aFile=try await c.respond(ProjectPoll(browse:current.result!.rows.first{$0.title=="a.txt"}!.id))
    let note=DraftBody(text:"keep even without a path")
    let stored=try await save(c,aFile.result!,note)
    precondition(stored.success)
    runtime.active.commit(.restore(2,adopt:false))
    while runtime.active.busy {try await Task.sleep(for:.milliseconds(10))}
    let missing=try await resume(c)
    precondition(missing.action==nil && missing.draft?.body==note && missing.draft?.live==nil && missing.draft?.conflict==true)
    let deleted=try await save(c,missing,nil)
    precondition(deleted.success && deleted.revision==nil && runtime.active.base==7)
    print("removed file: recovered draft, no publish, explicit discard without creating a version")
}
