import SwiftUI

struct ModelForm:View{
    @EnvironmentObject var d:Desk
    @ViewState var value:Provider
    @ViewState var keep=false
    @ViewState var nickname=""
    @ViewState var confirm=false
    @ViewState private var browsing=false
    @ViewState var message=""
    var onClose:(()->Void)?=nil
    private func close(){if let onClose{onClose()}else{d.sheet=""}}
    private func choose(_ profile:ModelProfile){
        nickname=profile.nickname
        keep=true
        message=""
        do{value=try d.space.provider(for:profile.recipient)}
        catch{value=profile.configuration;message=error.localizedDescription}
    }
    private func browse(){
        do{
            _=try value.modelsEndpoint()
            message=""
            browsing=true
        }catch{message=error.localizedDescription}
    }
    private func apply(){
        do{
            guard d.canEditModel else{throw Problem("请先回到这个对话并等待本轮结束")}
            _=try value.validate()
            value.model=value.modelID
            value.key=value.token
            if !value.key.isEmpty {value.anonymous=false}
            if keep {try d.space.keep(value,nickname:nickname)}
            if d.provider.account != value.account {d.shares=[]}
            d.provider=value
            try d.rememberModel()
            close()
        }catch{message=error.localizedDescription}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:18){
            HStack{
                Text("配置模型").font(.title2.bold())
                Spacer()
                Menu("切换账户"){
                    Button("新账户"){value=Provider();nickname="";keep=false;message=""}
                    ForEach(d.space.profiles){profile in
                        Button(profile.title){choose(profile)}
                    }
                }.fixedSize()
            }
            Text("支持 Chat Completions 和工具调用的模型").foregroundStyle(.secondary)
            TextField("服务地址或完整 Chat Completions 地址",text:Binding(get:{value.address},set:{value.setAddress($0);message=""}))
            if let endpoint=try? value.endpoint(){
                VStack(alignment:.leading,spacing:4){
                    Text("实际请求地址").foregroundStyle(.secondary)
                    Text(verbatim:endpoint.absoluteString).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }.font(.caption)
            }
            SecureField("API 密钥",text:$value.key).onChange(of:value.key){_,_ in
                if !value.needsKey {message=""}
            }
            if value.needsKey {
                Text("补填后作为新账户保存，已有账户授权和托付需重新绑定。").font(.caption)
            }else if value.token.isEmpty {
                if (try? value.endpoint())?.host != "127.0.0.1" {
                    Toggle("该服务允许免密访问",isOn:$value.anonymous)
                } else {
                    Text("本机请求将不附带密钥").font(.caption)
                }
            } else {
                Label("已填写密钥",systemImage:"key").font(.caption)
            }
            HStack{
                TextField("选择模型或手动输入名称",text:$value.model)
                Button("拉取模型",action:browse)
                    .help((try? value.modelsEndpoint().absoluteString) ?? "从当前服务获取模型列表")
                    .popover(isPresented:$browsing){
                        ModelChooser(provider:value){id in
                            browsing=false
                            value.model=id
                        }
                    }
            }
            .onChange(of:value.account){_,_ in browsing=false}
            .onChange(of:value.anonymous){_,_ in browsing=false;message=""}
            HStack{
                Toggle("在本机保存账户和密钥",isOn:$keep)
                    .disabled(d.space.profiles.contains{$0.id==value.account})
                if d.space.profiles.contains(where:{$0.id==value.account}){
                    Button("移除账户",role:.destructive){confirm=true}.disabled(d.locked)
                }
            }
            if keep{TextField("账户备注（可选）",text:$nickname)}
            if d.computerEnabled {Text("完全权限已开，新模型也能操作真实 Mac。").foregroundStyle(.orange)}
            Text("更换密钥、模型或接口会创建新身份，不沿用账户授权。智能体完全权限不变。已有托付仍使用原账户。").font(.caption).foregroundStyle(.secondary)
            Toggle("流式显示回复",isOn:$value.streaming)
            Text(d.isDirect ? "小窗直达智能体。仅使用独立对话、已开放的自主空间和已授权能力。" : "发送时，所选模型可按需读取整个项目和历史，执行工作副本内的命令，并调用已授权的连接。切换服务地址将清空密钥。").foregroundStyle(.secondary)
            if d.locked {Text("本轮结束后可以更换模型。") }
            if !message.isEmpty {Text(message).foregroundStyle(.red)}
            HStack{
                Button("取消"){close()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存并使用"){apply()}.disabled(browsing || value.needsKey || value.modelID.isEmpty || d.locked).keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width:515)
        .onAppear{
            if let item=d.space.profiles.first(where:{$0.id==value.account}){
                if value.needsKey {choose(item)}else{nickname=item.nickname;keep=true}
            }
        }
        .confirmationDialog("移除该账户及本机保存的密钥？相关托付会暂停。旧钥匙串条目会保留。",isPresented:$confirm,titleVisibility:.visible){
            Button("移除",role:.destructive){
                do{
                    guard d.canEditModel else{throw Problem("对话已切换或正在运行")}
                    if let profile=d.space.profiles.first(where:{$0.id==value.account}){try d.space.forget(profile)}
                    value=Provider();nickname="";keep=false;try d.rememberModel()
                }catch{message=error.localizedDescription}
            }
        }
    }
}

// Only the popover owns the results. Closing it cancels the lookup and discards the list.
private struct ModelChooser:View {
    @Environment(\.dismiss) private var dismiss
    let provider:Provider
    let select:(String)->Void
    @ViewState private var query=""
    @ViewState private var models=[String]()
    @ViewState private var issue:String?
    @ViewState private var attempt=0
    private var matches:[String] {
        let text=query.trimmingCharacters(in:.whitespacesAndNewlines)
        return text.isEmpty ? models:models.filter{$0.localizedCaseInsensitiveContains(text)}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            HStack{
                Text("选择模型").font(.headline)
                if !models.isEmpty {Text("共 \(models.count) 个").foregroundStyle(.secondary)}
                Spacer()
                Button("关闭"){dismiss()}.keyboardShortcut(.cancelAction)
            }
            if let issue {
                Text(issue).fixedSize(horizontal:false,vertical:true)
                Button("重新拉取"){attempt+=1}
            }else if models.isEmpty {
                HStack{ProgressView().controlSize(.small);Text("正在拉取模型…")}
            }else{
                let visible=matches
                TextField("搜索模型",text:$query).textFieldStyle(.roundedBorder)
                    .onSubmit{if visible.count==1 {select(visible[0])}}
                if visible.isEmpty {
                    Text("没有匹配的模型").foregroundStyle(.secondary)
                }
                List(visible,id:\.self){id in
                    Button{
                        select(id)
                    }label:{
                        HStack{
                            Text(verbatim:id).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            if id==provider.modelID {Image(systemName:"checkmark")}
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(id)
                }.listStyle(.plain).frame(height:240)
                Text("请选用支持 Chat Completions 和工具调用的模型。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width:390)
        .task(id:attempt){
            issue=nil
            do{
                let result=try await provider.fetchModels()
                try Task.checkCancellation()
                models=result
            }catch{
                guard !Task.isCancelled else{return}
                issue=(error as? Problem)?.localizedDescription ?? "无法连接模型服务，请检查地址和网络，或手动输入模型名称。"
            }
        }
    }
}

struct Connections:View{
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var d:Desk
    @ViewState var alias:String
    @ViewState var kind:String
    @ViewState var port:String
    @ViewState var model:String
    @ViewState var message=""
    init(proposal:Object){
        _alias=State(initialValue:proposal["alias"] as? String ?? "")
        _kind=State(initialValue:proposal["kind"] as? String ?? "mcp")
        _port=State(initialValue:proposal["port"].map{String(describing:$0)} ?? "")
        _model=State(initialValue:proposal["model"] as? String ?? "")
    }
    func update(_ op:String,_ args:[String]){
        guard let root=d.root else{return}
        do{d.peers=try Core.call([op,root.path]+args);message=op=="link" ? "已授权，下轮可用":"已撤销后续调用"}
        catch{message=error.localizedDescription}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            Text("本机连接").font(.title2.bold())
            ForEach(d.peers.keys.sorted(),id:\.self){key in
                let item=d.peers[key] as? Object ?? [:]
                HStack{
                    Text(key).bold()
                    Text(verbatim:"\(item["kind"] ?? "") · \(item["port"] ?? "") \(item["model"] ?? "")")
                    Spacer()
                    Button("撤销"){update("unlink",[key])}
                }
            }
            Divider()
            Picker("类型",selection:$kind){Text("MCP 工具").tag("mcp");Text("智能体").tag("agent")}.pickerStyle(.segmented)
            TextField("名称，小写字母、数字、下划线或短横线",text:$alias)
            TextField("127.0.0.1 的端口",text:$port)
            if kind=="agent"{TextField("模型名称",text:$model)}
            Text("此服务可以收到模型选择发送的材料。授权覆盖该端口的全部工具，请核对接收方。").foregroundStyle(.secondary)
            if !message.isEmpty{Text(message)}
            HStack{
                Button("关闭"){dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("授权连接"){update("link",[alias,kind,port]+(kind=="agent" ? [model]:[]))}.disabled(alias.isEmpty || port.isEmpty).buttonStyle(.borderedProminent)
            }
        }.textFieldStyle(.roundedBorder).padding(28).frame(width:470)
    }
}
