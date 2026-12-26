import WebKit

struct ButtonTarget{
    let item:Kept
    let shelf:Shelf
}

// Only the isolated WebKit world can post messages. The page supplies data,
// not native method names, code, paths, grants or the identity of the program.
@MainActor final class ButtonBridge:NSObject,WKScriptMessageHandlerWithReply{
    let target:ButtonTarget
    weak var web:WKWebView?
    init(_ target:ButtonTarget){self.target=target}
    static let script = #"""
    document.addEventListener("click",async e=>{
      if(!e.isTrusted) return;
      const button=e.target.closest("button[data-ordinx-action]");
      if(!button || button.disabled) return;
      const action=button.dataset.ordinxAction;
      const input=button.dataset.ordinxInput || "null";
      let detail;
      try{
        const result=await window.webkit.messageHandlers.ordinxButton.postMessage({action,input});
        detail={action,result:JSON.parse(result)};
      }catch(error){detail={action,error:String(error)}}
      document.dispatchEvent(new CustomEvent("ordinx:result",{detail}));
    },true);
    """#
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage,
                               replyHandler:@escaping @MainActor (Any?,String?)->Void){
        guard let web,message.webView===web,message.frameInfo.isMainFrame,
              let args=message.body as? Object,let action=args["action"] as? String,
              let raw=args["input"] as? String else{replyHandler(nil,"按钮无效");return}
        Task{
            do{
                let input=try JSONSerialization.jsonObject(with:Data(raw.utf8),options:.fragmentsAllowed)
                let value=try await Programs.shared.invoke(target.item,target.shelf,action:action,input:input)
                let data=try JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed)
                replyHandler(String(decoding:data,as:UTF8.self),nil)
            }catch{replyHandler(nil,error.localizedDescription)}
        }
    }
}
