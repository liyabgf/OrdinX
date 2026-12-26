import CoreGraphics
@main struct InputProbe {
    @MainActor static func main()async throws {
        let text=String(repeating:"a",count:19)+"🌱你好"
        let parts=DesktopInput.chunks(text)
        precondition(parts.count==2 && parts.map{String(decoding:$0,as:UTF16.self)}.joined()==text)
        let click=try DesktopInput.mouse(.leftMouseDown,.zero,count:2)
        precondition(click.getIntegerValueField(.mouseEventClickState)==2)
        var events=[CGEvent]()
        let end=CGPoint(x:100,y:200)
        try await DesktopInput.drag(from:.zero,to:end,check:{},send:{events.append($0)})
        precondition(events.count==22 && events.first?.type == .leftMouseDown && events.last?.type == .leftMouseUp && events.last?.location==end)
        events=[]
        do {
            try await DesktopInput.drag(from:.zero,to:end,check:{if events.count==2 {throw CancellationError()}},send:{events.append($0)})
            fatalError()
        } catch is CancellationError {}
        precondition(events.count==3 && events[2].type == .leftMouseUp && events[2].location==events[1].location && events[2].location != end)
        events=[]
        try await DesktopInput.type(text,check:{},send:{events.append($0)})
        precondition(events.map{$0.type} == [.keyDown,.keyUp,.keyDown,.keyUp])
        events=[]
        do {
            try await DesktopInput.type(text,check:{if !events.isEmpty {throw CancellationError()}},send:{events.append($0)})
            fatalError()
        } catch is CancellationError {}
        precondition(events.map{$0.type} == [.keyDown,.keyUp])
        let bounds=CGRect(x:0,y:0,width:960,height:540)
        let frame=DesktopInput.Frame(display:1,bounds:bounds,width:1920,height:1080)
        precondition(frame.point(x:960,y:540,display:1,bounds:bounds)==CGPoint(x:480,y:270))
        precondition(frame.point(x:1920,y:0,display:1,bounds:bounds)==nil)
        precondition(frame.point(x:3,y:1,display:2,bounds:bounds)==nil)
        precondition(frame.point(x:3,y:1,display:1,bounds:.zero)==nil)
        print("DesktopInput OK")
    }
}
