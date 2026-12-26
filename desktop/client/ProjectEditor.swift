import Foundation

// The client can have newer keystrokes than the single request in flight.
// Only a save acknowledgement advances their common base. Never merge over
// a new composer (Classic edits, returned text, attachments) or resend a turn.
struct ProjectEditor {
    private(set) var text=""
    private(set) var conflict=false
    private(set) var saveFailed=false
    private(set) var notice=""
    private var base:WindowInput?
    private var bound:UUID?
    private var intent:ProjectCommand?
    private var saving=false
    var busy:Bool {intent != nil}
    var dirty:Bool {saving || !text.utf8.elementsEqual((base?.text ?? "").utf8)}
    var tooLong:Bool {text.utf8.count>ProjectFrame.maxText}
    var needsConfirmation:Bool {!text.isEmpty && bound==nil}
    var canLeave:Bool {!busy && !dirty && !conflict}
    var canSend:Bool {!busy && !conflict && !saveFailed && !tooLong && bound != nil && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    mutating func load(_ frame:ProjectFrame){
        self=ProjectEditor()
        base=frame.input;text=base?.text ?? ""
        if !text.isEmpty {notice="已载入草稿。请先核对记录与发送目标。"}
    }
    mutating func edit(_ value:String,at frame:ProjectFrame){
        guard !busy,!conflict,frame.input != nil else{return}
        if value.isEmpty {bound=nil}
        else if text.isEmpty {bound=frame.offer}
        text=value;notice="";saveFailed=false
    }
    mutating func confirm(_ frame:ProjectFrame){
        guard !busy,!conflict,frame.input != nil else{return}
        bound=frame.offer;notice=""
    }
    mutating func retry(){saveFailed=false;notice=""}
    mutating func send(_ frame:ProjectFrame){
        guard canSend,bound==frame.offer,frame.restriction==nil else{return}
        intent=ProjectCommand(offer:frame.offer,operation:.send);notice=""
    }
    mutating func open(_ id:UUID,at frame:ProjectFrame){
        guard canLeave,frame.navigationIssue==nil,frame.choices.contains(where:{$0.id==id}) else{return}
        intent=ProjectCommand(offer:frame.offer,operation:.open(id));notice=""
    }
    mutating func request(_ frame:ProjectFrame)->ProjectCommand? {
        guard !conflict,!saveFailed,!tooLong else{return nil}
        if dirty {
            guard frame.input != nil else{return nil}
            saving=true
            return ProjectCommand(offer:frame.offer,operation:.save(text))
        }
        return intent
    }
    mutating func receive(_ frame:ProjectFrame,after command:ProjectCommand?){
        if let command,frame.ack == .accepted {
            switch command.operation {
            case .save:
                saving=false;base=frame.input
                if bound==command.offer {bound=frame.offer}
                if intent?.operation == .send {intent=ProjectCommand(offer:frame.offer,operation:.send)}
            case .send:
                load(frame)
                if frame.run != nil && text.isEmpty {notice="宿主已接收"}
            case .open:load(frame)
            }
            return
        }
        if let command {
            saving=false;intent=nil
            switch command.operation {
            case .save:
                saveFailed=dirty
                notice="草稿未保存，请核对后重试。"
            case .send:notice="未获接收确认，请核对任务与记录。"
            case .open:notice="未切换。请核对项目是否仍可用。"
            }
        }
        if base?.revision != frame.input?.revision {
            if dirty || conflict {
                conflict=true;intent=nil;bound=nil
                notice="其他入口已修改输入。请先复制本窗文字，再重新载入。"
            }else{
                load(frame)
                if frame.input != nil && text.isEmpty {notice="输入已在其他入口改变，请核对。"}
            }
            return
        }
        if bound != nil && bound != frame.offer {
            bound=nil
            if notice.isEmpty {notice="任务或发送条件已改变，请重新核对。"}
        }
        if let intent,intent.offer != frame.offer {
            self.intent=nil;notice="现场已改变，操作未提交。请重新核对。"
        }
        if intent?.operation == .send,frame.restriction != nil {intent=nil}
    }
}
