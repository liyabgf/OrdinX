import SwiftUI

extension View {
    func messageKeys(_ send:@escaping ()->Void)->some View {
        modifier(MessageKeys(send:send))
    }
}

// SwiftUI's vertical TextField normally consumes Return as a newline. Only
// intercept events in the focused message field, never the document editor.
private struct MessageKeys:ViewModifier {
    @FocusState private var focused:Bool
    let send:()->Void
    func body(content:Content)->some View {
        content.focused($focused)
            .background(ReturnKey(send:focused ? send:nil))
            .help("回车发送，Shift + 回车换行")
    }
}
private struct ReturnKey:NSViewRepresentable {
    let send:(()->Void)?
    func makeNSView(context:Context)->Monitor {Monitor()}
    func updateNSView(_ view:Monitor,context:Context){view.send=send}
    static func dismantleNSView(_ view:Monitor,coordinator:()){view.send=nil}
    final class Monitor:NSView {
        private var token:Any?
        var send:(()->Void)? {
            didSet {
                if send==nil,let token {
                    NSEvent.removeMonitor(token);self.token=nil
                }else if send != nil && token==nil {
                    token=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
                        guard event.keyCode==36 || event.keyCode==76,
                              let self,let send=self.send,let window=self.window,event.window===window,
                              let editor=window.firstResponder as? NSTextView,editor.isEditable,
                              !editor.hasMarkedText() else{return event}
                        let flags=event.modifierFlags.intersection([.shift,.option,.control,.command])
                        if flags == .shift {editor.insertNewlineIgnoringFieldEditor(nil);return nil}
                        guard flags.isEmpty || flags == .command else{return event}
                        if !event.isARepeat {send()}
                        return nil
                    }
                }
            }
        }
    }
}
