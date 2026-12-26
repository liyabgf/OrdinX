import Foundation

// Local launch choice only. All built-in surfaces submit against the same frozen host target.
enum ProjectSurface:String {
    case project, writing, classicChat
    var title:String {
        switch self {
        case .project:return "独立项目窗"
        case .writing:return "同写"
        case .classicChat:return "Classic 对话（独立）"
        }
    }
}

// A command consumes one host offer. Sending never carries new text: the
// owner submits exactly the acknowledged composer revision for this offer.
struct ProjectPoll:Codable {
    static let version=5
    var protocolVersion=version
    var command:ProjectCommand?
    var browse:UUID?
    var submit:ReviewSubmission?
    var checkpoint:DraftRequest?
}
struct DraftBody:Codable,Equatable,Sendable {
    static let limit=262144
    var text:String
    var start=0,length=0
    var scroll=0.0
    var valid:Bool {
        text.utf8.count<=Self.limit && !text.utf8.contains(0) && start>=0 && length>=0 && start<=text.utf16.count && length<=text.utf16.count-start && scroll.isFinite && (0...1).contains(scroll)
    }
}
struct DraftRequest:Codable,Sendable {
    let ticket:UUID
    let revision:UUID?
    let body:DraftBody? // nil: explicitly discard the matching checkpoint
}
struct DraftReply:Codable,Equatable,Sendable {
    var success=false
    var revision:UUID?
}
struct DraftPage:Codable,Equatable,Sendable {
    let ticket:UUID
    let revision:UUID?
    let base:Int
    let current:Int
    let body:DraftBody
    let conflict:Bool
    let live:String?
}
struct ReviewSubmission:Codable,Sendable {
    let ticket:UUID
    var revision:UUID?
}
struct ReviewOffer:Codable,Equatable,Sendable {
    let ticket:UUID
    let label:String
    let editing:Bool
}
struct ReviewResult:Codable,Equatable,Sendable {
    let ticket:UUID
    let message:String
    var committed:Int?
}
struct ProjectCommand:Codable,Equatable {
    enum Operation:Codable,Equatable {case save(String), send, open(UUID)}
    let offer:UUID
    let operation:Operation
}
struct ProjectChoice:Codable,Identifiable,Equatable {
    enum Kind:String,Codable {case blank, running, updated, parked, recent}
    let id:UUID
    let title:String
    let kind:Kind
    let hasInput:Bool
}
struct WindowInput:Codable,Equatable {
    let revision:UUID
    let text:String
}
struct ProjectFrame:Codable,Equatable {
    struct Row:Codable,Identifiable,Equatable {
        let id:UUID
        let who:String
        let body:String
    }
    enum Ack:String,Codable {case accepted, rejected}
    let offer:UUID
    let page:UUID
    let input:WindowInput?
    let choices:[ProjectChoice]
    let navigationIssue:String?
    let title:String
    let destination:String
    let source:Int
    let run:UUID?
    let phase:String
    let waiting:Int
    let rows:[Row]
    let trimmed:Bool
    let live:String
    let restriction:String?
    let ack:Ack?
    var catalogue:UUID?
    var result:BrowsePage?
    var outcome:ReviewResult?
    var receipt:String?
    var saved:DraftReply?
    var focus:Bool?
    static let maxText=16384
    static let maxRequest=1600000
    // 64 KiB transcript + 24 KiB live + 16 KiB composer + bounded titles,
    // including JSON's worst-case 6x expansion for control characters.
    static let maxReply=4500000 // preview + checkpoint + current text
}

// Only the host can resolve a row or continuation. Replies are transient,
// never part of the ordinary transcript poll or composer acknowledgement.
struct BrowsePage:Codable,Equatable,Sendable {
    struct Row:Codable,Identifiable,Equatable,Sendable {
        let id:UUID
        let title:String
        let detail:String
        let available:Bool
    }
    var title:String
    var note=""
    var rows=[Row]()
    var text:String?
    var drafts:UUID?
    var draft:DraftPage?
    var compare:UUID?
    var action:ReviewOffer?
    var current:UUID?
    var candidate:UUID?
    var back:UUID?
    var previous:UUID?
    var next:UUID?
}
