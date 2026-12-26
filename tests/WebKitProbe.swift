import WebKit

// Control callback order, including events delivered after cleanup. No network.
@MainActor private final class TestPage:WKWebView {
    static func configurationForTest()->WKWebViewConfiguration {
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        return config
    }
    // WKNavigation needs WebKit's internal state. Only use the token, never this view's callbacks.
    static let token=WKWebView(frame:.zero,configuration:configurationForTest()).loadHTMLString("",baseURL:nil)
    var start:((TestPage)->Void)?
    var result:(@MainActor @Sendable (NSImage?,Error?)->Void)?
    var snapshots=0
    var stops=0
    override func loadHTMLString(_ string:String,baseURL:URL?)->WKNavigation? {
        guard let start else{return nil}
        start(self)
        return Self.token
    }
    override func takeSnapshot(with configuration:WKSnapshotConfiguration?,completionHandler:@escaping @MainActor @Sendable (NSImage?,Error?)->Void){
        snapshots+=1;result=completionHandler
    }
    override func stopLoading(){stops+=1}
    func loaded(){navigationDelegate?.webView?(self,didFinish:nil)}
    func terminate(){navigationDelegate?.webViewWebContentProcessDidTerminate?(self)}
    func checkCleanup(){precondition(stops==1 && navigationDelegate==nil)}
}

@main @MainActor struct WebKitProbe {
    static func expect(_ message:String,_ operation:()async throws->Void)async{
        do{try await operation();fatalError("missing error: "+message)}
        catch{precondition(error.localizedDescription==message,error.localizedDescription)}
    }
    private static func failure(_ message:String,_ start:((TestPage)->Void)?)async {
        let web=TestPage(frame:.zero,configuration:TestPage.configurationForTest())
        web.start=start
        await expect(message){_ = try await HTMLSnapshotReady.capture(web,"",timeout:.milliseconds(80))}
        web.checkCleanup()
        web.result?(NSImage(size:NSSize(width:1,height:1)),nil)
    }
    static func cancel(image:Bool)async throws{
        let web=TestPage(frame:.zero,configuration:TestPage.configurationForTest())
        web.start={if image{$0.loaded()}}
        let pending=Task {try await HTMLSnapshotReady.capture(web,"")}
        while web.navigationDelegate==nil {await Task.yield()}
        precondition(web.snapshots==(image ? 1:0))
        pending.cancel()
        do{_ = try await pending.value;fatalError("cancel ignored")}catch is CancellationError{}
        web.checkCleanup()
        web.result?(nil,Problem("late"))
    }
    static func main()async throws{
        DispatchQueue.global().asyncAfter(deadline:.now()+12){_exit(124)}
        await failure("无法启动页面预览",nil)
        await failure("页面预览加载超时"){_ in}
        await failure("页面预览取图超时"){$0.loaded()}
        await failure("页面预览内容进程已终止"){$0.terminate()}
        await failure("页面预览内容进程已终止"){$0.loaded();$0.terminate();$0.result?(nil,Problem("late"))}
        await failure("provisional"){$0.navigationDelegate?.webView?($0,didFailProvisionalNavigation:nil,withError:Problem("provisional"))}
        await failure("navigation"){$0.navigationDelegate?.webView?($0,didFail:nil,withError:Problem("navigation"))}
        await failure("image"){$0.loaded();$0.result?(nil,Problem("image"))}
        await failure("无法生成页面预览"){$0.loaded();$0.result?(nil,nil)}
        try await cancel(image:false)
        try await cancel(image:true)
        let web=TestPage(frame:.zero,configuration:TestPage.configurationForTest()),image=NSImage(size:NSSize(width:1,height:1))
        web.start={$0.loaded();$0.loaded();$0.result?(image,nil);$0.terminate()}
        let captured=try await HTMLSnapshotReady.capture(web,"")
        precondition(captured===image && web.snapshots==1)
        web.checkCleanup()
        print("Snapshot: one completion, cleanup, deadlines, cancellation and late callbacks passed");fflush(stdout)

        let net=Online(),root=FileManager.default.temporaryDirectory
        try net.begin(root:root,storage:root)
        let old=net.browser!
        net.webViewWebContentProcessDidTerminate(old)
        await expect("网页内容进程已终止，请重新打开页面"){_ = try await net.perform(["op":"read"])}
        await expect("未开启提交权限"){_ = try await net.perform(["op":"request","method":"POST"])}
        try net.begin(root:root,storage:root)
        net.webViewWebContentProcessDidTerminate(old)
        net.webView(old,didFail:nil,withError:Problem("stale"))
        await expect("尚未打开页面"){_ = try await net.perform(["op":"read"])}
        net.endTurn()
        await expect("本轮浏览已结束"){_ = try await net.perform(["op":"read"])}
        print("Online: termination, write denial, stale events and end of turn passed")
    }
}
