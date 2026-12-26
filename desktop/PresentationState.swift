import Foundation

enum Pane:String {
    case talk="对话",split="并排"
    static func restored(_ name:String)->Pane {
        // The former full-screen document view now opens beside the conversation.
        name=="作品" ? .split : (Pane(rawValue:name) ?? .talk)
    }
}

struct PresentationState {
    var personalSpaceOpen=false
    var rightSidebar=false
    var workspace:WorkspaceShortcut?
    var workspaceOnRight=false
    var pane:Pane = .talk
    var showList=false
    var sheet=""
    var chatWidth:CGFloat=640
    var measuredWidth=false
}
