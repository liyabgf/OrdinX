import SwiftUI

struct Line:Identifiable,Sendable {
    var id=UUID()
    enum Kind:Sendable {case user,answer,preface,stopped,interrupted,candidate,other}
    var kind:Kind = .other
    let who:String
    let body:String
    private var stopNotice:String?
    var sharedBody:String {
        kind == .stopped ? (stopNotice ?? "本轮已停止，重试前请先核对实际结果。"):body
    }
    static func stopped(_ receipt:Object,version:Int?=nil)->Line {
        var line=speech(.stopped,Provider.stopMessage(receipt,version:version))
        line.stopNotice=Provider.stopNotice(receipt,version:version)
        return line
    }
    var steps=[Line]()
    var turn:Int?
    var result:Version?
    var detail:String?
    var output:ProjectOutput?
    var unsuccessful=false
    var citation:Excerpt?
    var imageData:Data?
    var external:ServiceSuggestion?
    var suggestion:JobOffer?
    var accessReason:String?
    var accessTarget:Recipient?
    var accessGeneration:UUID?
    private var proposalData:Data?
    var proposal:Object? {proposalData.flatMap{try? object($0)}}
    static func grouped(_ messages:[Line])->[Line] {
        var rows=[Line]()
        for line in messages {
            if line.who=="操作" || line.who=="结果" {
                if rows.last?.steps.isEmpty != false {
                    var row=Line("记录","")
                    row.id=line.id
                    rows.append(row)
                }
                rows[rows.count-1].steps.append(line)
            }else{rows.append(line)}
        }
        return rows
    }
    static func speech(_ kind:Kind,_ body:String)->Line {
        let name:String
        switch kind {
        case .user:name="我"
        case .answer,.preface:name="OrdinX"
        case .stopped:name="停止"
        case .candidate:name="候选"
        case .interrupted:name="中断"
        case .other:name="记录"
        }
        var line=Line(name,body);line.kind=kind;return line
    }
    init(_ who:String,_ body:String,_ proposal:Object?=nil){
        self.who=who
        self.body=body
        proposalData=proposal.flatMap{try? encoded($0)}
    }
}
struct Version:Identifiable,Sendable {
    let id:Int
    let state:String
    let files:URL
    let parent:Int
    var changes:[String:String]
    var ownerReceipt:ReviewResult?
    var settlementData:Data?
    var settlement:Object? {settlementData.flatMap{try? object($0)}}
    var adopted=false
    var deferredChanges=false
    var hasChanges:Bool {deferredChanges || !changes.isEmpty}
    var changeNames=[String]()
    var changedFiles=[String]()
    var pages=[String]()
    var documents=[String]()
    var source:Int?
    var scope:ConversationScope?
    var model:String? {scope?.model}
    var permission:UUID? {scope?.access}
    var goal:String?
    var inputVersion:Int { source ?? parent }
    var title:String {
        if adopted {return "v\(id) · 已采用"}
        let kind=["review":"候选","returned":"模型","edited":"手动","restored":"恢复","imported":"原件","stopped":"已停止","unsaved":"未保存"][state] ?? "中断"
        return "v\(id) · \(kind)"
    }
}
extension Version:Equatable {
    static func ==(a:Version,b:Version)->Bool {a.id==b.id}
    var isCandidate:Bool {state=="review" || state=="stopped" && hasChanges}
}
struct WorkspaceShortcut:Codable,Identifiable,Equatable {
    var id=UUID()
    var title:String
    let project:String
    var version:Int
    let file:String
    var date=Date()
}

@MainActor final class Desk:ObservableObject {
    private(set) var composerRevision=UUID()
    private(set) var loadedLocation:AgentLocation?
    @Published var turn=TurnState()
    var onBackgroundSettled:((Desk)->Void)?
    var pendingProject:ProjectInputs?
    @Published var presentation=PresentationState()
    weak var rooms:Rooms?
    private lazy var localSpace=Space(storage)
    var space:Space{rooms?.space ?? localSpace}
    @Published var accessEditor:Access?
    @Published var accessContext:String?
    @Published var reviewedAccessTurn:Int?
    @Published var currentOnly=false
    var chatWidth:CGFloat {get{presentation.chatWidth} set{presentation.chatWidth=newValue}}
    var measuredWidth:Bool {get{presentation.measuredWidth} set{presentation.measuredWidth=newValue}}
    var lastAnswer:String?
    var pendingPreview:Data?
    var pendingPreviewNote:String?
    // Keep a failed revocation effective even if the binding is reloaded.
    private static var blockedFullAccess=Set<UUID>()
    var fullAccessID:UUID? {
        guard !background,!temporary,let rooms,rooms.all.contains(where:{$0===self}),
              let id=rooms.space.agentHome?.fullAccess,!Self.blockedFullAccess.contains(id) else{return nil}
        return id
    }
    var computerEnabled:Bool {fullAccessID != nil}
    func allowFullAccess(for recipient:Recipient)throws {
        guard let rooms,!locked,!background,!temporary,canTalk,space.agentHome?.fullAccess==nil,
              !recipient.name.isEmpty,try Recipient(provider)==recipient,
              isDirect || rooms.active===self,
              !rooms.all.contains(where:{$0.scopePrompt != nil || (!$0.temporary && $0.engine != nil)})
        else{throw Problem("请核对当前模型，等待普通对话任务结束后再开启。")}
        try space.setFullAccess(UUID())
    }
    @discardableResult func revokeFullAccess()->String? {
        guard let rooms,rooms.all.contains(where:{$0===self}),let id=space.agentHome?.fullAccess else{return nil}
        Self.blockedFullAccess.insert(id)
        for desk in rooms.all {
            if desk.runningFullAccess==id {desk.stop()}
            desk.objectWillChange.send()
        }
        do {
            try space.setFullAccess(nil)
            Self.blockedFullAccess.remove(id)
            return nil
        }
        catch {
            let warning="本次运行已阻止完全权限，但撤销未保存，重启可能重新开启。请检查绑定并重试。"+error.localizedDescription
            space.issue=warning
            return warning
        }
    }
    func requireFullAccess(_ id:UUID?,_ child:Core)throws {
        try Task.checkCancellation()
        try checkRunIdentity()
        guard let id,fullAccessID==id,engine===child,!stopping,canTalk,
              rooms?.projects.contains(where:{$0.scopePrompt != nil}) != true else{throw Problem("完全权限已失效")}
    }
    var toolNames=[String]()
    var background=false
    var mandateAllowsWeb=false
    @Published var scopePrompt:ScopePrompt?
    var runScope:ProjectScope?
    var turnScopes=[ScopedGrant]()
    var usedScopes=Set<UUID>()
    var callLimit:Int?
    let online=Online()
    var selfID:ObjectIdentifier{ObjectIdentifier(self)}
    @Published var hasUpdate=false
    @Published var saving:Kept?
    var saveTargets=[Kept]()
    var personalSpaceOpen:Bool {get{presentation.personalSpaceOpen} set{presentation.personalSpaceOpen=newValue}}
    var rightSidebar:Bool {get{presentation.rightSidebar} set{presentation.rightSidebar=newValue}}
    var workspace:WorkspaceShortcut? {get{presentation.workspace} set{presentation.workspace=newValue}}
    var workspaceOnRight:Bool {get{presentation.workspaceOnRight} set{presentation.workspaceOnRight=newValue}}
    var workspaceFull:Bool {workspace != nil && !workspaceOnRight}
    func returnToChat(){
        personalSpaceOpen=false
        rightSidebar=false
        workspace=nil
        workspaceOnRight=false
        pane = .talk
    }
    @Published var workspaceShortcuts=[WorkspaceShortcut]()
    @Published var serviceOffer:ServiceSuggestion?
    @Published var offer:JobOffer?
    private var collisionTarget:ProjectEditTarget?
    private var collisionAttachment=false
    @Published var collision:URL?
    @Published var shares=[SavedShare]() {didSet{composerRevision=UUID()}}
    @Published var latestDelivery:Int?
    @Published var reviewing:Version?
    @Published var picked:Excerpt?
    var pane:Pane {get{presentation.pane} set{presentation.pane=newValue}}
    @Published var temporary=false
    var unsent=""
    var unsentFromWindow=false
    @Published var recent=[Place]()
    @Published var citation:Excerpt? {didSet{composerRevision=UUID()}}
    @Published var inspecting:Excerpt?
    @Published var stagedImage:Data? {didSet{composerRevision=UUID()}}
    @Published var stagedName="" {didSet{composerRevision=UUID()}}
    @Published var pendingAttachments=[String]() {didSet{composerRevision=UUID()}}
    var showList:Bool {get{presentation.showList} set{presentation.showList=newValue}}
    var tempContainer:URL?
    var persistence:Task<Void,Never>?
    var alternateStorage:URL?
    var storage:URL {alternateStorage ?? defaultStorage}
    var defaultStorage:URL {Self.hostStorage}
    static var hostStorage:URL {
        #if PROBE
        guard let directory=ProcessInfo.processInfo.environment["ORDINX_TEST_STORAGE"] else{
            preconditionFailure("Missing isolated probe storage")
        }
        return URL(fileURLWithPath:directory,isDirectory:true)
        #else
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("OrdinX-Public")
        #endif
    }
    @Published var selection:TextSelection?
    var hasSelection:Bool{
        if case .selection(let range)=selection?.indices {return !range.isEmpty}
        return false
    }
    var pendingDraft:Bool {
        guard let v=version else{return false}
        return v.id != base && v.parent==base && (v.state=="stopped" || v.state=="review")
    }
    var transcript:[Line] {Line.grouped(messages)}
    @Published var root:URL?
    var reviewNotice:ReviewResult?
    @Published var versions=[Version]()
    @Published var base=0
    @Published var selected=0
    var pageNames=[String]()
    var fileIndex=Set<String>()
    @Published var files=[String]()
    @Published var filename=""
    @Published var original=""
    private(set) var editorRevision=UUID()
    @Published var text="" {didSet{editorRevision=UUID()}}
    @Published var previous:String?
    var picture:Data?
    @Published var binary=false
    @Published var compare=false
    @Published var preview=false
    private(set) var transcriptRevision=UUID()
    @Published var messages=[Line](){didSet{transcriptRevision=UUID()}}
    var typingTarget:ProjectTarget?
    // Only the exact text saved by the independent window can be echoed to it.
    // Any other assignment (including a returned supplement) revokes that flag.
    private(set) var inputFromWindow=false
    private(set) var reviewWindowInput=false
    @Published var goal="" {didSet{
        composerRevision=UUID();inputFromWindow=false
        if goal.isEmpty {typingTarget=nil;reviewWindowInput=false}
    }}
    func restoreInput(_ text:String,fromWindow:Bool){
        goal=text
        typingTarget=nil
        inputFromWindow=fromWindow && !text.isEmpty
        reviewWindowInput=inputFromWindow
    }
    @Published var importSummary=[String]()
    @Published var error:String?
    @Published var peers=Object()
    @Published var provider=Provider()
    let stream=ReplyStream()
    @Published var direct=DirectDraft()
    var dialogue=[DirectLine]()
    @Published var directReference:DirectReference?
    @Published var pendingRecovery=false
    var flight:DirectFlight?
    var dialogueUnreadable=false,draftUnreadable=false
    @Published var draftSaveError:String?
    var unreadableLibrary=false
    @Published var historyStart=0
    @Published var historyJob:ProjectJob?
    @Published var browsing:ProjectJob?
    @Published var preparingImage=false
    @Published var savingText=false
    @Published var busy=false
    @Published var pending:Object?
    var sheet:String {get{presentation.sheet} set{presentation.sheet=newValue}}
    var dirty:Bool { text != original }
    var locked:Bool { engine != nil || busy }
    var version:Version? {versions.first{$0.id==selected}}
    var current:URL? { filename.isEmpty ? nil : version?.files.appendingPathComponent(filename,isDirectory:false) }

    func attempt(_ work:()throws->Void){
        do {try work()}catch{self.error=error.localizedDescription}
    }
    func navigate(_ action:@escaping @MainActor ()async throws->Void){
        let activation=rooms?.activation
        Task {
            guard rooms?.activation==activation else{return}
            do{try await action()}
            catch is CancellationError {}catch{if rooms?.activation==activation {self.error=error.localizedDescription}}
        }
    }
    func preparePage(_ value:String,name:String,version:Int)->Excerpt {
        Excerpt(name:name,version:version,text:value,offset:0,kind:"页面选择")
    }
    func acceptPage(_ item:Excerpt){
        guard !locked,item.version==selected,item.name==filename else{error="页面已切换，请重新选择";return}
        citation=item;pane = .split;scheduleRemember()
    }
    func ready()throws {
        if locked {throw Problem("请先停止正在运行的任务")}
        if dirty {throw Problem("请先保存或放弃右侧修改")}
    }
    func choose(create:Bool){
        attempt{
            guard !busy else{return}
            let panel=NSOpenPanel()
            panel.canChooseDirectories=true
            panel.canChooseFiles=false
            panel.prompt=create ? "导入副本":"打开"
            panel.message=create ? "选择要复制的材料文件夹，包含隐藏文件。":"选择 OrdinX 项目，或选择普通文件夹导入副本。"
            guard panel.runModal() == .OK,let folder=panel.url else{return}
            if !create && Self.hasProjectMarker(folder) {navigate{try await self.visit(folder)}}
            else {newProject(source:folder)}
        }
    }
    static func hasProjectMarker(_ folder:URL)->Bool {
        let fm=FileManager.default
        return fm.fileExists(atPath:folder.appendingPathComponent("ordinx.lock").path)
            || fm.fileExists(atPath:folder.appendingPathComponent("versions/0/receipt.json").path)
    }
    static func importIssue(source:URL?,destination:URL)->String? {
        let fm=FileManager.default
        if let source {
            let root=source.standardizedFileURL.resolvingSymlinksInPath()
            let parent=destination.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            var relationship=FileManager.URLRelationship.other
            try? fm.getRelationship(&relationship,ofDirectoryAt:root,toItemAt:parent)
            if relationship != .other || parent.pathComponents.starts(with:root.pathComponents) {
                return "副本不能放在原文件夹里。请点「更改位置」选择上一级或其他文件夹。"
            }
        }
        if (try? fm.attributesOfItem(atPath:destination.path)) != nil {
            return "这个位置已有同名文件或文件夹，请换一个名称。"
        }
        return nil
    }
    static func availableProjectName(_ preferred:String,in folder:URL)->String {
        var name=preferred
        var number=2
        let fm=FileManager.default
        while (try? fm.attributesOfItem(atPath:folder.appendingPathComponent(name).path)) != nil {
            name=preferred+" "+String(number)
            number+=1
        }
        return name
    }
    static func projectDestination(source:URL?,parent:URL,name:String)throws->URL {
        let clean=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty,clean != ".",clean != "..",!clean.contains("/"),!clean.contains(":") else{
            throw Problem("请填写有效的项目名称。")
        }
        let url=parent.appendingPathComponent(clean,isDirectory:true)
        if let issue=importIssue(source:source,destination:url){throw Problem(issue)}
        return url
    }
    private func chooseDestination(_ source:URL?)->URL? {
        var parent=source?.deletingLastPathComponent() ?? FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        let preferred=(source?.lastPathComponent ?? "我的项目")+" · OrdinX"
        var name=Self.availableProjectName(preferred,in:parent)
        var issue=""
        while true {
            let dialog=NSAlert()
            dialog.messageText=source == nil ? "新建空项目":"导入「"+(source?.lastPathComponent ?? "")+"」的副本"
            let notice=source == nil ? "":"\n保留普通文件（含隐藏文件），跳过 node_modules、.git、链接与特殊文件。副本与原目录独立。"
            dialog.informativeText=issue+"存放位置  "+parent.path+notice
            let field=NSTextField(frame:NSRect(x:0,y:0,width:360,height:26))
            field.placeholderString="项目名称"
            field.stringValue=name
            dialog.accessoryView=field
            dialog.window.initialFirstResponder=field
            dialog.addButton(withTitle:source == nil ? "新建":"导入副本")
            dialog.addButton(withTitle:"更改位置…")
            dialog.addButton(withTitle:"取消").keyEquivalent="\u{1b}"
            let response=dialog.runModal()
            name=field.stringValue
            if response == .alertSecondButtonReturn {
                let panel=NSOpenPanel()
                panel.canChooseFiles=false
                panel.canChooseDirectories=true
                panel.canCreateDirectories=true
                panel.directoryURL=parent
                panel.prompt="选择存放位置"
                if panel.runModal() == .OK,let chosen=panel.url {
                    parent=chosen
                    name=Self.availableProjectName(name.isEmpty || name.contains("/") || name.contains(":") ? preferred:name,in:parent)
                    issue=""
                }
            }else if response == .alertFirstButtonReturn {
                do{return try Self.projectDestination(source:source,parent:parent,name:name)}
                catch{issue=error.localizedDescription+"\n"}
            }else{return nil}
        }
    }
    func newProject(source:URL?=nil){
        attempt{
            guard !locked else{throw Problem("请先切到新对话再新建项目")}
            guard let destination=chooseDestination(source) else{return}
            let empty=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            if source == nil {try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:false)}
            busy=true
            Task {
                defer{busy=false}
                do {
                    let omitted=try await Task.detached { () throws -> [String] in
                        defer{if source == nil {try? FileManager.default.removeItem(at:empty)}}
                        let result=try Core.call([source == nil ? "init":"import",(source ?? empty).path,destination.path])
                        return result["skipped"] as? [String] ?? []
                    }.value
                    busy=false
                    try await visit(destination)
                    if !omitted.isEmpty {
                        let owner=rooms?.active ?? self
                        owner.importSummary=omitted
                    }
                }catch{self.error=error.localizedDescription}
            }
        }
    }
    func projectRead(_ url:URL,preservingEditor:Bool=false,keepSelection:Bool=false,saved:Place?=nil)->ProjectRead {
        let keep=preservingEditor && (keepSelection || dirty || preview || hasSelection)
        return ProjectRead(url:url,expected:root==url ? loadedLocation:saved?.location,showAccess:!temporary && !background,
                           saved:saved,selected:keep ? selected:nil,filename:root==url ? filename:"",acceptedOnly:background)
    }
    func load(_ url:URL,preservingEditor:Bool=false,keepSelection:Bool=false)throws {
        if root != url {attempt{try reloadShortcuts()}}
        let request=projectRead(url,preservingEditor:preservingEditor,keepSelection:keepSelection)
        try install(request.snapshot(),keep:request.selected != nil)
    }
    // Re-read only if the owner changed which file to preserve while scanning.
    // A parked desk remains the owner of its own completion across activations.
    func refreshProject(_ url:URL,preservingEditor:Bool)async throws {
        let location=loadedLocation,baseline=base,editor=editorRevision
        while true {
            let preserve=preservingEditor || editor != editorRevision
            let request=projectRead(url,preservingEditor:preserve)
            let snapshot=try await ProjectIO.run{try request.read($0)}
            guard root==url,loadedLocation==location,base==baseline,busy else{throw Problem("刷新期间项目已改变。")}
            let current=projectRead(url,preservingEditor:preservingEditor || editor != editorRevision)
            if current.selected != request.selected || current.filename != request.filename {continue}
            try install(snapshot,keep:current.selected != nil)
            return
        }
    }
    func install(_ snapshot:ProjectSnapshot,keep:Bool=false,preserveBuffer:Bool=false)throws {
        cancelBrowse()
        let url=snapshot.url,switching=root != url,takeover=snapshot.takeover
        guard try AgentLocation(url)==snapshot.location else{throw Problem("项目已切换")}
        let links=try object(snapshot.peers)
        cancelHistory()
        var history=snapshot.history
        let buffer=text,oldName=filename,oldSelection=selection,oldPreview=preview,oldCompare=compare,oldPane=pane,wasDirty=dirty
        let lastPick=picked
        if root != url {
            goal="";citation=nil;stagedImage=nil;inspecting=nil;pendingAttachments=[]
            filename=""
        }
        if switching {reviewNotice=nil;latestDelivery=nil;reviewedAccessTurn=nil;currentOnly=false;returnToChat()}
        // Preserve row identity across the receipt refresh so reading and
        // disclosure positions in earlier turns survive a background reply.
        if !switching && historyStart==snapshot.historyStart{
            for i in 0..<min(messages.count,history.count) {
                guard messages[i].who==history[i].who && messages[i].body==history[i].body else{break}
                history[i].id=messages[i].id
            }
        }
        historyStart=snapshot.historyStart
        loadedLocation=snapshot.location
        root=url;peers=links;versions=snapshot.versions;base=snapshot.head;messages=history
        apply(snapshot.selection,preserveBuffer:preserveBuffer)
        if keep {
            if filename==oldName {
                if wasDirty {text=buffer}
                selection=oldSelection;preview=oldPreview;compare=oldCompare;picked=lastPick
            }
            pane=oldPane
        }else if workspace==nil {
            if takeover != nil {pane = .split}
            else if switching {pane=files.isEmpty ? .talk:.split}
        }
        if !temporary {scheduleRemember()}
    }
    func apply(_ value:ProjectSelection,preserveBuffer:Bool=false){
        if let item=value.details,let index=versions.firstIndex(where:{$0.id==item.id}) {versions[index]=item}
        fileIndex=value.fileIndex;pageNames=value.pages;files=value.files;selected=value.number
        if preserveBuffer && value.document.name==filename {
            // Keep the editor (including undo/selection) untouched. The
            // submitted revision, not the buffer now on screen, is clean.
            original=value.document.contents;previous=value.document.previous
        }else{apply(value.document)}
    }
    func clearDocument(){cancelBrowse();pageNames=[];fileIndex=[];apply(ProjectDocument("",version:nil,versions:[]))}
    private func apply(_ value:ProjectDocument){
        picked=nil;selection=nil;filename=value.name;compare=false;preview=value.preview;previous=value.previous;picture=value.picture;binary=value.binary
        text=value.contents;original=value.contents
    }
    func openInteractiveCandidate(_ version:Version,_ name:String,side:Bool=false)throws {
        guard !temporary,let root,versions.contains(where:{$0.id==version.id && $0.files==version.files}),
              ["html","htm"].contains((name as NSString).pathExtension.lowercased()),
              version.changedFiles.contains(name) || (selected==version.id && files.contains(name)) else{
            throw Problem("此页面不在当前项目版本中")
        }
        let shortcut=currentWorkspaces.first{$0.file==name && $0.version==version.id}
            ?? WorkspaceShortcut(title:(name as NSString).deletingPathExtension,project:root.path,version:version.id,file:name)
        try showPage(shortcut,side:side)
    }
    private func showPage(_ shortcut:WorkspaceShortcut,side:Bool)throws{
        guard !temporary,versions.contains(where:{$0.id==shortcut.version}),
              shortcut.project==root?.path,["html","htm"].contains((shortcut.file as NSString).pathExtension.lowercased()) else{
            throw Problem("空间所属的项目或版本已改变")
        }
        cancelBrowse()
        personalSpaceOpen=false
        rightSidebar=false
        pane = .talk
        workspaceOnRight=side
        workspace=shortcut
    }
    var currentWorkspaces:[WorkspaceShortcut] {
        guard let root else{return []}
        return workspaceShortcuts.filter{$0.project==root.path}.sorted{$0.date>$1.date}
    }
    func pinWorkspace(_ version:Version,name:String,title:String?=nil)throws {
        guard !temporary,let root,["html","htm"].contains((name as NSString).pathExtension.lowercased()),
              version.changedFiles.contains(name) || (version.id==selected && files.contains(name)) else {
            throw Problem("只能固定当前项目中的 HTML 工作成果")
        }
        guard versions.contains(where:{$0.id==version.id && $0.files==version.files}) else{throw Problem("工作空间所属版本已改变")}
        try reloadShortcuts()
        let clean=(title ?? (name as NSString).deletingPathExtension).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else{throw Problem("请给工作空间一个名字")}
        var updated=workspaceShortcuts
        if let index=updated.firstIndex(where:{$0.project==root.path && $0.file==name}){
            updated[index].title=clean;updated[index].version=version.id;updated[index].date=Date()
        }else{updated.insert(WorkspaceShortcut(title:clean,project:root.path,version:version.id,file:name),at:0)}
        try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(updated).write(to:storage.appendingPathComponent("workspace-shortcuts.json"),options:.atomic)
        workspaceShortcuts=updated
        if workspace?.file==name && workspace?.version==version.id {
            workspace=currentWorkspaces.first{$0.file==name && $0.version==version.id}
        }
    }
    func removeWorkspace(_ shortcut:WorkspaceShortcut)throws {
        try reloadShortcuts()
        guard currentWorkspaces.contains(where:{$0.id==shortcut.id}) else{throw Problem("这个入口已移除")}
        let updated=workspaceShortcuts.filter{$0.id != shortcut.id}
        try JSONEncoder().encode(updated).write(to:storage.appendingPathComponent("workspace-shortcuts.json"),options:.atomic)
        workspaceShortcuts=updated
        if workspace?.id==shortcut.id {returnToChat()}
    }
    func renameWorkspace(_ shortcut:WorkspaceShortcut,title:String)throws {
        try reloadShortcuts()
        guard currentWorkspaces.contains(where:{$0.id==shortcut.id}) else{throw Problem("这个入口已移除")}
        let value=title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty else{throw Problem("名称不能为空")}
        var updated=workspaceShortcuts
        guard let index=updated.firstIndex(where:{$0.id==shortcut.id}) else{throw Problem("这个空间已从左侧移除")}
        updated[index].title=value
        try JSONEncoder().encode(updated).write(to:storage.appendingPathComponent("workspace-shortcuts.json"),options:.atomic)
        workspaceShortcuts=updated
        if workspace?.id==shortcut.id {workspace=updated[index]}
    }
    func openWorkspace(_ shortcut:WorkspaceShortcut,side:Bool=false)throws {
        guard let current=currentWorkspaces.first(where:{$0.id==shortcut.id}) else{
            throw Problem("这个空间已移除")
        }
        try showPage(current,side:side)
    }
    func add(_ url:URL,attachment:Bool=false){
        attempt{
            try ready()
            guard selected==base else{throw Problem("请先返回当前版本")}
            guard root != nil else{throw Problem("请先打开项目")}
            cancelBrowse()
            if fileIndex.contains(url.lastPathComponent){
                collisionTarget=editTarget;collisionAttachment=attachment;collision=url;return
            }
            commit(.add(url,url.lastPathComponent,false,attachment:attachment))
        }
    }
    func resolveCollision(_ url:URL,replace:Bool){
        guard collision==url else{return}
        guard collisionTarget==editTarget,!locked,!dirty,selected==base else{
            collision=nil;error="稿件已改变，请重新添加文件。";return
        }
        let suffix=url.pathExtension.isEmpty ? "":"."+url.pathExtension
        let name=replace ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent+"-"+String(UUID().uuidString.prefix(6))+suffix
        collision=nil
        commit(.add(url,name,replace,attachment:collisionAttachment))
    }
    func send(at target:ProjectTarget?=nil){
        guard !goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}
        do{
            if background {try submit(goal,native:nil)}
            else {
                let expected=target ?? projectTarget
                guard !needsProjectConfirmation(expected) else{throw Problem("发送目标已改变，请先确认。")}
                try submitProject(goal,at:expected)
            }
        }
        catch is ModelSetupRequired {sheet="model"}
        catch{self.error=error.localizedDescription}
    }
}
