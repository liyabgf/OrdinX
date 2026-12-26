import SwiftUI
import WebKit

// The browser and stateless HTTP requests never inherit the model transport's key.
enum WebAddress {
    static func validated(_ value:String)throws->URL {
        guard let parts=URLComponents(string:value),let url=parts.url,
              let host=parts.host?.lowercased(), !host.isEmpty,parts.user==nil,parts.password==nil,
              url.host?.lowercased()==host else{throw Problem("需要完整网址")}
        #if PROBE
        guard host=="127.0.0.1",parts.scheme=="http",parts.port != nil else{throw Problem("测试仅限回环地址")}
        #else
        guard parts.scheme=="https", host.contains("."), !host.hasSuffix("."), !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"), !host.contains(":"),host.last?.isLetter==true else{
            throw Problem("仅支持 HTTPS 网站域名")
        }
        #endif
        return url
    }
    static func origin(_ url:URL)->String{
        (url.scheme ?? "")+"://"+(url.host?.lowercased() ?? "")+(url.port.map{":" + String($0)} ?? "")
    }
    static func chunk(_ text:String,offset:Int)throws->Object{
        guard offset>=0,let begin=text.index(text.startIndex,offsetBy:offset,limitedBy:text.endIndex) else{throw Problem("读取位置超出范围")}
        let piece=String(text[begin...].prefix(18000))
        var data:Object=["text":piece,"offset":offset]
        if offset+piece.count<text.count{data["next"]=offset+piece.count}
        return data
    }
    static func fetch(_ args:Object, allowed:Set<String>?=nil,secret:(String,String)?=nil)async throws->Object{
        let url=try validated(args["url"] as? String ?? "")
        if let allowed,!allowed.contains(origin(url)){throw Problem("此程序未获准连接该地址")}
        let method=(args["method"] as? String ?? "GET").uppercased()
        guard ["GET","HEAD","POST","PUT","PATCH","DELETE"].contains(method) else{throw Problem("不支持该请求方式")}
        var req=URLRequest(url:url,timeoutInterval:45)
        req.httpMethod=method
        if let body=args["body"] as? String {
            guard !["GET","HEAD"].contains(method) else{throw Problem("请使用不带正文的读取请求")}
            req.httpBody=Data(body.utf8)
        }
        if let headers=args["headers"] as? [String:String]{
            for (key,val) in headers {
                guard ["accept","content-type","accept-language","if-none-match","if-modified-since"].contains(key.lowercased()),
                      !val.contains(where:{$0.isNewline}) else{throw Problem("不允许此请求头")}
                req.setValue(val,forHTTPHeaderField:key)
            }
        }
        if let secret{req.setValue(secret.1,forHTTPHeaderField:secret.0)}
        let config=URLSessionConfiguration.ephemeral
        config.urlCredentialStorage=nil;config.httpCookieStorage=nil;config.urlCache=nil
        config.timeoutIntervalForResource=90
        let session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        try Task.checkCancellation()
        let (stream,head)=try await session.bytes(for:req)
        guard let response=head as? HTTPURLResponse else{throw Problem("无 HTTP 回应")}
        var out:Object=["url":url.absoluteString,"status":response.statusCode,"mime":head.mimeType ?? "","method":method]
        if (300...399).contains(response.statusCode) {
            out["location"]=response.value(forHTTPHeaderField:"Location") ?? ""
            out["followed"]=false
        }
        var data=Data()
        for try await byte in stream{
            guard data.count < 16*1024*1024 else{throw Problem("响应超过 16 MiB，请分开获取")}
            data.append(byte)
        }
        try Task.checkCancellation()
        if let secret {
            let token=secret.0=="Authorization" ? String(secret.1.dropFirst(7)):secret.1
            guard !token.isEmpty,data.range(of:Data(token.utf8))==nil else{throw Problem("响应含凭据")}
        }
        out["bytes"]=data.count
        if args["op"] as? String=="download"{
            guard (200...299).contains(response.statusCode) else{throw Problem("下载失败，HTTP "+String(response.statusCode))}
            out["content64"]=data.base64EncodedString()
        }else{
            out.merge(try chunk(String(decoding:data,as:UTF8.self),offset:args["offset"] as? Int ?? 0)){_,v in v}
        }
        return out
    }
}

@MainActor final class Online:NSObject,ObservableObject,WKNavigationDelegate {
    @Published var viewing=false
    @Published var manual=false
    @Published var current=""
    @Published var searchBase="https://www.bing.com/search"
    @Published var notice=""
    @Published var writes=false
    @Published var profile=false
    private var stopped=true
    private var generation=UUID()
    private var contentFailure:Problem?
    private var loadError:String?
    private var status:Int?
    var browser:WKWebView?
    var work:Task<Void,Never>?
    var sessionActive:Bool{browser != nil && !stopped}
    var canWrite=false
    func resetProfile(root:URL,storage:URL,account:UUID)async throws{
        guard !sessionActive else{throw Problem("请先停止本轮浏览")}
        let path=storage.appendingPathComponent("browsers.json")
        guard FileManager.default.fileExists(atPath:path.path) else{return}
        var ids=try JSONDecoder().decode([String:UUID].self,from:Data(contentsOf:path))
        let identity=root.resolvingSymlinksInPath().path+"#"+account.uuidString
        guard let id=ids[identity] else{return}
        try await WKWebsiteDataStore.remove(forIdentifier:id)
        ids.removeValue(forKey:identity)
        try JSONEncoder().encode(ids).write(to:path,options:.atomic)
        profile=false
    }
    func begin(root:URL,storage:URL,account:UUID?=nil,readOnly:Bool=false)throws{
        finish()
        stopped=false
        canWrite=writes && !readOnly
        if !writes && !readOnly{profile=false}
        let config=WKWebViewConfiguration()
        if profile && !readOnly {
            try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let place=storage.appendingPathComponent("browsers.json")
            var ids=[String:UUID]()
            if FileManager.default.fileExists(atPath:place.path) {
                ids=try JSONDecoder().decode([String:UUID].self,from:Data(contentsOf:place))
            }
            guard let account else{throw Problem("专用浏览器需要绑定账户")}
            let identity=root.resolvingSymlinksInPath().path+"#"+account.uuidString
            let id=ids[identity] ?? UUID()
            ids[identity]=id
            try JSONEncoder().encode(ids).write(to:place,options:.atomic)
            config.websiteDataStore=WKWebsiteDataStore(forIdentifier:id)
        }else{config.websiteDataStore = .nonPersistent()}
        config.preferences.javaScriptCanOpenWindowsAutomatically=false
        let web=WKWebView(frame:NSRect(x:0,y:0,width:1024,height:720),configuration:config)
        web.navigationDelegate=self
        contentFailure=nil;loadError=nil;status=nil
        browser=web
        current="";notice=""
    }
    func finish(){
        generation=UUID();stopped=true
        work?.cancel();work=nil
        browser?.stopLoading();browser?.navigationDelegate=nil
        if browser?.url != nil {browser?.loadHTMLString("",baseURL:nil)}
        browser=nil
        manual=false;notice="";current="";canWrite=false;viewing=false
    }
    func endTurn(){writes=false;profile=false;finish()}
    func handBack(){manual=false;notice="";viewing=false}
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        guard !stopped,webView===browser,let target=action.request.url,
              (try? WebAddress.validated(target.absoluteString)) != nil,
              (canWrite || manual || ["GET","HEAD"].contains(action.request.httpMethod ?? "")) else{
            if webView===browser,action.targetFrame?.isMainFrame==true{loadError="浏览器拦截了未允许的地址或提交"}
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping(WKNavigationResponsePolicy)->Void){
        guard !stopped,webView===browser else{decisionHandler(.cancel);return}
        if response.isForMainFrame {status=(response.response as? HTTPURLResponse)?.statusCode}
        decisionHandler(response.canShowMIMEType ? .allow:.cancel)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
        if webView===browser,contentFailure==nil {current=webView.url?.absoluteString ?? ""}
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){
        guard webView===browser else{return}
        contentFailure=Problem("网页内容进程已终止，请重新打开页面")
        status=nil;current=""
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){if webView===browser {loadError=error.localizedDescription}}
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){if webView===browser {loadError=error.localizedDescription}}
    func webView(_ webView:WKWebView,didReceive challenge:URLAuthenticationChallenge,completionHandler:@escaping(URLSession.AuthChallengeDisposition,URLCredential?)->Void){
        if challenge.protectionSpace.authenticationMethod==NSURLAuthenticationMethodServerTrust {completionHandler(.performDefaultHandling,nil)}
        else{completionHandler(.cancelAuthenticationChallenge,nil)}
    }
    static let observe = #"""
    const controls=[...document.querySelectorAll('a[href],button,input,textarea,select,[role="button"]')].filter(e=>e.getClientRects().length && !['password','hidden','file'].includes(e.type));
    globalThis.ordinxControls=controls;
    return {title:document.title,url:location.href,text:document.body?.innerText||'',
      controls:controls.map((e,index)=>({index,kind:e.type||e.tagName,label:(e.innerText||e.getAttribute('aria-label')||e.placeholder||e.name||e.title||'').trim(),href:e.href||''}))};
    """#
    static let interact = #"""
    const e=globalThis.ordinxControls?.[index];
    if(!e?.isConnected||!e.getClientRects().length||['password','hidden','file'].includes(e.type))throw Error('Read the page again');
    if(op==='fill'){
      if(!['TEXTAREA','INPUT','SELECT'].includes(e.tagName))throw Error('Expected an input');
      e.value=text;e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));
    } else if(op==='submit'){if(!e.form)throw Error('No form');e.form.requestSubmit()}
    else e.click();
    return true;
    """#
    func perform(_ args:Object)async throws->Object{
        guard !stopped,let web=browser,let op=args["op"] as? String else{throw Problem("本轮浏览已结束")}
        let token=generation
        guard !manual else{throw Problem("浏览器由本人接手，请等待交还")}
        if ["request","download"].contains(op){
            let method=args["method"] as? String ?? "GET"
            guard canWrite || ["GET","HEAD"].contains(method) else{throw Problem("未开启提交权限")}
            let fetched=try await WebAddress.fetch(args)
            guard generation==token else{throw Problem("权限已撤回")}
            return fetched
        }
        if let contentFailure,!["search","open","back"].contains(op){throw contentFailure}
        loadError=nil
        switch op{
        case "search","open":
            let url:URL
            if op=="search" {
                guard let q=args["query"] as? String,!q.isEmpty else{throw Problem("缺少搜索词")}
                let base=try WebAddress.validated(searchBase)
                var parts=URLComponents(url:base,resolvingAgainstBaseURL:false)!
                parts.queryItems=[URLQueryItem(name:"q",value:q)]
                parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
                guard let search=parts.url else{throw Problem("无效搜索词")}
                url=search
            }else{url=try WebAddress.validated(args["url"] as? String ?? "")}
            status=nil
            current=url.absoluteString
            contentFailure=nil
            guard web.load(URLRequest(url:url,timeoutInterval:40)) != nil else{current="";throw Problem("无法启动网页导航")}
        case "handoff":
            guard canWrite else{throw Problem("请启用网页交互")}
            guard let current=web.url,(try? WebAddress.validated(current.absoluteString)) != nil else{throw Problem("请先打开网页")}
            manual=true
            notice=args["text"] as? String ?? "模型请求你操作当前网页"
            viewing=true
            while manual && generation==token {try await Task.sleep(nanoseconds:100_000_000)}
            guard generation==token else{throw Problem("已撤回")}
        case "back":
            guard web.canGoBack else{throw Problem("没有上一页")}
            contentFailure=nil
            guard web.goBack() != nil else{throw Problem("无法返回上一页")}
        case "click","fill","submit":
            guard canWrite else{throw Problem("网页操作未开启。普通链接可用 open 打开。")}
            guard let index=args["index"] as? Int,index>=0 else{throw Problem("缺少控件序号")}
            _=try await web.callAsyncJavaScript(Self.interact,arguments:["op":op,"index":index,"text":args["text"] as? String ?? ""],in:nil,contentWorld:.defaultClient)
        case "read":break
        default:throw Problem("未知浏览器动作")
        }
        if op != "read" {try await Task.sleep(nanoseconds:180_000_000)}
        let deadline=Date().addingTimeInterval(50)
        while contentFailure==nil && web.isLoading {
            try Task.checkCancellation()
            if Date()>deadline {web.stopLoading();throw Problem("页面超时")}
            try await Task.sleep(nanoseconds:50_000_000)
        }
        guard !manual,generation==token else{throw Problem("浏览已中止或被接手")}
        if let contentFailure {throw contentFailure}
        if let loadError {throw Problem(loadError)}
        guard let url=web.url,(try? WebAddress.validated(url.absoluteString)) != nil else{throw Problem("尚未打开页面")}
        guard var result=try await web.callAsyncJavaScript(Self.observe,arguments:[:],in:nil,contentWorld:.defaultClient) as? Object else{throw Problem("无法读取页面")}
        guard !manual,generation==token else{throw Problem("浏览已中止")}
        if let contentFailure {throw contentFailure}
        let offset=args["offset"] as? Int ?? 0
        result.merge(try WebAddress.chunk(result["text"] as? String ?? "",offset:offset)){_,v in v}
        let controls=result["controls"] as? [Object] ?? []
        let start=max(0,args["control_offset"] as? Int ?? 0)
        result["controls"]=Array(controls.dropFirst(start).prefix(80))
        if start+min(80,controls.count)<controls.count {result["next_control"]=start+80}
        if let status{result["status"]=status}
        current=url.absoluteString
        return result
    }
}

struct BrowserView:NSViewRepresentable{
    let web:WKWebView
    func makeNSView(context:Context)->WKWebView{web}
    func updateNSView(_ view:WKWebView,context:Context){}
}

struct WebOptions:View{
    @ObservedObject var net:Online
    let temporary:Bool
    @EnvironmentObject var d:Desk
    @ViewState private var clearing=false
    @ViewState private var result=""
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack{
                Text("浏览器").font(.title2.bold())
                Spacer()
                if !net.manual { Button("关闭"){net.viewing=false}.keyboardShortcut(.cancelAction) }
            }
            if let web=net.browser{
                if !net.notice.isEmpty{Text("模型请求 · "+net.notice).lineLimit(3)}
                Text(net.current.isEmpty ? "还没有打开网页":net.current).lineLimit(1).textSelection(.enabled)
                BrowserView(web:web).allowsHitTesting(net.manual).frame(width:760,height:410)
                HStack{
                    if net.manual {Button("交还浏览器"){net.handBack()}.buttonStyle(.borderedProminent)}
                    else{Button("我来操作"){net.manual=true}}
                    Spacer()
                    Button("结束本轮浏览"){net.endTurn()}
                }
                Text("接手时暂停新的浏览器操作。交还后模型可读取可见网页文字。").font(.caption)
            }else{
                Text("搜索词、网址和请求参数会发给相应网站。请勿在其中包含私人资料。").foregroundStyle(.secondary)
                Picker("搜索服务",selection:$net.searchBase){
                    Text("Bing").tag("https://www.bing.com/search")
                    Text("DuckDuckGo").tag("https://duckduckgo.com/")
                }
                Toggle("本轮允许网页交互和提交请求",isOn:$net.writes)
                if !temporary{
                    Toggle("使用这个项目的专用登录环境",isOn:$net.profile).disabled(!net.writes)
                    Text("默认使用临时浏览器。专用环境会保留网站登录，模型可能看到账号内的内容并执行操作。").font(.callout).foregroundStyle(.secondary)
                    if d.root != nil {Button("清除专用浏览器资料…"){clearing=true}}
                    if !result.isEmpty {Text(result).font(.caption)}
                }
            }
        }.padding(22).frame(width:net.browser==nil ? 460:810)
        .confirmationDialog("清除该项目专用浏览器中的登录与网站数据？",isPresented:$clearing,titleVisibility:.visible){
            Button("清除",role:.destructive){
                guard let root=d.root else{return}
                Task{
                    do{try await net.resetProfile(root:root,storage:d.storage,account:d.provider.account);result="已清除专用浏览器资料"}
                    catch{result=error.localizedDescription}
                }
            }
        }
        .interactiveDismissDisabled(net.manual)
        .onDisappear{if net.manual{net.endTurn()}}
    }
}
struct WebControl:View{
    @ObservedObject var net:Online
    let busy:Bool
    let temporary:Bool
    var body:some View{
        let active=net.sessionActive
        // Before sending, reflect the toggle. During a turn, reflect its actual grant.
        let allowed=active ? net.canWrite : net.writes
        let status=allowed ? "已允许网页交互和提交请求":"未允许网页交互和提交请求"
        Button{net.viewing=true}label:{
            Label("浏览器",systemImage:active ? "globe.fill":"globe")
                .foregroundStyle(allowed ? Color.white:ink)
                .padding(.horizontal,6).padding(.vertical,3)
                .background(allowed ? Color(red:0,green:0.44,blue:0.39):.clear,in:Capsule())
        }.buttonStyle(.plain).disabled(busy && !active)
        .help(status).accessibilityValue(Text(status))
        .sheet(isPresented:$net.viewing){WebOptions(net:net,temporary:temporary)}
    }
}
