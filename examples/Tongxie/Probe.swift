#if TEST
import AppKit
@MainActor private var ticks = 0
@MainActor func test(_ a:App){
    let d = a.desk
    ticks += 1
    if ticks == 1 {
        guard let v = d.editor, v.window === a.window, d.offer?.id == "start", d.visibleID == "start" else {print("window not ready",d.visibleID);exit(2)}
        print("page", v.visibleRect, "window", a.window.frame, "editable",v.isEditable)
        d.insert("我在写一本书。",replacing:false)
        v.setSelectedRange(NSRange(location:2,length:1))
        d.question = "试试"; d.hand()
        guard let s = Paper.read(Paper.slip,Slip.self), s.quote == "写",s.question == "试试",d.outstanding,d.lastSaved == "我在写一本书。" else {print("slip/storage failure");exit(3)}
        v.insertText("然后呢",replacementRange:NSRange(location:7,length:0))
        try! Paper.write(Reply(id:s.id,note:"测试",line:"读"),to:Paper.reply)
    }else if ticks == 3 {
        guard !d.outstanding,d.visibleID == d.slip?.id,d.lastSaved=="我在写一本书。然后呢" else {print("preview failure", d.visibleID,d.lastSaved,d.count);exit(4)}
        d.editor!.setSelectedRange(NSRange(location:2,length:1))
        d.insert(d.offer!.line,replacing:true)
        guard d.lastSaved == "我在读一本书。然后呢" else {print("replace failure");exit(5)}
    }else if ticks == 4 {
        d.takeBack()
    }else if ticks == 5 {
        guard d.lastSaved == "我在写一本书。然后呢" else {print("undo failure",d.lastSaved,d.editor!.string);exit(6)}
        print("offer, edit, selected slip, intervening edit, display, replace & undo: ok")
        exit(0)
    }
}
#endif
