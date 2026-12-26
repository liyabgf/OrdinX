import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit
import SwiftUI
import Security

// No open panel / security-scoped grant: check the host's existing access.
enum FileReadCheck {
    static func test(_ path:String)->String {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else{return "请输入绝对路径"}
        func failure(_ code:Int32)->String {
            switch code {
            case ENOENT:return "路径不存在，临时文件可能已清理"
            case EACCES,EPERM:return "系统拒绝读取（\(code)），请核对文件及隐私权限"
            default:return "无法读取："+String(cString:strerror(code))
            }
        }
        var info=stat()
        guard lstat(path,&info)==0 else{return failure(errno)}
        guard (info.st_mode & S_IFMT)==S_IFREG else{return "仅支持普通文件，不跟随末级链接"}
        let fd=Darwin.open(path,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW)
        guard fd>=0 else{return failure(errno)}
        defer{Darwin.close(fd)}
        guard fstat(fd,&info)==0 else{return failure(errno)}
        guard (info.st_mode & S_IFMT)==S_IFREG else{return "仅支持普通文件"}
        var byte:UInt8=0
        let n=Darwin.read(fd,&byte,1)
        if n<0{return failure(errno)}
        return n==0 ? "可打开，文件为空":"当前宿主可读此文件（不代表全盘权限）"
    }
}

enum ComputerAccess {
    // Inspect the running process, not a potentially replaced bundle on disk.
    static let signingSummary:String = {
        var code:SecCode?
        var image:SecStaticCode?
        var info:CFDictionary?
        guard SecCodeCopySelf([], &code)==errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &image)==errSecSuccess, let image,
              SecCodeCopySigningInformation(image, SecCSFlags(rawValue:kSecCSSigningInformation), &info)==errSecSuccess,
              let fields=info as? [String:Any] else{return "无法读取签名信息"}
        let hash=(fields[kSecCodeInfoUnique as String] as? Data)?.prefix(8).map{String(format:"%02x",$0)}.joined() ?? "未知"
        let team=fields[kSecCodeInfoTeamIdentifier as String] as? String
        let signed=(fields[kSecCodeInfoCertificates as String] as? NSArray)?.count ?? 0
        let kind=signed>0 ? "证书签名 · 团队 \(team ?? "未知")":"临时或无证书签名，更新可能要重新授权"
        let identifier=fields[kSecCodeInfoIdentifier as String] as? String ?? "未知"
        return "\(identifier) · \(kind) · CDHash 前缀 \(hash)"
    }()
    static var developmentKit:URL? {
        let kit=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("DevelopmentKit")
        return FileManager.default.isExecutableFile(atPath:kit.appendingPathComponent("bin/cargo").path) ? kit:nil
    }
    static func openDiskSettings(){
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {NSWorkspace.shared.open(url)}
    }
    static var canSeeScreen:Bool { CGPreflightScreenCaptureAccess() }
    static var canControl:Bool { AXIsProcessTrusted() }

    @discardableResult static func requestScreen()->Bool { CGRequestScreenCaptureAccess() }
    @discardableResult static func requestControl()->Bool {
        let key=kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
    }

    static func openScreenSettings(){
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {NSWorkspace.shared.open(url)}
    }
    static func openControlSettings(){
        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {NSWorkspace.shared.open(url)}
    }
}

@MainActor final class ComputerTool {
    private let ui=ComputerUI()
    private var frame:DesktopInput.Frame?
    private var front:NSRunningApplication?
    func perform(_ args:Object,check:@MainActor ()throws->Void)async throws->(Object,Data?) {
        try Task.checkCancellation()
        let op=args["op"] as? String ?? ""
        guard !op.isEmpty else{throw Problem("缺少电脑操作")}
        if let action=ComputerUI.Op(rawValue:op) {return (try await ui.perform(action,args,check:check),nil)}
        if op=="run" {return (try await MacCommand.run(args),nil)}
        if op=="screenshot" {
            frame=nil;front=nil
            guard ComputerAccess.canSeeScreen else{
                throw Problem("OrdinX 尚未获得屏幕录制权限。请在系统设置的隐私与安全性 → 屏幕录制中允许 OrdinX")
            }
            let displayID=CGMainDisplayID(),bounds=CGDisplayBounds(displayID)
            let app=NSWorkspace.shared.frontmostApplication
            let content:SCShareableContent
            do{content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)}
            catch{throw Problem("无法获得屏幕画面，请检查 macOS 屏幕录制权限")}
            guard let display=content.displays.first(where:{$0.displayID==displayID}) else{throw Problem("找不到当前主屏幕")}
            try check()
            let filter=SCContentFilter(display:display,excludingWindows:[])
            let config=SCStreamConfiguration()
            config.width=display.width;config.height=display.height
            let image:CGImage
            do{image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)}
            catch{throw Problem("屏幕截图失败，请检查 macOS 屏幕录制权限")}
            try check()
            guard let app,app.isActive,displayID==CGMainDisplayID(),bounds==CGDisplayBounds(displayID) else{throw Problem("截图期间应用或主屏幕变化，请重新截图。")}
            guard let png=NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else{throw Problem("无法编码屏幕截图")}
            frame=DesktopInput.Frame(display:displayID,bounds:bounds,width:image.width,height:image.height)
            front=app
            return (["operation":"screenshot","width":image.width,"height":image.height,"display":displayID],png)
        }
        guard ComputerAccess.canControl else{
            throw Problem("OrdinX 尚未获得辅助功能控制权限。请在系统设置的隐私与安全性 → 辅助功能中允许 OrdinX")
        }
        let send:(CGEvent)->Void = {$0.post(tap:.cghidEventTap)}
        switch op {
        case "move":
            send(try DesktopInput.mouse(.mouseMoved,location(args),count:0))
            return (["operation":"move","posted":true],nil)
        case "drag":
            let display=CGMainDisplayID(),bounds=CGDisplayBounds(display)
            let start=try location(args),end=try location(args,xKey:"to_x",yKey:"to_y")
            guard start != end else{throw Problem("拖动起点与终点须不同")}
            try await DesktopInput.drag(from:start,to:end,check:{
                try check()
                guard self.front?.isActive==true,display==CGMainDisplayID(),bounds==CGDisplayBounds(display),ComputerAccess.canControl else{throw Problem("屏幕或控制权限变化，拖动中断，请重新截图")}
            },send:send)
            return (["operation":"drag","posted":true],nil)
        case "click":
            let point=try location(args)
            let button=(args["button"] as? String)=="right" ? CGMouseButton.right:.left
            let down=button == .right ? CGEventType.rightMouseDown:CGEventType.leftMouseDown
            let up=button == .right ? CGEventType.rightMouseUp:CGEventType.leftMouseUp
            let count=args["clicks"]==nil ? 1:(integer(args["clicks"]) ?? 0)
            guard (1...2).contains(count),args["button"]==nil || ["left","right"].contains(args["button"] as? String ?? "") else{throw Problem("无效的点击参数。") }
            for i in 1...count {
                let press=try DesktopInput.mouse(down,point,button:button,count:i)
                let release=try DesktopInput.mouse(up,point,button:button,count:i)
                send(press);send(release)
            }
            return (["operation":"click","x":args["x"] ?? 0,"y":args["y"] ?? 0,"button":button == .right ? "right":"left","clicks":count],nil)
        case "type":
            guard let text=args["text"] as? String,!text.isEmpty,text.utf8.count<=16_000 else{throw Problem("请输入不超过 16000 字节的文字")}
            try await ui.beginTyping()
            try await DesktopInput.type(text,check:{
                try await self.ui.checkTyping()
                try check()
            },send:send)
            return (["operation":"type","characters":text.count],nil)
        case "key":
            guard let raw=args["key"] as? String,let (code,flags)=key(raw) else{throw Problem("不支持这个按键。可用 Return、Tab、Escape、方向键或 Command/Shift/Option/Control 组合")}
            guard let press=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
                  let release=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else{throw Problem("无法创建键盘事件")}
            press.flags=flags;release.flags=flags
            press.post(tap:.cghidEventTap);release.post(tap:.cghidEventTap)
            return (["operation":"key","key":raw],nil)
        case "scroll":
            let point=try location(args)
            let amount=integer(args["delta"]) ?? 0
            guard (-1200...1200).contains(amount),amount != 0,
                  let event=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:Int32(amount),wheel2:0,wheel3:0) else{throw Problem("滚动距离须在 -1200 到 1200 之间")}
            event.location=point;event.post(tap:.cghidEventTap)
            return (["operation":"scroll","x":args["x"] ?? 0,"y":args["y"] ?? 0,"delta":amount],nil)
        default:throw Problem("不支持的电脑操作")
        }
    }

    private func integer(_ raw:Any?)->Int? {
        guard let n=raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID() else{return nil}
        return n as? Int
    }
    private func location(_ args:Object,xKey:String="x",yKey:String="y")throws->CGPoint {
        let display=CGMainDisplayID()
        guard let x=integer(args[xKey]),let y=integer(args[yKey]),front?.isActive==true,
              let point=frame?.point(x:x,y:y,display:display,bounds:CGDisplayBounds(display)) else{
            throw Problem("请重新截图，核对前台应用与主屏幕坐标。")
        }
        return point
    }

    private func key(_ raw:String)->(CGKeyCode,CGEventFlags)? {
        let pieces=raw.lowercased().split(separator:"+",omittingEmptySubsequences:false).map(String.init)
        guard let name=pieces.last else{return nil}
        var flags=CGEventFlags()
        for modifier in pieces.dropLast(){
            switch modifier {
            case "command","cmd":flags.insert(.maskCommand)
            case "shift":flags.insert(.maskShift)
            case "option","alt":flags.insert(.maskAlternate)
            case "control","ctrl":flags.insert(.maskControl)
            default:return nil
            }
        }
        let codes:[String:CGKeyCode]=["return":36,"enter":36,"tab":48,"space":49,"backspace":51,"escape":53,"esc":53,"delete":117,"left":123,"right":124,"down":125,"up":126,"home":115,"end":119,"pageup":116,"pagedown":121,"a":0,"c":8,"v":9,"x":7,"z":6,"s":1,"f":3,"w":13]
        guard let code=codes[name] else{return nil}
        return (code,flags)
    }
}

struct ComputerControl:View {
    @EnvironmentObject var d:Desk
    @ViewState private var showing=false
    var body:some View {
        Button{showing=true}label:{Label("系统权限与试读…",systemImage:"display")}
            .buttonStyle(.plain).foregroundStyle(d.computerEnabled ? Color.teal:ink)
            .help("完全权限 · 读写文件、运行程序、操作桌面与本机开发")
            .sheet(isPresented:$showing){ComputerAccessOptions().environmentObject(d)}
    }
}

struct ComputerAccessOptions:View {
    @EnvironmentObject var d:Desk
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tick=0
    @ViewState private var path=""
    @ViewState private var reading=false
    @ViewState private var result=""
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            FullAccessSwitch(desk:d)
            Text("可读写、删除当前用户可访问的文件，运行程序、操作桌面，并使用本机开发与验证。实际范围由 macOS 决定。")
            Text(ComputerAccess.developmentKit == nil ? "未找到配套 DevelopmentKit，副本验证不可用；仍可在真实 Mac 上运行命令。":"DevelopmentKit 已就绪 · 可在独立副本中验证")
                .foregroundStyle(.secondary)
            Divider()
            HStack{Text("完全磁盘访问权限");Spacer();Button("前往系统设置"){ComputerAccess.openDiskSettings()}}
            HStack{
                TextField("粘贴本机普通文件绝对路径",text:$path).textFieldStyle(.roundedBorder)
                    .disabled(reading).onChange(of:path){result=""}
                Button(reading ? "检查中…":"本地试读 1 字节"){
                    let input=path
                    reading=true
                    Task { @MainActor in
                        let outcome=await Task.detached{FileReadCheck.test(input)}.value
                        if input==path {result=outcome}
                        reading=false
                    }
                }.disabled(path.isEmpty || reading)
            }
            Text(result.isEmpty ? "不保存或发送试读内容。磁盘访问与辅助功能分别授权。":result)
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:5){
                HStack{
                    Text("当前运行的 OrdinX").bold()
                    Spacer()
                    Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])}
                }
                Text(Bundle.main.bundlePath).textSelection(.enabled)
                Text(ComputerAccess.signingSummary).textSelection(.enabled)
                Text("系统开关与实际结果不一致时，请核对当前副本及签名，按系统提示退出后重开。")
                    .foregroundStyle(.secondary)
            }.font(.callout).fixedSize(horizontal:false,vertical:true)
            HStack{Text("屏幕录制");Spacer();Text(ComputerAccess.canSeeScreen ? "已允许":"当前未获允许").foregroundStyle(ComputerAccess.canSeeScreen ? .green:.secondary)}
            HStack{Text("辅助功能控制");Spacer();Text(ComputerAccess.canControl ? "已允许":"当前未获允许").foregroundStyle(ComputerAccess.canControl ? .green:.secondary)}
            HStack{
                Button("请求系统权限"){
                    if !ComputerAccess.canSeeScreen {_=ComputerAccess.requestScreen()}
                    if !ComputerAccess.canControl {_=ComputerAccess.requestControl()}
                    tick+=1
                }
                Button("打开屏幕录制设置"){ComputerAccess.openScreenSettings()}
                Button("打开辅助功能设置"){ComputerAccess.openControlSettings()}
                Button("刷新状态"){result="";tick+=1}
            }
            HStack{Spacer();Button("完成"){dismiss()}.keyboardShortcut(.defaultAction)}
        }.padding(20).frame(width:620).id(tick)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in tick+=1}
    }
}

struct FullAccessSwitch:View {
    @ObservedObject var desk:Desk
    @ViewState private var revision:UUID?
    @ViewState private var pending:Recipient?
    @ViewState private var issue=""
    var body:some View {
        VStack(alignment:.leading,spacing:6){
            Toggle("智能体完全权限",isOn:Binding(get:{desk.space.agentHome?.fullAccess != nil},set:{next in
                issue=""
                if !next {issue=desk.revokeFullAccess() ?? "";return}
                do {
                    let recipient=try Recipient(desk.provider)
                    guard !recipient.name.isEmpty else{throw Problem("请先选择模型。")}
                    revision=desk.space.agentHome?.revision
                    pending=recipient
                }catch{issue=error.localizedDescription}
            })).toggleStyle(.switch).disabled(desk.space.agentHome?.fullAccess==nil && (desk.locked || desk.temporary || !desk.canTalk))
            Text("所有模型 · 普通项目与小窗 · 重启保留，直到撤销").font(.caption).foregroundStyle(.secondary)
            if !issue.isEmpty {Text(issue).foregroundStyle(.red).font(.caption)}
        }.confirmationDialog("长期允许智能体通过所有模型操作真实 Mac？",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending=nil}}),titleVisibility:.visible,presenting:pending){recipient in
            Button("开启完全权限",role:.destructive){
                do {
                    guard let revision,revision==desk.space.agentHome?.revision else{throw Problem("绑定已变化，请重新核对。")}
                    try desk.allowFullAccess(for:recipient)
                }catch{issue=error.localizedDescription}
            }
            Button("取消",role:.cancel){}
        }message:{recipient in
            Text(recipient.name+" · "+recipient.address+"\n可直接读写或删除文件、运行程序和命令、联网、开发验证、截屏、操作键鼠及读取和操作应用控件，不受项目目录限制。当前及以后选择的所有模型都可收到结果。普通项目、小窗及内置对话界面共用，不逐条确认，暂停、换模型或重启不撤销。请只使用可信模型。可在 OX → 权限与访问关闭并停止相关任务，不能撤回已发生的操作。")
        }
    }
}
