import SwiftUI
import WebKit

extension Version {
    var requester:Recipient? {
        guard let scope else{return nil}
        return try? Recipient(Provider(address:scope.endpoint,model:scope.model,account:scope.account))
    }
}

@MainActor extension Desk {
    func matchesRequest(_ line:Line)->Bool {
        guard !temporary,!background,let target=line.accessTarget else{return false}
        return target == (try? Recipient(provider))
    }
    var pendingAccess:Line? {
        guard !temporary,!background else{return nil}
        let current=space.grant(provider)?.id
        return messages.last { line in
            line.accessReason != nil && line.accessGeneration==current &&
            (line.turn ?? 0) > (reviewedAccessTurn ?? 0) && matchesRequest(line)
        }
    }
    var suggestedCopy:Version? {suggestedCopy(agent:agentGrant)}
    func suggestedCopy(agent:@autoclosure ()->UUID?)->Version? {
        guard !temporary,!background,selected==base,
              let v=versions.first(where:{$0.id>base && $0.state=="review" && $0.parent==base}),
              let scope=v.scope,scope==conversationScope(agent:agent()) else{return nil}
        return v
    }
    var inputVersion:Int {
        if pendingDraft{return selected}
        return currentOnly ? base : (suggestedCopy?.id ?? base)
    }
    func display(_ args:Object,service:Provider,access:Access?,source:Int)throws->Object{
        switch args["op"] as? String{
        case "panel_show","panel_read","panel_close","panel_export","panel_restore","panel_restart","panel_focus","panel_delete","panel_windows":
            guard let rooms,let run=engine?.runID,!stopping,runReceipt==nil,!background,!temporary else{throw Problem("仅限前台会话。")}
            try checkRunIdentity()
            if isDirect {return try rooms.directPanel.handle(args,desk:self)}
            guard rooms.active===self,rooms.mode == .normal else{throw Problem("请返回当前普通项目。")}
            return try rooms.panel.handle(args,desk:self,project:currentScope(run))
        case "environment":
            let grant=space.grant(service,direct:isDirect)
            let computer=computerEnabled
            let authorized = !temporary && grant != nil && grant?.id==access?.id
            if isDirect {
                return ["host":"OrdinX macOS · SwiftUI","scope":"Direct agent conversation. No project.",
                        "active_tools":toolNames,"web":online.sessionActive,"computer_access_enabled":computer,"can_modify_host":computer,
                        "can_read_screen":computer && ComputerAccess.canSeeScreen,"can_control_computer":computer && ComputerAccess.canControl,
                        "workbench_access":authorized,"agent_space":agentGrant != nil]
            }
            return ["host":"OrdinX macOS · SwiftUI","reply_renderer":"Native Markdown; raw source available",
                    "formats":DisplayProbe.support,"chat_width_pt":Int(chatWidth),
                    "shell":"isolated Bash draft; history in $VERSIONS; no shell network; no host UI source",
                    "approved_version":base,"draft_started_from":source,"active_tools":toolNames,
                    "web":online.sessionActive,"web_interaction":online.sessionActive && online.canWrite,
                    "computer_access_enabled":computer,
                    "workbench_access":authorized,"can_publish":authorized && grant?.publish==true,
                    "can_request_access":!temporary && !background,"joint_work":runScope != nil,
                    "can_modify_host":computer,"can_read_screen":computer && ComputerAccess.canSeeScreen,
                    "can_control_computer":computer && ComputerAccess.canControl,
                    "workbench":"Self-contained HTML and paired JS in the draft can be saved by the owner. joint_save needs an ordinary project; publishing outside it requires personal access. Execution requires separate approval."]
        case "preview":
            guard let md=args["markdown"] as? String ?? lastAnswer else{throw Problem("请提供要预览的 Markdown")}
            let image=args["image"] as? Bool==true
            if image && pendingPreview != nil {throw Problem("一次只能预览一张图")}
            var result=try DisplayProbe.inspect(md,width:chatWidth,renderImage:image)
            if let png=result.removeValue(forKey:"previewPNG") as? String{
                pendingPreview=Data(base64Encoded:png)
                result["image_in_next_request"]=true
            }
            result["width_source"]=measuredWidth ? "conversation":"default"
            return result
        case "inspect_html":
            guard let html=args["html"] as? String,!html.isEmpty else {throw Problem("请提供 HTML 页面")}
            guard html.utf8.count<=512_000 else {throw Problem("HTML 页面过大，请分段检查")}
            let lower=html.lowercased()
            let tags=try NSRegularExpression(pattern:"<([a-z][a-z0-9-]*)\\b",options:.caseInsensitive)
                .matches(in:html,range:NSRange(html.startIndex...,in:html))
                .compactMap{Range($0.range(at:1),in:html).map{String(html[$0]).lowercased()}}
            let controls=tags.filter{["button","input","textarea","select","a"].contains($0)}.count
            let external=try NSRegularExpression(pattern:"(?:src|href)\\s*=\\s*[\\\"'](https?://[^\\\"']+)",options:.caseInsensitive)
                .matches(in:html,range:NSRange(html.startIndex...,in:html)).count
            var warnings=[String]()
            if lower.contains("<iframe") {warnings.append("iframe 被当前页面策略禁止")}
            if external>0 {warnings.append("外部资源不会在离线预览中加载")}
            if lower.contains("<form") {warnings.append("页面表单不会直接提交宿主请求")}
            return ["renderer":"OrdinX WKWebView page preview","scope":"static inspection of supplied HTML; no execution or network","bytes":html.utf8.count,"tags":Dictionary(tags.map{($0,1)},uniquingKeysWith:+),"interactive_controls":controls,"inline_script":lower.contains("<script"),"external_resources":external,"warnings":warnings]
        case "request_access":
            guard !temporary,!background,let reason=args["reason"] as? String,!reason.isEmpty else{
                throw Problem("仅普通对话可提出个人空间访问建议，需要说明原因")
            }
            return ["access_request":reason,"granted":false,"status":"review shortcut in conversation; no permission granted by this request. Owner changes apply to subsequent turns."]
        default:throw Problem("不支持的显示操作")
        }
    }
    func keepCandidate(_ version:Version,name:String){
        guard !temporary,let binding,versions.contains(where:{$0.id==version.id && $0.files==version.files}),
              version.changedFiles.contains(name) else{error="此文件无法收藏";return}
        let origin=heading+" · v"+String(version.id)
        inspect({job in
            try binding.checked(job){
                let value=try version.document(name,in:[])
                guard !value.binary else{throw Problem("此文件无法作为文本收藏")}
                return Kept(kind:value.preview ? .page:.text,title:(name as NSString).deletingPathExtension,
                            body:value.contents,origin:origin,program:version.pairedScript(name))
            }
        }){[self] value in proposeSave(value)}
    }
    func showAccess(_ request:Line?=nil){
        attempt{
            let recipient=try Recipient(provider)
            guard !recipient.name.isEmpty,!temporary,!background else{throw Problem("请先选择普通对话和模型")}
            let notice=request ?? pendingAccess
            if let notice {
                guard matchesRequest(notice) else{throw Problem("请先切回发起申请的模型账户")}
                reviewedAccessTurn=max(reviewedAccessTurn ?? 0,notice.turn ?? 0)
            }
            accessContext=notice?.accessReason
            accessEditor=space.grant(provider) ?? Access(recipient:recipient)
        }
    }
    func reportStep(_ calls:[Object]){
        attempts+=calls.count
        guard calls.count==1,let call=calls.first,let name=call["name"] as? String else{
            phase=calls.isEmpty ? "执行中":"请求 \(calls.count) 项操作"
            return
        }
        let args=(call["arguments"] as? String).flatMap{try? object(Data($0.utf8))}
        phase=Self.activity(name,op:args?["op"] as? String)
    }
    // Use fixed descriptions even when the model supplies an unknown operation.
    static func activity(_ name:String,op:String?)->String {
        switch name {
        case "web":return ["search":"搜索网页","download":"下载材料","open":"打开网页","read":"阅读网页","handoff":"等待接手"][op ?? ""] ?? "访问网络"
        case "computer":
            let action=["inspect":"查看控件","read":"读取控件","wait_until":"等待应用响应","assert_state":"核对应用状态",
                        "set_value":"修改控件","activate":"触发控件","screenshot":"查看屏幕","run":"运行命令",
                        "click":"点击","move":"移动指针","drag":"拖动","type":"输入文字","key":"按键","scroll":"滚动"]
            return "真实 Mac · "+(action[op ?? ""] ?? "操作电脑")
        case "display":
            if op?.hasPrefix("panel_")==true {return "处理交互面板"}
            return ["request_access":"提出权限申请","request_text":"申请读取文字","request_service":"申请调用接口","project_permissions":"核对项目授权","preview":"预览排版","inspect_html":"检查页面","joint_list":"查找共同作品","joint_read":"读取共同作品","joint_save":"保存共同作品"][op ?? ""] ?? "查看运行环境"
        case "personal":return ["service":"调用已授权接口","invoke":"运行已授权程序","publish":"保存作品"][op ?? ""] ?? "使用个人空间"
        case "verify_local":return "在一次性副本中验证"
        case "shell":return "在隔离环境运行命令"
        case "peer":return "调用连接"
        case "context":return "整理上下文"
        default:return "请求操作"
        }
    }
    static func htmlSnapshot(_ html:String,width:CGFloat) async throws -> Data {
        try Task.checkCancellation()
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web=WKWebView(frame:NSRect(x:0,y:0,width:max(320,width),height:900),configuration:config)
        let policy="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'"
        let page="<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"+html
        let image=try await HTMLSnapshotReady.capture(web,page)
        try Task.checkCancellation()
        guard let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]) else {throw Problem("无法生成页面预览")}
        return png
    }
}

// One deadline and one completion for both navigation and image capture.
@MainActor final class HTMLSnapshotReady:NSObject,WKNavigationDelegate {
    private var reply:CheckedContinuation<NSImage,Error>?
    private var takingImage=false

    static func capture(_ web:WKWebView,_ page:String,timeout:Duration = .seconds(15))async throws->NSImage {
        try await HTMLSnapshotReady().run(web,page,timeout)
    }
    private func run(_ web:WKWebView,_ page:String,_ timeout:Duration)async throws->NSImage {
        let timer=Task {
            do{try await Task.sleep(for:timeout)}catch{return}
            complete(.failure(Problem(takingImage ? "页面预览取图超时":"页面预览加载超时")))
        }
        defer{
            timer.cancel()
            web.navigationDelegate=nil
            web.stopLoading()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                reply=continuation
                web.navigationDelegate=self
                if web.loadHTMLString(page,baseURL:nil)==nil {
                    complete(.failure(Problem("无法启动页面预览")))
                }
            }
        } onCancel:{
            Task { @MainActor in self.complete(.failure(CancellationError())) }
        }
    }
    private func complete(_ result:Result<NSImage,Error>){
        guard let reply else{return}
        self.reply=nil
        reply.resume(with:result)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
        guard reply != nil,!takingImage else{return}
        takingImage=true
        webView.takeSnapshot(with:nil){[weak self] image,error in
            if let error {self?.complete(.failure(error))}
            else if let image {self?.complete(.success(image))}
            else {self?.complete(.failure(Problem("无法生成页面预览")))}
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){
        complete(.failure(Problem("页面预览内容进程已终止")))
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){complete(.failure(error))}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){complete(.failure(error))}
}

struct ConversationSource:View{
    @EnvironmentObject var d:Desk
    var body:some View{
        if let candidate=d.suggestedCopy,!d.locked{
            HStack{
                Menu{
                    Button("接着候选 v\(candidate.id) 做"){d.currentOnly=false;d.scheduleRemember()}
                    Button("从当前稿 v\(d.base) 开始"){d.currentOnly=true;d.scheduleRemember()}
                } label:{
                    Label(d.currentOnly ? "从当前稿 v\(d.base) 开始":"接着候选 v\(candidate.id) 做",systemImage:"doc.on.doc")
                }.fixedSize().menuStyle(.borderlessButton)
                Spacer()
                Button("查看"){d.openResult(candidate)}.buttonStyle(.plain)
            }.foregroundStyle(.secondary).font(.callout)
        }
    }
}

struct ProgressLine:View{
    @EnvironmentObject var d:Desk
    var body:some View{
        if let start=d.runStart,d.engine != nil{
            TimelineView(.periodic(from:start,by:1)){context in
                HStack(spacing:6){
                    ProgressView().controlSize(.small)
                    Text(d.phase).lineLimit(1)
                    Spacer()
                    Text("\(Int(max(0,context.date.timeIntervalSince(start)))) 秒 · \(d.attempts) 项操作请求")
                        .monospacedDigit().foregroundStyle(.secondary)
                }.font(.callout).padding(.horizontal,20)
            }
        }
    }
}
