import WebKit

extension PageChoice {
    // Only a native user action asks for a snapshot. Nothing here can authorize a tool.
    static let captureScript = #"""
    (() => {
      const root = document.documentElement;
      const fields = [];
      const controls = document.querySelectorAll('input,textarea,select');
      controls.forEach((el,i) => {
        if (el.closest('[hidden],[aria-hidden="true"],[inert]') ||
            !el.checkVisibility({opacityProperty:true,visibilityProperty:true})) return;
        if (el.type==='password' || el.type==='hidden' || el.type==='file' ||
            el.matches('[autocomplete*="password"],[autocomplete*="cc-"],[autocomplete="one-time-code"]') ||
            ['submit','button','reset','image'].includes(el.type)) return;
        let value=el.type==='checkbox'||el.type==='radio' ? el.checked :
             el.tagName==='SELECT' ? Array.from(el.selectedOptions,o=>o.index) : el.value;
        fields.push({i,type:el.type,id:el.id,name:el.name,value});
      });
      const state={fields};
      if (root.dataset.ordinxState) state.custom=JSON.parse(root.dataset.ordinxState);
      return JSON.stringify(state);
    })()
    """#
    static let applyScript = #"""
    const state=JSON.parse(snapshot);
    const controls=document.querySelectorAll('input,textarea,select');
    for (const field of state.fields) {
      const el=controls[field.i];
      if (!el || el.type!==field.type || el.id!==field.id || el.name!==field.name ||
          ['password','hidden','file'].includes(el.type)) continue;
      if (el.type==='checkbox' || el.type==='radio') el.checked=field.value;
      else if (el.tagName==='SELECT') {
        for (const o of el.options) o.selected=field.value.includes(o.index);
      } else el.value=field.value;
      el.dispatchEvent(new Event('input',{bubbles:true}));
      el.dispatchEvent(new Event('change',{bubbles:true}));
    }
    if (Object.hasOwn(state,'custom')){
      document.documentElement.dataset.ordinxState=JSON.stringify(state.custom);
      document.dispatchEvent(new CustomEvent('ordinx:restore',{detail:state.custom}));
    }
    return true;
    """#
    func snapshot()async throws->String{
        guard let web,!web.isLoading else{throw Problem("请等页面加载完成")}
        let raw=try await web.evaluateJavaScript(Self.captureScript,in:nil,contentWorld:.defaultClient)
        guard let text=raw as? String else{throw Problem("无法读取页面状态")}
        return text
    }
    func restore(_ snapshot:String)async throws{
        guard let web else{throw Problem("页面已关闭")}
        _=try await web.callAsyncJavaScript(Self.applyScript,arguments:["snapshot":snapshot],in:nil,contentWorld:.defaultClient)
    }
}
