import SwiftUI

// The caller can supply request content, never a replacement destination or header.
struct ServiceRoute:Codable,Identifiable,Equatable {
    let id:UUID
    let title:String
    let url:String
    let method:String
    let header:String
    var binding:String {"service "+method+" "+header+" "+url}
    var label:String {title+" · "+method+" "+url}
    init(title:String,url:String,method:String,header:String)throws{
        let dest=try WebAddress.validated(url)
        guard !title.isEmpty,dest.query==nil,dest.fragment==nil,
              ["GET","POST","PUT","PATCH","DELETE"].contains(method),
              ["Bearer","X-API-Key"].contains(header) else{throw Problem("请核对名称、请求方法和接口地址，网址不能包含密钥或查询参数")}
        self.id=UUID();self.url=dest.absoluteString;self.method=method
        self.title=title;self.header=header
    }
    func fetch(_ args:Object,store:SecretStore)async throws->Object {
        try Task.checkCancellation()
        guard args["url"]==nil,args["headers"]==nil,args["method"]==nil else{
            throw Problem("已绑定的接口不接受替换地址、请求头或请求方式")
        }
        let token=try store.read(id,binding:binding)
        guard !token.isEmpty,!token.contains(where:{$0.isNewline}) else{throw Problem("外部凭据无效")}
        let dest=try WebAddress.validated(url)
        var request:Object=["op":"request","url":url,"method":method]
        if let input=args["input"],!(input is NSNull){
            if method=="GET"{
                guard let params=input as? [String:String],var parts=URLComponents(url:dest,resolvingAgainstBaseURL:false)
                else{throw Problem("读取参数须为文本键值对")}
                parts.queryItems=params.sorted(by:{$0.key<$1.key}).map{URLQueryItem(name:$0.key,value:$0.value)}
                parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
                guard let final=parts.url else{throw Problem("无效查询参数")}
                request["url"]=final.absoluteString
            }else{
                request["headers"]=["Content-Type":"application/json"]
                request["body"]=String(decoding:try JSONSerialization.data(withJSONObject:input,options:.fragmentsAllowed),as:UTF8.self)
            }
        }
        let auth=header=="Bearer" ? ("Authorization","Bearer "+token):("X-API-Key",token)
        let result:Object
        do{result=try await WebAddress.fetch(request,allowed:[WebAddress.origin(dest)],secret:auth)}
        catch{throw Problem("外部连接未完成，请核对服务状态")}
        try Task.checkCancellation()
        let code=result["status"] as? Int ?? 0
        guard (200...299).contains(code) else{throw Problem("接口 HTTP \(code)，操作未确认")}
        let text=result["text"] as? String ?? ""
        guard !text.contains(token) else{throw Problem("响应中包含凭据，已拦截")}
        var reply:Object=["status":code,"text":text,"service":title,"bytes":result["bytes"] ?? 0]
        if result["next"] != nil {reply["partial"]=true}
        return reply
    }
}
@MainActor extension Space {
    var routes:[ServiceRoute]{state.routes ?? []}
    func connect(_ route:ServiceRoute,key:String)throws{
        let token=key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !token.isEmpty,!token.contains(where:{$0.isNewline}) else{throw Problem("请填写有效凭据")}
        try secrets.save(token,id:route.id,binding:route.binding)
        do{try change(SpaceLog(source:"我",action:"登记外部接口",detail:route.label)){$0.routes=($0.routes ?? [])+[route]}}
        catch{try? secrets.remove(route.id,binding:route.binding);throw error}
    }
    func disconnect(_ route:ServiceRoute)throws{
        for grant in projectGrants {
            if case .service(let old,_)=grant.resource,old==route {try revokeScoped(grant.id)}
        }
        try secrets.remove(route.id,binding:route.binding)
        try change(SpaceLog(source:"我",action:"移除外部接口",detail:route.label)){s in
            s.routes?.removeAll{$0.id==route.id}
            for i in s.grants.indices {s.grants[i].routes?.removeAll{$0==route.id}}
        }
    }
    func requestService(_ args:Object,grant:Access)async throws->Object{
        guard let key=args["id"] as? String,let route=routes.first(where:{$0.id.uuidString==key}),
              state.grants.contains(where:{$0.id==grant.id && $0.routes?.contains(route.id)==true})
        else{throw Problem("该接口未授权或已撤销")}
        let label=grant.recipient.label
        try change(SpaceLog(source:label,action:"请求外部接口",detail:route.label))
        do{
            try Task.checkCancellation()
            let result=try await route.fetch(args,store:secrets)
            guard state.grants.contains(where:{$0.id==grant.id && $0.routes?.contains(route.id)==true})
            else{throw Problem("访问已撤销，外部结果需核对")}
            let status=result["status"] as? Int ?? 0
            try change(SpaceLog(source:label,action:"接口返回 HTTP \(status)",detail:route.label))
            return result
        }catch{
            try? change(SpaceLog(source:label,action:"外部结果未确认",detail:route.label,attention:true))
            throw error
        }
    }
}

struct ServiceSuggestion:Identifiable{
    let id=UUID()
    let name:String,url:String,method:String,auth:String
    init?(_ value:Object){
        guard let name=value["title"] as? String,let url=value["url"] as? String,let method=value["method"] as? String,let auth=value["auth"] as? String else{return nil}
        self.name=name;self.url=url;self.method=method;self.auth=auth
    }
}
struct ServiceSetup:View {
    var suggestion:ServiceSuggestion?=nil
    @Environment(\.dismiss) var dismiss
    @ObservedObject var space:Space
    @ViewState var name=""
    @ViewState var endpoint=""
    @ViewState var method="GET"
    @ViewState var header="Bearer"
    @ViewState var key=""
    @ViewState var issue=""
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            Text("外部服务").font(.title2.bold())
            ScrollView{
                ForEach(space.routes){route in
                    HStack{Text(route.label).textSelection(.enabled);Spacer()
                        Button("移除",role:.destructive){do{try space.disconnect(route)}catch{issue=error.localizedDescription}}
                    }
                }
            }.frame(maxHeight:110)
            if suggestion != nil {
                Text("这是模型建议的地址。请独立核对服务域名和路径，再决定是否授权。").foregroundStyle(.orange)
            }
            TextField("名称，例如消息查询",text:$name)
            TextField("完整 HTTPS 接口，不带密钥或参数",text:$endpoint)
            HStack{
                Picker("请求",selection:$method){ForEach(["GET","POST","PUT","PATCH","DELETE"],id:\.self){Text($0)}}
                Picker("凭据",selection:$header){Text("Bearer").tag("Bearer");Text("X-API-Key").tag("X-API-Key")}
            }
            if let url=try? WebAddress.validated(endpoint){
                Text("凭据接收方 · "+url.absoluteString).textSelection(.enabled)
            }
            SecureField("访问令牌或 API 密钥",text:$key)
            Text("凭据存入本机钥匙串，仅发往指定接口。请确认这是可信服务。另行授权后，模型或程序可以传入参数并读取响应。移除不会注销服务商处的令牌。").font(.callout)
            if !issue.isEmpty {Text(issue).foregroundStyle(.red)}
            HStack{
                Button("关闭"){dismiss()}
                Spacer()
                Button("保存接口"){
                    do{
                        try space.connect(ServiceRoute(title:name,url:endpoint,method:method,header:header),key:key)
                        key="";endpoint="";name="";issue="已保存。请在「模型访问范围」或程序设置中另行授权。"
                    }catch{issue=error.localizedDescription}
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width:590).textFieldStyle(.roundedBorder)
        .onAppear{if let offer=suggestion{name=offer.name;endpoint=offer.url;method=offer.method;header=offer.auth}}
        .onChange(of:endpoint){_,_ in key=""}
        .onChange(of:header){_,_ in key=""}
        .onChange(of:method){_,_ in key=""}
    }
}
