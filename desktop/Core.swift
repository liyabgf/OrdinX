import Foundation
import Security
import CFNetwork

typealias Object = [String:Any]
struct Problem: LocalizedError {
    let errorDescription:String?
    init(_ message:String){errorDescription=message}
}
func object(_ data:Data) throws -> Object {
    guard let value = try JSONSerialization.jsonObject(with:data) as? Object else {throw Problem("无法读取记录")}
    return value
}
func encoded(_ data:Object)throws ->Data {
    try JSONSerialization.data(withJSONObject:data) + Data([10])
}

final class NoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
// Model requests only. Classify numeric transport errors, never provider text.
// A trust, configuration or cancellation error wins over a nested socket error.
enum ModelTransportFault:String {
    case timeout="模型请求超时"
    case disconnected="暂时无法连接模型服务"
    case tls="模型服务 TLS 握手失败"

    static func classify(_ error:Error)->Self? {
        var cause=error as NSError
        var result:Self?
        for _ in 0..<8 {
            let info=cause.userInfo
            if info[NSURLErrorFailingURLPeerTrustErrorKey] != nil {return nil}
            if cause.domain==NSURLErrorDomain || cause.domain==(kCFErrorDomainCFNetwork as String) {
                switch URLError.Code(rawValue:cause.code) {
                case .timedOut: result = .timeout
                case .networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed,
                     .notConnectedToInternet,.zeroByteResource: result = .disconnected
                case .secureConnectionFailed: result = .tls
                case .unknown: break
                default:return nil
                }
            }else if cause.domain==NSPOSIXErrorDomain {
                switch Int32(exactly:cause.code) {
                case ETIMEDOUT: result = .timeout
                case ECONNRESET,ECONNABORTED,ECONNREFUSED,EPIPE,ENETDOWN,ENETRESET,ENETUNREACH,EHOSTDOWN,EHOSTUNREACH,ENOTCONN:
                    result = .disconnected
                default:return nil
                }
            }else if cause.domain != NSOSStatusErrorDomain {return nil}

            // CFNetwork may nest the TLS status instead of returning an OSStatus error.
            let status=cause.domain==NSOSStatusErrorDomain ? cause.code :
                ((info["_kCFStreamErrorDomainKey"] as? Int)==Int(kCFStreamErrorDomainSSL) ? info["_kCFStreamErrorCodeKey"] as? Int : nil)
            if let status {
                switch Int32(exactly:status) {
                case errSSLNetworkTimeout: result = .timeout
                case errSSLClosedAbort,errSSLClosedNoNotify,errSSLTransportReset,errSSLConnectionRefused:
                    result = .disconnected
                case errSSLHandshakeFail,errSSLPeerHandshakeFail,errSSLPeerInternalError: result = .tls
                default:return nil
                }
            }
            guard let next=info[NSUnderlyingErrorKey] as? NSError else{return result}
            cause=next
        }
        return nil
    }
}

struct Provider {
    var address = "https://api.openai.com/v1/chat/completions"
    var model = "" {didSet{if oldValue != model{account=UUID();needsKey=false}}}
    var key = "" {didSet{if oldValue.trimmingCharacters(in:.whitespacesAndNewlines) != token{account=UUID();needsKey=false}}}
    var streaming=false
    var anonymous=false
    var account=UUID()
    var needsKey=false
    var token:String {key.trimmingCharacters(in:.whitespacesAndNewlines)}

    mutating func setAddress(_ next:String) {
        let old=try? endpoint()
        address=next
        if old == nil || (try? endpoint()) != old {
            key=""
            account=UUID()
            anonymous=false
            needsKey=false
        }
    }
    var modelID:String {model.trimmingCharacters(in:.whitespacesAndNewlines)}
    func endpoint() throws -> URL {
        let raw=address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard var parts=URLComponents(string:raw),let host=parts.host,!host.isEmpty,
              parts.user==nil,parts.password==nil,parts.query==nil,parts.fragment==nil,
              parts.scheme=="https" || (parts.scheme=="http" && host=="127.0.0.1") else {
            throw Problem("请使用 HTTPS 地址。本机可使用 http://127.0.0.1 和端口号。")
        }
        let path=parts.percentEncodedPath
        let base=path.hasSuffix("/") ? String(path.dropLast()) : path
        if base.isEmpty {
            parts.percentEncodedPath="/v1/chat/completions"
        }else if base.hasSuffix("/v1") {
            parts.percentEncodedPath=base+"/chat/completions"
        }else if base.hasSuffix("/responses") || base.hasSuffix("/messages") {
            throw Problem("当前使用 Chat Completions，请填写该协议对应的地址。")
        }
        guard let url=parts.url else {throw Problem("无法识别接口地址")}
        return url
    }
    func validate() throws -> URL {
        guard !modelID.isEmpty else {throw Problem("请拉取并选择模型，或手动输入模型名称")}
        return try authenticatedEndpoint()
    }
    private func authenticatedEndpoint() throws -> URL {
        if needsKey {throw Problem("请在模型设置中检查本机密钥")}
        let url=try endpoint()
        if token.isEmpty && url.host != "127.0.0.1" && !anonymous {
            throw Problem("尚未填写 API 密钥。若服务允许免密访问，请明确选择免密。")
        }
        if token.contains(where:{$0.isWhitespace || $0.isNewline}) {
            throw Problem("密钥中含有空格或换行，请仅粘贴密钥本身。")
        }
        return url
    }

    // Only relay known error categories. Providers may echo submitted text or credentials.
    private struct TemporaryFailure:LocalizedError {
        let reason:String
        let minimumDelay:Int
        init(_ reason:String,minimumDelay:Int=0) {
            self.reason=reason
            self.minimumDelay=minimumDelay
        }
        var errorDescription:String? {reason}
    }

    // A provider's minimum wait must never be shortened to fit our local budget.
    private static func retryAfter(_ response:HTTPURLResponse)->Int {
        guard let raw=response.value(forHTTPHeaderField:"Retry-After")?.trimmingCharacters(in:.whitespacesAndNewlines),
              !raw.isEmpty else{return 0}
        if raw.allSatisfy({$0.isNumber}) {return Int(raw) ?? Int.max}
        let format=DateFormatter()
        format.locale=Locale(identifier:"en_US_POSIX")
        format.timeZone=TimeZone(secondsFromGMT:0)
        format.dateFormat="EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date=format.date(from:raw) else{return 0}
        return max(0,Int(ceil(date.timeIntervalSinceNow)))
    }
    static func failure(_ status:Int,_ data:Data, hasKey:Bool=false)->Problem{
        if status==401 {
            return Problem(hasKey
                ? "模型服务返回 HTTP 401。本次请求已附密钥，服务未接受。请核对服务地址和密钥是否匹配、是否仍有效。"
                : "模型服务返回 HTTP 401。本次请求未附密钥，请在模型配置中填写。")
        }
        let error=(try? object(data))?["error"] as? Object
        let code=(error?["code"] as? String) ?? (error?["type"] as? String)
        let advice:String
        switch code {
        case "model_not_found","invalid_model","DeploymentNotFound":
            advice="服务找不到这个模型或部署，请核对模型名称和当前账户的访问权限。"
        case "route_not_found","endpoint_not_found","invalid_url":
            advice="服务找不到这个接口，请核对配置页显示的请求地址。"
        default:
            switch status {
            case 404: advice="请核对请求地址、模型名称，以及服务是否支持 Chat Completions。"
            case 403: advice="请核对密钥和模型访问权限。"
            case 429: advice="请检查请求频率和可用额度。"
            default: advice="请检查服务状态和接口配置。"
            }
        }
        return Problem("模型服务返回 HTTP \(status)。\(advice)")
    }
    // A local stop confirms that the loop ended, not the outcome of tools.
    private static func toolAttempts(_ receipt:Object?)->Int? {
        guard let facts=receipt?["observed"] as? Object,let n=facts["tool_attempts"] as? Int,n>=0,
              CFGetTypeID(facts["tool_attempts"] as CFTypeRef) != CFBooleanGetTypeID() else{return nil}
        return n
    }
    static func stoppedBeforeTools(_ receipt:Object?)->Bool {
        receipt?["state"] as? String=="stopped" && toolAttempts(receipt)==0
    }
    // Project clients and panels may see these facts, never raw diagnostic
    // detail, local paths or the contents of a returned draft.
    static func stopNotice(_ receipt:Object,version:Int?=nil)->String {
        var text=version.map{"v\($0) · "} ?? ""
        if receipt["state"] as? String=="unsaved" {text+="未保存。"}
        else if receipt["state"] as? String=="stopped" {
            text+=TurnProgress.stopReason(receipt)?.summary ?? "本轮已停止，原因待核对。"
        }else{return text+"结果未知。重试前请先核对实际结果。"}
        if let count=toolAttempts(receipt) {
            if count==0 {return text+"回执未记录工具尝试。"}
            text+="回执记录了 \(count) 次工具尝试。"
        }else{text+="操作情况未知。"}
        return text+"重试前请先核对实际结果。"
    }
    static func stopSummary(_ receipt:Object?,scheduled:Bool=false)->String {
        let legacy=receipt?["stop"] as? String ?? "缺少回执"
        guard let receipt,let progress=receipt["progress"] as? Object else {
            return legacy=="Cancelled" ? "本轮已停止。":stopText(legacy)
        }
        guard let reason=TurnProgress.stopReason(receipt) else{return "停止原因待核对。"}
        switch reason {
        case .cancelled where scheduled:return "已按要求停止。"
        case .model,.storage,.protocolError:return progress["detail"] as? String ?? legacy
        default:return reason.summary
        }
    }
    static func stopMessage(_ receipt:Object,version:Int?=nil)->String {
        var message=stopSummary(receipt)
        if let version,receipt["state"] as? String=="stopped" {message+=" 草稿：v\(version)。"}
        if !stoppedBeforeTools(receipt) {
            message+=version==nil ? " 请到「恢复」核对记录，重试前先检查实际结果。":" 重试前请先核对实际结果。"
        }
        return message
    }
    static func stopText(_ reason:String)->String {
        if reason=="Model(\"模型服务返回 HTTP 404\")" {
            return failure(404,Data()).localizedDescription
        }
        if reason.hasPrefix("Model(\""),reason.hasSuffix("\")"){
            return String(reason.dropFirst(7).dropLast(2))
        }
        return reason
    }
    static func localModel(_ url:URL)->Bool {
        #if PROBE
        if url.path.hasPrefix("/cloud/"){return false}
        #endif
        return url.host=="127.0.0.1"
    }
    func reply(_ input:Object, automaticRetry:Bool,
               onRetry:@MainActor (String)throws->Void, onText:@MainActor (String)->Void) async throws ->Object {
        let endpoint=try validate()
        let local=Self.localModel(endpoint)
        var request=URLRequest(url:endpoint)
        request.httpMethod="POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if !token.isEmpty {request.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")}
        var body:Object=["model":modelID,"stream":streaming,"messages":input["messages"] ?? []]
        body["tools"]=input["tools"] ?? []
        request.httpBody=try encoded(body)
        // Keep the exact same request, including tool results. Only a complete reply reaches the core.
        let delays=[10,20,30,60]
        var retries=0
        while true {
            try Task.checkCancellation()
            let failure:TemporaryFailure
            do {
                return try await perform(request,local:local,onText:onText)
            }
            catch let error as TemporaryFailure {failure=error}
            catch {
                try Task.checkCancellation()
                guard let fault=ModelTransportFault.classify(error) else{throw error}
                failure=TemporaryFailure(fault.rawValue)
            }
            try Task.checkCancellation()
            guard automaticRetry else{throw failure}
            guard retries < delays.count else{
                throw Problem("\(failure.reason)。已自动重试 \(retries) 次，仍未成功，本轮已停止。")
            }
            let wait=max(delays[retries],failure.minimumDelay)
            guard wait<=60 else{throw Problem("\(failure.reason)。服务要求等待超过 60 秒，本轮已停止，请稍后再试。")}
            retries+=1
            try await onRetry("\(failure.reason) · \(wait) 秒后自动重试 \(retries)/\(delays.count) · 可能重复计费")
            try await Task.sleep(nanoseconds:UInt64(wait)*1_000_000_000)
            try await onRetry("正在重试模型请求 \(retries)/\(delays.count)")
        }
    }

    private func modelSession(local:Bool,timeout:TimeInterval,resourceLimit:TimeInterval?=nil)->URLSession {
        let config=URLSessionConfiguration.ephemeral
        if local {config.connectionProxyDictionary=[:]}
        config.urlCredentialStorage=nil
        config.httpCookieStorage=nil
        config.urlCache=nil
        config.timeoutIntervalForRequest=timeout
        if let resourceLimit {config.timeoutIntervalForResource=resourceLimit}
        return URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
    }

    func modelsEndpoint() throws -> URL {
        let chat=try authenticatedEndpoint()
        guard var parts=URLComponents(url:chat,resolvingAgainstBaseURL:false) else{throw Problem("无法识别接口地址")}
        let suffix="/chat/completions"
        var path=parts.percentEncodedPath
        if path.hasSuffix("/"){path.removeLast()}
        guard path.hasSuffix(suffix) else{throw Problem("无法从自定义地址推断模型列表接口，请手动输入模型名称。")}
        parts.percentEncodedPath=String(path.dropLast(suffix.count))+"/models"
        guard let url=parts.url else{throw Problem("无法识别模型列表地址")}
        return url
    }

    func fetchModels() async throws -> [String] {
        let url=try modelsEndpoint()
        var request=URLRequest(url:url)
        request.httpMethod="GET"
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        let secret=token
        if !secret.isEmpty {request.setValue("Bearer "+secret,forHTTPHeaderField:"Authorization")}
        let transport=modelSession(local:Self.localModel(url),timeout:20,resourceLimit:20)
        defer {transport.invalidateAndCancel()}
        try Task.checkCancellation()
        let (bytes,head)=try await transport.bytes(for:request)
        guard let http=head as? HTTPURLResponse else {throw Problem("未收到模型列表响应。")}
        switch http.statusCode {
        case 200...299: break
        case 404,405: throw Problem("服务未提供模型列表，请手动输入模型名称。")
        case 300...399: throw Problem("模型列表接口要求跳转，请核对服务地址。")
        default: throw Self.failure(http.statusCode,Data(),hasKey:!secret.isEmpty)
        }
        var data=Data()
        for try await byte in bytes {
            guard data.count<4194304 else{throw Problem("模型列表过大，请手动输入模型名称。")}
            data.append(byte)
        }
        guard let rows=(try? object(data))?["data"] as? [Any] else{
            throw Problem("无法识别模型列表，请手动输入模型名称。")
        }
        var ids=Set<String>()
        for row in rows {
            guard let raw=(row as? Object)?["id"] as? String else{continue}
            let id=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !id.isEmpty, id.utf8.count<=512, id.rangeOfCharacter(from:.controlCharacters)==nil,
                  id != secret, secret.utf8.count<8 || !id.contains(secret) else{continue}
            ids.insert(id)
        }
        guard !ids.isEmpty else{throw Problem("未找到可选模型，请检查账户权限或手动输入。")}
        return ids.sorted()
    }

    private static func permanent(_ error:Object)->Bool {
        let codes=["insufficient_quota","billing_hard_limit_reached","invalid_api_key","model_not_found",
                   "invalid_model","invalid_request_error","context_length_exceeded","authentication_error","permission_denied"]
        return ["code","type"].contains{codes.contains(error[$0] as? String ?? "")}
    }

    // Some gateways report a temporary failure inside HTTP 200, including SSE.
    private static func temporary(_ error:Object)->Bool {
        let codes=["rate_limit_exceeded","rate_limit_error","overloaded_error","server_error","service_unavailable"]
        return !permanent(error) && ["code","type"].contains{codes.contains(error[$0] as? String ?? "")}
    }

    private func perform(_ request:URLRequest,local:Bool,onText:@MainActor (String)->Void) async throws ->Object {
        let transport=modelSession(local:local,timeout:600)
        // Model transport is controlled by its conversation, never by the tools switch.
        defer {transport.invalidateAndCancel()}
        try Task.checkCancellation()
        let data:Data
        let response:URLResponse
        if streaming {
            let (bytes,head)=try await transport.bytes(for:request)
            if let http=head as? HTTPURLResponse,(200...299).contains(http.statusCode),
               head.mimeType=="text/event-stream" {
                // Headers/heartbeats alone aren't a reply. Never replay a partial
                // answer, even when the only delta was an invisible tool fragment.
                var started=false
                do {return try await Self.readStream(bytes,started:&started,onText:onText)}
                catch {
                    try Task.checkCancellation()
                    if error is Problem {throw error}
                    if started {throw Problem("模型回复传输中断，本次返回的操作未执行。")}
                    let reason=(error as? TemporaryFailure)?.reason ?? ModelTransportFault.classify(error)?.rawValue
                    guard let reason else{throw error}
                    throw TemporaryFailure(reason,minimumDelay:Self.retryAfter(http))
                }
            }
            var buffer=Data()
            for try await byte in bytes {buffer.append(byte)}
            data=buffer;response=head
        }else{
            (data,response)=try await transport.data(for:request)
        }
        guard let http=response as? HTTPURLResponse else {throw Problem("模型服务没有返回 HTTP 回应")}
        if [408,429,500,502,503,504,521,522,523,524,525,529].contains(http.statusCode) {
            let error=(try? object(data))?["error"] as? Object
            if let error,Self.permanent(error) {
                throw Self.failure(http.statusCode,data,hasKey:!token.isEmpty)
            }
            throw TemporaryFailure("模型服务返回 HTTP \(http.statusCode)",minimumDelay:Self.retryAfter(http))
        }
        guard (200...299).contains(http.statusCode) else {throw Self.failure(http.statusCode,data,hasKey:!token.isEmpty)}
        if data.isEmpty && http.statusCode==200 {
            throw TemporaryFailure("模型服务返回空响应",minimumDelay:Self.retryAfter(http))
        }
        let result=try object(data)
        if result["choices"]==nil,let error=result["error"] as? Object,Self.temporary(error) {
            throw TemporaryFailure("模型服务暂时不可用",minimumDelay:Self.retryAfter(http))
        }
        guard result["choices"] != nil else {throw Problem("请检查模型是否支持 Chat Completions")}
        return ["choices":result["choices"]!, "usage":result["usage"] ?? NSNull()]
    }

    // Stream errors arrive inside a successful HTTP response. Never display the
    // raw message or an unknown code: both can contain echoed request data.
    private static func streamFailure(_ error:Any)->Problem {
        let detail=error as? Object
        let advice:String
        switch (detail?["code"] as? String) ?? (detail?["type"] as? String) {
        case "context_length_exceeded": advice="上下文过长，请减少本次发送的内容。"
        case "rate_limit_exceeded": advice="请求过于频繁，请稍后再试。"
        case "insufficient_quota","billing_hard_limit_reached": advice="请检查账户额度。"
        case "invalid_api_key": advice="请核对服务地址和密钥。"
        case "model_not_found","invalid_model": advice="请核对模型名称和访问权限。"
        default: advice="请稍后再试。"
        }
        return Problem("模型服务在流式回复中报错。\(advice)未执行这段回复中的操作。")
    }

    // A partial tool call never reaches Rust. Preserve provider indices and IDs.
    private static func readStream(_ bytes:URLSession.AsyncBytes, started:inout Bool, onText:@MainActor (String)->Void) async throws ->Object {
        var text="",reason:String?,usage:Object?
        var calls=[Int:[String:String]]()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else{continue}
            let payload=line.dropFirst(5).trimmingCharacters(in:.whitespaces)
            if payload=="[DONE]" {started=true;break}
            guard let chunk=try? object(Data(payload.utf8)) else{
                throw Problem("模型流数据不是有效的 JSON 对象。可在模型设置中关闭「流式显示回复」后重试。未执行这段回复中的操作。")
            }
            if let error=chunk["error"],!(error is NSNull) {
                if !started,let detail=error as? Object,temporary(detail) {
                    throw TemporaryFailure("模型服务暂时不可用")
                }
                throw streamFailure(error)
            }
            guard let choices=chunk["choices"] as? [Object] else{
                throw Problem("模型流格式不兼容，无法读取 choices。可在模型设置中关闭「流式显示回复」后重试。未执行这段回复中的操作。")
            }
            if let value=chunk["usage"] as? Object {usage=value}
            guard let choice=choices.first else{continue}
            guard reason==nil, (choice["index"] as? Int ?? 0)==0 else{throw Problem("模型返回了多组冲突的内容")}
            let delta=choice["delta"] as? Object ?? [:]
            if choice["finish_reason"] is String || delta.contains(where:{key,value in
                key != "role" && !(value is NSNull) && (value as? String) != ""
            }) {started=true}
            if let part=delta["content"] as? String,!part.isEmpty {
                text+=part
                await onText(part)
            }
            for call in delta["tool_calls"] as? [Object] ?? [] {
                guard let i=call["index"] as? Int,i>=0 else{throw Problem("缺少工具调用序号")}
                if let id=call["id"] as? String {calls[i,default:[:]]["id",default:""]+=id}
                if let fn=call["function"] as? Object {
                    for key in ["name","arguments"] {
                        if let part=fn[key] as? String {calls[i,default:[:]][key,default:""]+=part}
                    }
                }
            }
            reason=choice["finish_reason"] as? String
        }
        if !started {throw TemporaryFailure("模型回复开始前连接中断")}
        guard let reason, (reason=="stop" && calls.isEmpty) || (reason=="tool_calls" && !calls.isEmpty) else{
            throw Problem("回复中断或未完成，本次返回的操作未执行。")
        }
        var message:Object=["content":text]
        if !calls.isEmpty {
            message["tool_calls"]=try (0..<calls.count).map{ index -> Object in
                guard let call=calls[index],let id=call["id"],let name=call["name"],let args=call["arguments"],
                      (try? object(Data(args.utf8))) != nil else{throw Problem("工具调用未收完整")}
                return ["id":id,"type":"function","function":["name":name,"arguments":args]]
            }
        }
        var result:Object=["choices":[["finish_reason":reason,"message":message]]]
        if let usage{result["usage"]=usage}
        return result
    }

}

// One process per action. Only the goal, model identity and actual replies enter the core.
final class Core {
    let runID=UUID()
    let process=Process(), input=Pipe(), output=Pipe()
    init(_ args:[String]){
        process.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ox-core")
        process.arguments=args
        #if PROBE
        let temp=ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        #else
        let temp=NSTemporaryDirectory()
        #endif
        process.environment=["PATH":"/usr/bin:/bin","TMPDIR":temp]
        process.standardInput=input
        process.standardOutput=output
        process.standardError=output
    }
    // EOF can race the last stdout message. Never infer success from an
    // answer, a matching prompt or a newer receipt from another invocation.
    func storedReceipt(_ root:URL,version:Int)->Object? {
        let file=root.appendingPathComponent("versions/\(version)/receipt.json")
        guard let data=try? Data(contentsOf:file),let info=try? object(data),
              info["version"] as? Int==version,info["run_id"] as? String==runID.uuidString,
              let state=info["state"] as? String,
              ["conversation","review","returned","stopped","unsaved"].contains(state) else{return nil}
        return info
    }
    func post(_ value:Object)throws{
        #if PROBE
        if var frame=batch {
            guard let text=value["note"] as? String,value["ordinal"] as? Int==notes.count+2,
                  value["run_id"] as? String==runID.uuidString else{throw Problem("invalid batch")}
            notes.append(text)
            if notes.count<Self.batchNextNotes {return}
            frame["initial_notes"]=notes
            batch=nil;Self.batchNextNotes=0
            return try post(frame)
        }
        if Self.batchNextNotes>0 && value["run_id"] as? String==runID.uuidString {batch=value;return}
        #endif
        try input.fileHandleForWriting.write(contentsOf:encoded(value))
    }
    static func call(_ args:[String],_ value:Object?=nil,reading job:ProjectJob?=nil)throws->Object{
        try job?.check()
        let core=Core(args)
        try core.process.run()
        job?.track(core.process)
        defer{job?.track(nil)}
        if let value {try core.post(value)}
        try core.input.fileHandleForWriting.close()
        let data=core.output.fileHandleForReading.readDataToEndOfFile()
        core.process.waitUntilExit()
        try job?.check()
        guard core.process.terminationStatus==0 else {throw Problem(String(decoding:data,as:UTF8.self))}
        return try object(data)
    }
    #if PROBE
    static var failNextStartAfterRead=false
    // Test barrier: flush a launch and N real submissions in one frame.
    static var batchNextNotes=0
    private var batch:Object?
    private var notes=[String]()
    #endif
    func start(_ data:Object, receive:@escaping(Object)->Void, finish:@escaping(String?)->Void)throws{
        // A lost reader must become a failed send, not terminate the host.
        guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{throw Problem("无法建立核心通道。")}
        #if PROBE
        if Self.failNextStartAfterRead {
            Self.failNextStartAfterRead=false
            process.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/fault-core")
        }
        #endif
        try process.run()
        do {try post(data)}catch{process.terminate();throw error}
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            var buffer=Data(), failure:String?
            let handle=output.fileHandleForReading
            while true {
                let chunk=handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let index=buffer.firstIndex(of:10){
                    let line=Data(buffer.prefix(upTo:index))
                    buffer.removeSubrange(...index)
                    if let event=try? object(line){
                        DispatchQueue.main.async{receive(event)}
                    }else{failure=String(decoding:line,as:UTF8.self)}
                }
            }
            process.waitUntilExit()
            let error=failure ?? (process.terminationStatus==0 ? nil : "核心意外退出")
            DispatchQueue.main.async{finish(error)}
        }
    }
}


// Counts include the goal. An ordinal is meaningful only inside this run.
// Missing or inconsistent evidence never licenses discarding owner text.
struct TurnProgress {
    enum Reason:String {
        case cancelled="Cancelled",model="Model",deadline="Deadline",budget="CallBudget",storage="Storage",protocolError="Protocol"
        var summary:String {
            switch self {
            case .cancelled:return "本轮已停止。"
            case .model:return "本次模型请求未取得有效回复。"
            case .storage:return "保存时出错。"
            case .protocolError:return "未能处理本次通信，本轮未完成。"
            case .deadline:return "本次运行时间已用完，尚未完成。"
            case .budget:return "本次调用次数已用完，尚未完成。"
            }
        }
    }
    static func stopReason(_ receipt:Object)->Reason? {
        guard let value=receipt["progress"] else{return receipt["stop"] as? String=="Cancelled" ? .cancelled:nil}
        return ((value as? Object)?["stop_kind"] as? String).flatMap(Reason.init(rawValue:))
    }
    static func wasCancelled(_ receipt:Object)->Bool {stopReason(receipt) == .cancelled}
    let recorded,answered:Int
    let reason:Reason?
    var rejected:Bool {reason != nil && reason != .cancelled && answered==0}
    // A later failed request can include new notes after a valid tool reply.
    // A deliberate stop keeps the journal; never turn it into a fresh send.
    var retained:Int {reason == .cancelled ? recorded:answered}
    init?(_ receipt:Object?,count:Int) {
        guard let receipt,let progress=receipt["progress"] as? Object,
              let r=progress["recorded"] as? Int,let a=progress["answered"] as? Int,
              r>=0,r<=count,a>=0,a<=r else{return nil}
        guard CFGetTypeID(progress["recorded"] as CFTypeRef) != CFBooleanGetTypeID(),
              CFGetTypeID(progress["answered"] as CFTypeRef) != CFBooleanGetTypeID() else{return nil}
        recorded=r;answered=a
        reason=Self.stopReason(receipt)
        switch receipt["state"] as? String {
        case "stopped","unsaved":guard reason != nil else{return nil}
        case "review","conversation","returned":
            guard progress["stop_kind"] is NSNull,r>0,r==a,
                  let answer=receipt["answer"] as? String,!answer.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
        default:return nil
        }
    }
}

// This is a write-ahead field on the existing project index, never model
// history. It also protects a parked desk whose old index entry is still live.
struct ProjectInputs:Codable,Equatable,Sendable {
    let run:UUID
    let version:Int
    var texts:[String]
    func progress(_ receipt:Object?)->TurnProgress? {
        guard receipt?["run_id"] as? String==run.uuidString,receipt?["version"] as? Int==version else{return nil}
        return TurnProgress(receipt,count:texts.count)
    }
    func pending(_ receipt:Object?)->[String] {
        Array(texts.dropFirst(progress(receipt)?.retained ?? 0))
    }
}
