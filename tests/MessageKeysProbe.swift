import SwiftUI

// Drive AppKit's real field editor, not the submit closure directly.
@main struct MessageKeysProbe {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        var text="",sent=[String]()
        let field=TextField("Message",text:Binding(get:{text},set:{text=$0}),axis:.vertical)
            .lineLimit(2...5).textFieldStyle(.roundedBorder).messageKeys{sent.append(text)}
        let window=NSWindow(contentViewController:NSHostingController(rootView:field.frame(width:400,height:100)))
        window.makeKeyAndOrderFront(nil)
        app.activate()
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(250))
            if !(window.firstResponder is NSTextView) {window.selectNextKeyView(nil)}
            try? await Task.sleep(for:.milliseconds(100))
            guard let editor=window.firstResponder as? NSTextView else{fatalError("message not focused")}
            @MainActor func enter(_ flags:NSEvent.ModifierFlags=[],repeatKey:Bool=false){
                app.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
                    windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                    isARepeat:repeatKey,keyCode:36)!)
            }
            editor.insertText("消息",replacementRange:NSRange(location:NSNotFound,length:0))
            enter(.shift)
            try? await Task.sleep(for:.milliseconds(50))
            precondition(text=="消息\n" && sent.isEmpty,"Shift-Return must insert one newline")
            editor.insertText("补充",replacementRange:NSRange(location:NSNotFound,length:0))
            enter();enter(repeatKey:true)
            precondition(sent==["消息\n补充"],"Return must send once")
            enter(.command)
            precondition(sent.count==2,"Command-Return must still send")
            editor.setMarkedText("pin",selectedRange:NSRange(location:3,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
            precondition(editor.hasMarkedText())
            enter()
            precondition(sent.count==2,"candidate selection must not submit")
            editor.unmarkText()
            let document=NSTextView(frame:NSRect(x:0,y:0,width:200,height:100))
            window.contentView!.addSubview(document)
            precondition(window.makeFirstResponder(document))
            try? await Task.sleep(for:.milliseconds(100))
            enter()
            precondition(sent.count==2 && document.string=="\n","Return in document must not send")
            print("Message field: Return, repeat, Shift, Command, marked text and document focus passed")
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+5){fatalError("keyboard test timed out")}
        app.run()
    }
}
