import Foundation
import Security
import LocalAuthentication

// The address is part of the lookup, so changing a profile cannot redirect a stored key.
struct SecretStore {
    let folder:URL
    private func query(_ id:UUID,_ binding:String)->[String:Any]{
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"local.ordinx.public.v1."+folder.standardizedFileURL.path,
         kSecAttrAccount as String:id.uuidString+" "+binding]
    }
    #if PROBE
    private func fixture(_ id:UUID)->URL {
        folder.deletingLastPathComponent().appendingPathComponent("test-vault-"+id.uuidString)
    }
    #endif
    func save(_ value:String,id:UUID,binding:String)throws{
        #if PROBE
        try encoded(["binding":binding,"token":value]).write(to:fixture(id),options:.withoutOverwriting)
        #else
        var item=query(id,binding)
        item[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String]=Data(value.utf8)
        let code=SecItemAdd(item as CFDictionary,nil)
        guard code==errSecSuccess else{throw Problem("钥匙串保存失败（\(code)）")}
        #endif
    }
    func read(_ id:UUID,binding:String,interactive:Bool=false)throws->String{
        #if PROBE
        if !interactive && FileManager.default.fileExists(atPath:fixture(id).path+".locked"){throw Problem("模拟钥匙串已锁定")}
        let item=try object(Data(contentsOf:fixture(id)))
        guard item["binding"] as? String==binding,let token=item["token"] as? String else{throw Problem("凭据不匹配")}
        return token
        #else
        var item=query(id,binding)
        let context=LAContext()
        context.interactionNotAllowed = !interactive
        item[kSecUseAuthenticationContext as String]=context
        item[kSecReturnData as String]=true
        var result:CFTypeRef?
        let code=SecItemCopyMatching(item as CFDictionary,&result)
        guard code==errSecSuccess,let data=result as? Data,let token=String(data:data,encoding:.utf8) else{
            throw Problem("无法取回此账户凭据（\(code)），请重新配置")
        }
        return token
        #endif
    }
    func remove(_ id:UUID,binding:String)throws{
        #if PROBE
        let url=fixture(id)
        if FileManager.default.fileExists(atPath:url.path){_=try read(id,binding:binding);try FileManager.default.removeItem(at:url)}
        #else
        let code=SecItemDelete(query(id,binding) as CFDictionary)
        guard code==errSecSuccess || code==errSecItemNotFound else{throw Problem("未能移除钥匙串中的凭据（\(code)）")}
        #endif
    }
}

struct ModelProfile:Codable,Identifiable{
    let recipient:Recipient
    let nickname:String
    let streaming:Bool
    let anonymous:Bool
    var id:UUID {recipient.account!}
    var localKey:Bool?=nil
    var configuration:Provider {
        Provider(address:recipient.address,model:recipient.name,streaming:streaming,
                 anonymous:anonymous,account:id,needsKey:!anonymous)
    }
    var title:String{nickname.isEmpty ? recipient.label:nickname+" · "+recipient.label}
}

@MainActor extension Space {
    var modelKeys:ModelKeys{ModelKeys(library:folder)}
    var secrets:SecretStore{SecretStore(folder:folder)}
    var profiles:[ModelProfile]{(state.profiles ?? []).filter{$0.recipient.account != nil}}
    func keep(_ provider:Provider,nickname:String)throws{
        _=try provider.validate()
        let recipient=try Recipient(provider)
        let item=ModelProfile(recipient:recipient,nickname:nickname,streaming:provider.streaming,anonymous:provider.token.isEmpty,localKey:true)
        let existing=profiles.first{$0.id==item.id}
        if let existing,existing.recipient != recipient{throw Problem("请新建账户后保存新的模型")}
        if let existing {
            guard existing.anonymous==item.anonymous,
                  item.anonymous || (existing.localKey==true && (try? modelKeys.read(existing))==provider.token)
            else{throw Problem("密钥已改变，请作为新账户保存")}
        }else if !item.anonymous {try modelKeys.save(provider.token,for:item)}
        do{
            try change{state in
                state.profiles=(state.profiles ?? []).filter{$0.recipient.account != item.id}+[item]
            }
        }catch{
            if existing==nil && !item.anonymous {try? modelKeys.remove(item)}
            throw error
        }
        services[item.id]=provider
    }
    func provider(for recipient:Recipient)throws->Provider {
        guard let id=recipient.account else{throw Problem("旧托付没有账户绑定，请重新指定账户")}
        if let p=services[id],try Recipient(p)==recipient{return p}
        guard let profile=profiles.first(where:{$0.recipient==recipient}) else{
            throw Problem("托付账户未保存或已移除，请在模型配置中选择账户并重新绑定")
        }
        guard profile.anonymous || profile.localKey==true else{
            throw Problem("旧账户需在模型设置中重新填写一次 API 密钥，保存后即可直接切换。")
        }
        let key=profile.anonymous ? "":try modelKeys.read(profile)
        let result=Provider(address:recipient.address,model:recipient.name,key:key,streaming:profile.streaming,anonymous:profile.anonymous,account:id)
        _=try result.validate()
        services[id]=result
        return result
    }
    func forget(_ item:ModelProfile)throws{
        for direct in [false,true] where autonomy.grants.contains(where:{$0.recipient==item.recipient && $0.forDirect==direct}) {
            try setAgentAccess(item.recipient,enabled:false,direct:direct)
        }
        if state.grants.contains(where:{$0.forDirect && $0.recipient==item.recipient}) {
            try authorize(Access(recipient:item.recipient,directOnly:true))
        }
        try authorize(Access(recipient:item.recipient))
        services[item.id]=nil
        if !item.anonymous && item.localKey==true {try modelKeys.remove(item)}
        for grant in projectGrants where grant.scope.recipient==item.recipient {try revokeScoped(grant.id)}
        try change{$0.profiles?.removeAll{$0.recipient.account==item.id}}
        for desk in rooms?.all ?? [] where desk.provider.account==item.id {
            desk.provider=Provider();desk.shares=[]
        }
    }
}

@MainActor extension Desk {
    func selectModel(_ profile:ModelProfile)throws{
        guard !locked,space.profiles.contains(where:{$0.recipient==profile.recipient}) else{
            throw Problem("账户不可用或正在运行")
        }
        if provider.account==profile.id && !provider.needsKey {return}
        let previous=provider
        provider=profile.configuration
        do {try remember()}catch{provider=previous;throw error}
        if previous.account != profile.id {shares=[]}
        if !profile.anonymous && profile.localKey != true {sheet="model"}
    }
    func resolveAccount()throws{
        guard provider.needsKey else{return}
        let identity=try Recipient(provider)
        provider=try space.provider(for:identity)
    }
}
