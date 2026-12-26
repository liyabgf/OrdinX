import Foundation

// Optional drawing source stays inert until locally enabled in the renderer.
struct PanelSpec:Codable,Equatable {
    var title:String
    var body:[Control]
    var drawing:String?
    struct Control:Codable,Equatable {
        enum Kind:String,Codable {case text,dot,row,column,slider,toggle,picker,button,chat,status}
        var type:Kind
        var text:String?
        var id:String?
        var options:[String]?
        var set:String?
        var color:String?
        var size:Int?
        var body:[Control]?
    }
    enum Fault:LocalizedError {
        case invalid
        var errorDescription:String? {"面板无效：检查布局、控件标识、选项和状态范围。"}
    }
    // An id can be reused for a different question. A label/type/options
    // change therefore ends the editing epoch, unlike moving a field.
    var bindings:[String:Control] {
        var result=[String:Control]()
        func visit(_ list:[Control]) {
            for c in list {
                if let id=c.id,[Control.Kind.slider,.toggle,.picker].contains(c.type) {result[id]=c}
                if let body=c.body {visit(body)}
            }
        }
        visit(body);return result
    }
    enum Domain {
        case percent,flag,choices([String])
        func accepts(_ value:String)->Bool {
            switch self {
            case .percent:guard let n=Int(value) else{return false};return (0...100).contains(n) && String(n)==value
            case .flag:return value=="on" || value=="off"
            case .choices(let list):return list.contains(value)
            }
        }
        var initial:String {
            switch self {case .percent:return "80";case .flag:return "on";case .choices(let list):return list[0]}
        }
    }
    func domains()throws->[String:Domain] {
        let bad=Fault.invalid
        guard !title.isEmpty,title.utf8.count<=120,!title.contains(where:{$0.isNewline}) else{throw bad}
        if let drawing {guard !drawing.isEmpty,drawing.utf8.count<=12288 else{throw bad}}
        var hasChat=false
        var count=0,fields=[String:Domain](),references=[Control]()
        func visit(_ list:[Control],_ depth:Int)throws {
            guard depth<=5,!list.isEmpty else{throw bad}
            for c in list {
                count+=1
                guard count<=64,(c.text?.utf8.count ?? 0)<=1024 else{throw bad}
                let id=c.id ?? ""
                if c.id != nil {guard !id.isEmpty,id.utf8.count<=48 else{throw bad}}
                if c.type != .row && c.type != .column && c.body != nil {throw bad}
                if c.type != .button && c.set != nil || c.type != .picker && c.options != nil {throw bad}
                if c.type != .dot && (c.size != nil || c.color != nil) {throw bad}
                switch c.type {
                case .row,.column:
                    guard c.id==nil,c.text==nil,let children=c.body,c.type != .row || children.count<=5 else{throw bad}
                    try visit(children,depth+1)
                case .chat,.status:
                    guard c.text==nil,c.id==nil else{throw bad}
                    if c.type == .chat {guard !hasChat else{throw bad};hasChat=true}
                case .text:guard c.text != nil,c.id==nil else{throw bad}
                case .dot:
                    guard (12...200).contains(c.size ?? 96),["blue","teal","orange","pink","purple","green"].contains(c.color ?? "teal") else{throw bad}
                    if c.id != nil {references.append(c)}
                case .button:
                    guard c.id != nil,c.set != nil,c.text?.isEmpty==false else{throw bad}
                    references.append(c)
                case .slider,.toggle,.picker:
                    guard c.id != nil,fields[id]==nil else{throw bad}
                    if c.type == .picker {
                        guard let list=c.options,(1...16).contains(list.count),Set(list).count==list.count,
                              list.allSatisfy({!$0.isEmpty && $0.utf8.count<=80}) else{throw bad}
                        fields[id] = .choices(list)
                    }else{fields[id] = c.type == .slider ? .percent:.flag}
                }
            }
        }
        try visit(body,1)
        for c in references {
            guard let field=fields[c.id ?? ""] else{throw bad}
            if c.type == .dot {guard case .percent=field else{throw bad}}
            else if !field.accepts(c.set ?? ""){throw bad}
        }
        return fields
    }
}
struct PanelFrame:Codable {
    var revision=UUID()
    var layout=UUID()
    var drawingID=UUID()
    var spec:PanelSpec
    var values:[String:String]
    var chat:PanelChat?
    var ack:PanelAck?
    var focus:Bool?
    var editConflict:Bool?
    static let limit=98304
    mutating func apply(_ poll:PanelPoll)throws {
        guard let id=poll.id,poll.seen==revision || poll.layout==layout else{return}
        guard let value=poll.value,try spec.domains()[id]?.accepts(value)==true else{throw PanelSpec.Fault.invalid}
        editConflict=poll.base.map{$0 != values[id] && value != values[id]}
        values[id]=value;revision=UUID()
    }
}
struct PanelPoll:Codable {
    var drawingStatus:String?
    var version=2
    var send:PanelSend?
    var layout:UUID?
    var seen:UUID?
    var id:String?
    var value:String?
    var base:String?
}

// A dedicated pair of pipes identifies one surface. The offer is opaque and
// bound by the host to one exact destination, not to a layout revision.
struct PanelSend:Codable {
    let event:UUID
    let offer:UUID
    let text:String
    static let limit=4096
}
struct PanelAck:Codable,Equatable {
    let event:UUID
    let accepted:Bool
}
struct PanelChat:Codable,Equatable {
    let offer:UUID
    let destination:String
    let full:Bool
    let running:Bool
    let status:String
    let restriction:String?
    let transcript:String
}

// One outstanding poll per connection. Remember the last authoritative values
// separately from local previews, including while an edit is in flight.
struct PanelEdits {
    var pending=[String:String]()
    private var sent:String?
    private(set) var baseline=[String:String]()
    mutating func take(_ id:String?)->String? {
        sent=id
        return id.flatMap{pending.removeValue(forKey:$0)}
    }
    mutating func merge(_ update:inout PanelFrame,previous:UUID?)->String? {
        defer{sent=nil}
        let old=baseline;baseline=update.values
        if previous != update.layout {
            let changed=sent != nil || !pending.isEmpty
            pending.removeAll()
            return changed ? "控件定义已切换，未确认的操作请重新核对。":nil
        }
        let conflict=update.editConflict==true || pending.keys.contains{$0 != sent && old[$0] != update.values[$0]}
        for (id,value) in pending {update.values[id]=value}
        return conflict ? "同一控件同时有修改，优先采用你的操作。":nil
    }
}
