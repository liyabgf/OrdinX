import SwiftUI

struct Excerpt:Codable,Equatable,Identifiable {
    var id=UUID()
    let name:String
    let version:Int
    let text:String
    let offset:Int
    var kind:String?=nil
    var kept:String?=nil
    var caption:String {
        if let kind{return name+" · "+kind+"（基于 v"+String(version)+"）"}
        return name+" · v"+String(version)
    }
    func payload()throws->Object{try object(JSONEncoder().encode(self))}
    static func decode(_ value:Any?)->Excerpt? {
        guard let dict=value as? Object,let raw=try? encoded(dict) else{return nil}
        return try? JSONDecoder().decode(Self.self,from:raw)
    }
}
struct Place:Codable,Identifiable,Equatable {
    var id:String {path}
    let path:String
    let title:String
    let file:String
    let base:Int
    let version:Int
    let pane:String
    let input:String
    let range:[Int]?
    let citation:Excerpt?
    var currentOnly:Bool?=nil
    var location:AgentLocation?=nil
    var inputFromWindow:Bool?=nil
    var pending:ProjectInputs?=nil
}
struct Library:Codable,Equatable,Sendable {
    var places:[Place]
    var address:String
    var model:String
    var streaming:Bool
    var unsent:String?
    var selectedAccount:UUID?=nil
    var unsentFromWindow:Bool?=nil
}

@MainActor extension Desk {
    var heading:String {
        if isDirect{return "OrdinX · 智能体"}
        if temporary{return "临时聊天"}
        guard let root else{return "新对话"}
        if root.path.hasPrefix(storage.path+"/"){
            return String((versions.last(where:{$0.goal != nil})?.goal ?? messages.first{$0.kind == .user}?.body ?? "新对话").prefix(30))
        }
        return root.lastPathComponent
    }
    func reloadShortcuts()throws{
        workspaceShortcuts=[]
        workspaceShortcuts=try ProjectCatalogue.shortcuts(storage).get()
    }
    func restoreCatalogue(_ catalogue:ProjectCatalogue){
        attempt{workspaceShortcuts=try catalogue.shortcuts.get()}
        attempt{
            if case .failure=catalogue.entries {unreadableLibrary=true}
            guard let library=try catalogue.entries.get() else{return}
            accept(library)
            provider=Provider(address:library.address,model:library.model,streaming:library.streaming)
            if let id=library.selectedAccount,let profile=space.profiles.first(where:{$0.id==id}){
                provider=profile.configuration
            }
            if !unsent.isEmpty {restoreInput(unsent,fromWindow:unsentFromWindow);pane = .talk}
        }
    }
    func boot(openLast:Bool=true){
        guard root==nil,recent.isEmpty else{return}
        let catalogue=ProjectCatalogue(storage)
        restoreCatalogue(catalogue)
        if let place=catalogue.last(openLast) {attempt{try openPlace(URL(fileURLWithPath:place.path,isDirectory:true))}}
    }
    func visit(_ url:URL)async throws{
        if let rooms {guard rooms.active===self else{throw CancellationError()};try await rooms.change(to:url);return}
        try openPlace(url)
    }
    func openPlace(_ url:URL)throws{
        try ready()
        if root != nil || !goal.isEmpty {try remember()}
        guard stagedImage==nil else{throw Problem("请先移除或发送待发图片")}
        let saved=recent.first{$0.path==url.path}
        if let known=saved?.location,try AgentLocation(url) != known {throw Problem("原项目已被替换，请核对项目目录。")}
        let oldTemporary=temporary
        let previousRoot=root
        temporary=false
        if root != url {attempt{try reloadShortcuts()}}
        do {try install(projectRead(url,saved:saved).snapshot())}catch{
            temporary=oldTemporary && root==previousRoot
            throw error
        }
        try clearTemp()
        try restorePlace(saved)
        if saved != nil {try remember()}
    }
    func restorePlace(_ saved:Place?)throws {
        guard let saved else{return}
        if let known=saved.location,known != loadedLocation {throw Problem("项目目录已改变。")}
        restoreInput(saved.input,fromWindow:saved.inputFromWindow==true && saved.location != nil)
        if let pending=saved.pending {
            let unresolved=pending.pending(versions.first{$0.id==pending.version}?.settlement)
            if !unresolved.isEmpty {
                restoreInput((unresolved+[saved.input]).filter{!$0.isEmpty}.joined(separator:"\n"),fromWindow:false)
                error="上次发送的文字已放回，请先核对项目记录和外部结果。"
            }
        }
        if saved.base==base && versions.contains(where:{$0.id==saved.version}) {
            pane=Pane.restored(saved.pane)
            if let pair=saved.range,pair.count==2,pair[0]>=0,pair[1]>=0,
               pair[0]<=text.utf16.count,pair[1]<=text.utf16.count-pair[0],
               let range=Range(NSRange(location:pair[0],length:pair[1]),in:text) {
                selection=TextSelection(range:range)
            }
            citation=saved.citation
            currentOnly=saved.currentOnly ?? false
        }
    }
    func clearTemp()throws {
        if let folder=tempContainer {
            try FileManager.default.removeItem(at:folder)
            tempContainer=nil
        }
    }
    func blank(_ ephemeral:Bool)async throws{
        if let rooms {guard rooms.active===self else{throw CancellationError()};try await rooms.change(temporary:ephemeral);return}
        try ready()
        if stagedImage != nil {throw Problem("请先移除或发送待发图片")}
        try remember()
        try clearTemp()
        returnToChat()
        temporary=ephemeral
        root=nil;selected=0;base=0;versions=[];files=[];messages=[];peers=[:]
        cancelHistory();historyStart=0;clearDocument();restoreInput(ephemeral ? "":unsent,fromWindow:unsentFromWindow);citation=nil;inspecting=nil;pending=nil;pendingAttachments=[];pane = .talk
    }
    func startChat()throws {
        let fm=FileManager.default
        let folder=(temporary ? fm.temporaryDirectory : storage).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        if temporary{tempContainer=folder}
        let source=folder.appendingPathComponent("empty")
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        let project=folder.appendingPathComponent("chat")
        _=try Core.call(["init",source.path,project.path])
        let question=goal,photo=stagedImage,quote=citation,shared=inputFromWindow
        defer{restoreInput(question,fromWindow:shared);stagedImage=photo;citation=quote}
        goal=""
        try load(project)
        if !temporary {unsent="";unsentFromWindow=false}
    }
    func quoteSelection(){
        guard !locked,!filename.isEmpty,case .selection(let range)=selection?.indices,!range.isEmpty else{return}
        citation=Excerpt(name:filename,version:selected,text:String(text[range]),offset:NSRange(range,in:text).location,kind:dirty ? "手改选段":nil)
        pane = .split
        scheduleRemember()
    }
    func showSource(_ item:Excerpt){
        attempt{
            try ready()
            guard let v=versions.first(where:{$0.id==item.version}) else {throw Problem("未找到原版本")}
            browse(v.id,name:item.name,reveal:true,source:item)
        }
    }
    func stage(_ image:NSImage,name:String)throws{
        guard !locked,let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),
              let data=bitmap.representation(using:.png,properties:[:]) else{throw Problem("无法准备这张图片")}
        stagedImage=data
        stagedName=name
    }
    func pasteImage(){
        attempt{
            guard let image=NSImage(pasteboard:NSPasteboard.general) else{throw Problem("剪贴板里没有图片")}
            try stage(image,name:"粘贴的图片")
        }
    }
    func prepareImage(_ name:String,read:@escaping @Sendable ()throws->Data){
        guard !locked else{return}
        let target=editTarget
        inspect(image:true,{_ in try ProjectImage.png(read())}){[self] bytes in
            guard !locked,target==editTarget else{throw Problem("输入已改变，请重新选择图片。")}
            stagedImage=bytes;stagedName=name
        }
    }
    func attach(_ url:URL){
        attempt{
            try ready()
            guard rooms==nil || rooms?.active===self else{return}
            if ["png","jpg","jpeg","heic","webp","gif"].contains(url.pathExtension.lowercased()){
                prepareImage(url.lastPathComponent){try Data(contentsOf:url)}
                return
            }
            if root==nil {try startChat()}
            add(url,attachment:true)
        }
    }
    func retain(_ body:String){
        guard !dirty,!locked,selected==base else{error="请先回到当前版本并保存修改";return}
        let name="摘录-"+UUID().uuidString.prefix(6)+".md"
        commit(.create(name,body))
        pane = .split
    }
}
