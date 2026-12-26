import SwiftUI

// Test-only driver for the real client's callbacks. No probes in release builds.
@MainActor final class ProjectClientProbe {
    func startup(){
        if CommandLine.arguments.last=="startup-exit" {_exit(77)}
        if CommandLine.arguments.last=="startup-hang" {blockUI()}
    }
    func launch(){
        precondition(!NSApp.windows.contains{$0.title.hasPrefix("OrdinX ·")})
        if CommandLine.arguments.last=="oversize" {
            FileHandle.standardOutput.write(Data(repeating:65,count:ProjectFrame.maxRequest+1));return
        }
    }
    private func blockUI(){
        FileHandle.standardError.write(Data("BLOCKED\n".utf8))
        Thread.sleep(forTimeInterval:30)
    }
    private var first=true,noted=false
    private var navigationStep=0
    private var draftScroll:NSScrollView?
    private var writingRun:UUID?
    private let manuscript="PRIVATE-章节 🖋️ 门外没有人。"
    private var file:URL {Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("PRIVATE-试稿.txt")}
    func exercise(_ next:ProjectFrame,client:ProjectClient){
        let edit=client.edit,send=client.send,open=client.open
        let editor=client.editor
        if String(decoding:try! JSONEncoder().encode(next),as:UTF8.self).contains("PRIVATE") {_exit(89)}
        switch CommandLine.arguments.last {
        case "panels" where next.focus==true:
            precondition(client.surface == .classicChat && NSApp.windows.contains{$0.title=="OrdinX · Classic 对话" && $0.isVisible})
            _exit(104)
        case "checkpoint-kill","checkpoint-resume","file-stop","file-restart":
            let resume=client.surface == .writing
            let expected=String(repeating:"花开又落。\n",count:5000)+"最后 📝"
            guard let root=next.catalogue else{_exit(101)}
            if first {client.inspect(root,at:root);break}
            if let reply=next.saved {
                precondition(!resume && reply.success && client.file!.settled && client.file!.revision==reply.revision)
                _exit(102)
            }
            guard let p=next.result else{break}
            switch navigationStep {
            case 0:client.inspect(resume ? p.drafts!:p.current!,at:root)
            case 1:client.inspect(p.rows.first{$0.title=="b.txt"}!.id,at:root)
            default:
                let snapshot=p.draft!,editor=FileEditor(snapshot,p.title)
                client.file=editor
                let scroll=NSTextView.scrollableTextView();draftScroll=scroll
                scroll.frame=NSRect(x:0,y:0,width:420,height:280);scroll.tile()
                editor.attach(scroll)
                DispatchQueue.main.async {
                    let view=editor.view!
                    if resume {
                        precondition(snapshot.base==(CommandLine.arguments.last=="file-restart" ? 0:4) && !snapshot.conflict && view.string==expected)
                        precondition(view.selectedRange()==NSRange(location:2,length:3) && snapshot.body.scroll>0 && scroll.contentView.bounds.minY>0)
                        _exit(103)
                    }
                    precondition(view.string=="我改了 📝" && editor.revision==nil)
                    view.insertText(expected,replacementRange:NSRange(location:0,length:view.string.utf16.count))
                    view.setSelectedRange(NSRange(location:2,length:3))
                    view.layoutManager!.ensureLayout(for:view.textContainer!)
                    scroll.contentView.scroll(to:NSPoint(x:0,y:400))
                    editor.textDidChange(Notification(name:NSText.didChangeNotification))
                    precondition(editor.dirty && editor.value.text==expected && editor.value.scroll>0)
                }
            }
            navigationStep+=1
        case "review-kill":
            guard let root=next.catalogue else{_exit(93)}
            if first {client.inspect(root,at:root);break}
            guard let p=next.result else{break}
            switch navigationStep {
            case 0:client.inspect(p.candidate!,at:root)
            case 1:client.inspect(p.compare!,at:root)
            case 2:client.inspect(p.rows.first{$0.title=="b.txt"}!.id,at:root)
            case 3:
                precondition(p.text!.contains("− 甲乙丙") && p.text!.contains("＋ 新提案"))
                client.inspect(p.back!,at:root)
            case 4:
                client.submit(p.action!.ticket)
                let marker=file.deletingLastPathComponent().appendingPathComponent("exit-now")
                DispatchQueue.global().async {
                    while !FileManager.default.fileExists(atPath:marker.path){Thread.sleep(forTimeInterval:0.01)}
                    _exit(97)
                }
            default:_exit(94)
            }
            navigationStep+=1
        case "review-reconnect":
            guard let root=next.catalogue,next.receipt?.contains("回执")==true else{_exit(95)}
            if first {client.inspect(root,at:root);break}
            guard let p=next.result else{break}
            precondition(p.title.contains("当前稿 v2") && p.rows.first!.detail.contains("已采用 v1 → v2"))
            _exit(96)
        case "browse":
            guard let root=next.catalogue else{_exit(91)}
            if first {client.inspect(root,at:root);break}
            guard let p=next.result else{break}
            precondition(next.ack==nil && client.reading==p)
            switch navigationStep {
            case 0:client.inspect(p.rows.first!.id,at:root)
            case 1:client.inspect(p.rows.first{$0.title=="b.txt"}!.id,at:root)
            default:precondition(p.text=="候选文本");_exit(90)
            }
            navigationStep+=1
        case "classic-full" where first:
            precondition(client.surface == .classicChat && next.destination.contains("完全权限"))
            edit("native-panel");send()
        case "handoff" where first:
            precondition(next.destination.contains("完全权限"))
            precondition(client.surface == .writing && client.paper?.view?.window?.isVisible==true)
            precondition(!NSApp.windows.contains{$0.title=="OrdinX · 项目对话"})
            edit("handoff");send()
        case "handoff" where !next.live.isEmpty && editor.canLeave:
            client.paper!.view!.window!.performClose(nil)
        case "handoff-read" where first:
            precondition(client.surface == .classicChat && NSApp.windows.contains{$0.title=="OrdinX · Classic 对话" && $0.isVisible})
            precondition(next.rows.last?.body=="第一段完成" && next.rows.filter{$0.body=="handoff"}.count==1 && next.run==nil)
            _exit(87)
        case "slow-open" where first:open(next.choices.first{$0.kind == .recent}!.id)
        case "draft-crash" where first:edit("留到明天 📝")
        case "draft-crash" where next.ack == .accepted && editor.canLeave:_exit(84)
        case "draft-restart" where first:
            precondition(editor.text=="留到明天 📝" && editor.needsConfirmation && !editor.canSend)
            send();precondition(!client.editor.busy)
            open(next.choices.first{$0.kind == .blank}!.id)
        case "draft-restart" where next.ack == .accepted && !noted:
            precondition(editor.text.isEmpty && next.rows.isEmpty)
            noted=true;open(next.choices.first{$0.kind == .recent && $0.hasInput}!.id)
        case "draft-restart" where noted && next.ack == .accepted:
            precondition(editor.text=="留到明天 📝" && editor.needsConfirmation && !editor.canSend)
            _exit(85)
        case "navigate":
            switch navigationStep {
            case 0:edit("background");send();navigationStep=1
            case 1 where next.run != nil:
                open(next.choices.first{$0.kind == .blank}!.id);navigationStep=2
            case 2 where next.ack == .accepted:
                precondition(next.rows.isEmpty && next.live.isEmpty && next.run==nil && next.choices.contains{$0.kind == .running})
                edit("空白对话草稿");navigationStep=3
            case 3 where editor.canLeave && next.choices.contains(where:{$0.kind == .updated}):
                open(next.choices.first{$0.kind == .updated}!.id);navigationStep=4
            case 4 where next.ack == .accepted:
                precondition(editor.text.isEmpty && next.rows.last?.body=="第一段完成")
                open(next.choices.first{$0.kind == .blank && $0.hasInput}!.id);navigationStep=5
            case 5 where next.ack == .accepted:
                precondition(editor.text=="空白对话草稿" && editor.needsConfirmation && next.rows.isEmpty)
                _exit(86)
            default:break
            }
        case "permission" where first:edit("permission");send()
        case "permission" where next.restriction?.contains("核对权限")==true:_exit(83)
        case "submit" where first:edit("project-client");send()
        case "supplement" where first:
            client.showWriting()
        case "supplement" where navigationStep==0:
            let paper=client.paper!,view=paper.view!
            precondition(view.window?.isVisible==true && view.visibleRect.width>100)
            paper.attach(file,create:true)
            view.insertText(manuscript,replacementRange:NSRange(location:0,length:0))
            precondition(paper.problem.isEmpty && view.string==manuscript)
            edit("接着写")
            client.quote(paper,at:next)
            precondition(client.editor.text=="接着写")
            view.setSelectedRange((manuscript as NSString).range(of:"门外没有人。"))
            client.quote(paper,at:next)
            precondition(client.editor.text.contains("门外没有人。") && !client.editor.text.contains("PRIVATE"))
            open(next.choices.first!.id);precondition(!client.editor.busy)
            navigationStep=1
        case "supplement" where navigationStep==1 && next.ack == .accepted:
            precondition(next.run==nil && next.input?.text==editor.text && editor.canSend)
            send();navigationStep=2
        case "supplement" where navigationStep==2 && !next.live.isEmpty:
            writingRun=next.run
            let view=client.paper!.view!
            precondition(writingRun != nil && next.live=="第一段" && client.paper!.selection=="门外没有人。")
            view.insertText("PRIVATE-续写",replacementRange:NSRange(location:(manuscript as NSString).length,length:0))
            client.showProject();navigationStep=3
        case "supplement" where navigationStep==3 && next.run==nil && next.rows.last?.body=="补充已接收":
            client.showWriting()
            let paper=client.paper!,view=paper.view!
            precondition(next.rows.filter{$0.body=="one supplement"}.count==1)
            let saved=try! String(contentsOf:file,encoding:.utf8)
            precondition(saved==manuscript+"PRIVATE-续写" && view.string==saved)
            try! Data("external".utf8).write(to:file,options:.atomic)
            view.insertText("!",replacementRange:NSRange(location:0,length:0))
            let unchanged=try! String(contentsOf:file,encoding:.utf8)
            precondition(!paper.problem.isEmpty && unchanged=="external")
            paper.attach(file.appendingPathExtension("copy.txt"),create:true)
            precondition(paper.problem.isEmpty)
            view.window!.performClose(nil)
            precondition(client.paper==nil)
            _exit(82)
        case "supplement" where navigationStep==3 && next.run != nil:precondition(next.run==writingRun)
        case "submit" where next.ack == .accepted && next.run != nil:_exit(78)
        case "observe" where !next.live.isEmpty && next.run != nil:_exit(79)
        case "complete" where next.run==nil && next.rows.contains(where:{$0.body=="第一段完成"}):_exit(80)
        case "hang" where first:blockUI()
        default:break
        }
        first=false
    }
}
