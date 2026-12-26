import Foundation
import JavaScriptCore

// A dedicated process per saved revision. No file, credential or system bridge.
typealias Object=[String:Any]
func readPacket()->Object?{
    guard let line=readLine() else{return nil}
    return (try? JSONSerialization.jsonObject(with:Data(line.utf8))) as? Object
}
func writePacket(_ packet:Object){
    guard let bytes=try? JSONSerialization.data(withJSONObject:packet) else{exit(1)}
    FileHandle.standardOutput.write(bytes+Data([10]))
}
guard let ctx=JSContext(),let start=readPacket(),let script=start["program"] as? String else{exit(2)}
var failure:String?
ctx.exceptionHandler={_,exception in failure=exception?.toString() ?? "JavaScript error"}
let drawing=start["drawing"] as? Bool == true
if drawing {
    // Bound work even if the panel disappears during a call.
    alarm(3)
}else{
    let transfer:@convention(block)(String)->String={s in
        guard let data=try? JSONSerialization.jsonObject(with:Data(s.utf8)) as? Object else{return "{}"}
        writePacket(["request":data])
        guard let packet=readLine() else{exit(0)}
        return packet
    }
    ctx.setObject(transfer,forKeyedSubscript:"_request" as NSString)
    ctx.evaluateScript("""
    "use strict";
    function http(request) {
        const response=JSON.parse(_request(JSON.stringify(request)));
        if (response.failure) throw Error(response.failure);
        return response.result;
    }
    """)
}
ctx.evaluateScript(script)
if let failure {writePacket(["failure":failure]);exit(3)}
guard let handler=ctx.objectForKeyedSubscript("handle"),!handler.isUndefined else{
    writePacket(["failure":"缺少 handle(action, input, state)"]);exit(3)
}
if drawing {alarm(0)}
writePacket(["ready":true])
while let message=readPacket(){
    autoreleasepool {
        if drawing {alarm(3)}
        defer{if drawing {alarm(0)}}
        failure=nil
        let args:[Any]=[message["action"] ?? "",message["input"] ?? NSNull(),message["state"] ?? Object()]
        let response=ctx.evaluateScript("""
        (function(action,input,state) {
            const result=handle(action,input,state);
            if (result && typeof result.then === 'function') throw Error('Use synchronous handle');
            return JSON.stringify({result:result===undefined?null:result,state});
        })
        """)?.call(withArguments:args)?.toString()
        if let failure {writePacket(["failure":failure])}
        else if let response,let obj=try? JSONSerialization.jsonObject(with:Data(response.utf8)) as? Object {writePacket(obj)}
        else{writePacket(["failure":"程序未返回 JSON"])}
    }
}
