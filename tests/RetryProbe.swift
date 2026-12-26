import Foundation
import Security
import CFNetwork

@main struct RetryProbe {
    static func transport() {
        for code:URLError.Code in [.timedOut,.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,
                                  .dnsLookupFailed,.notConnectedToInternet,.secureConnectionFailed,.zeroByteResource] {
            precondition(ModelTransportFault.classify(URLError(code)) != nil)
        }
        func nested(_ code:URLError.Code,_ inner:NSError)->NSError {
            NSError(domain:NSURLErrorDomain,code:code.rawValue,userInfo:[NSUnderlyingErrorKey:inner])
        }
        let reset=NSError(domain:NSPOSIXErrorDomain,code:Int(ECONNRESET))
        precondition(ModelTransportFault.classify(nested(.unknown,reset)) == .disconnected)
        for code:URLError.Code in [.cancelled,.badURL,.userAuthenticationRequired,.serverCertificateHasBadDate,
                                  .serverCertificateUntrusted,.serverCertificateHasUnknownRoot,.serverCertificateNotYetValid,
                                  .clientCertificateRejected,.clientCertificateRequired,.appTransportSecurityRequiresSecureConnection] {
            precondition(ModelTransportFault.classify(nested(code,reset)) == nil)
            precondition(ModelTransportFault.classify(nested(.secureConnectionFailed,URLError(code) as NSError)) == nil)
        }
        for status in [errSSLHandshakeFail,errSSLPeerHandshakeFail,errSSLTransportReset,errSSLClosedAbort,
                       errSSLNetworkTimeout,errSSLHostNameMismatch,errSSLCertExpired,errSSLPeerUnknownCA,
                       errSSLPeerProtocolVersion,errSSLNegotiation,errSSLATSViolation] {
            let expected=[errSSLHandshakeFail,errSSLPeerHandshakeFail,errSSLTransportReset,errSSLClosedAbort,errSSLNetworkTimeout].contains(status)
            let cf=NSError(domain:kCFErrorDomainCFNetwork as String,code:-1200,userInfo:[
                "_kCFStreamErrorDomainKey":Int(kCFStreamErrorDomainSSL),"_kCFStreamErrorCodeKey":Int(status)])
            for inner in [cf,NSError(domain:NSOSStatusErrorDomain,code:Int(status))] {
                let result=ModelTransportFault.classify(nested(.secureConnectionFailed,inner))
                precondition((result != nil)==expected,"status \(status)")
            }
        }
    }
    @MainActor static func main()async throws {
        transport()
        let base=CommandLine.arguments[1]
        for (i,origin) in CommandLine.arguments.dropFirst(2).enumerated() {
            var phases=[String]()
            let provider=Provider(address:origin,model:"fixture")
            do {
                _=try await provider.reply([:],automaticRetry:true,onRetry:{status in
                    phases.append(status);throw CancellationError()
                },onText:{_ in preconditionFailure()})
                preconditionFailure("unexpected TLS success")
            }catch {
                if i==2 {
                    precondition(phases.isEmpty && (error as? URLError)?.code == .secureConnectionFailed)
                }else{
                    precondition(phases.count==1 && error is CancellationError)
                    if i==1 {precondition(phases[0].contains("TLS"))}
                }
            }
        }
        let cases=["408","429","500","502","503","504","521","522","523","524","525","529","empty","embedded",
                   "early","early-rate","early-lost","late","tool","late-rate","quota","quota-stream","invalid","401","526","long","background","recover"]
        for name in cases {
            let stream=["early","early-rate","early-lost","late","tool","late-rate","quota-stream","invalid","recover"].contains(name)
            let retry=cases.firstIndex(of:name)! < cases.firstIndex(of:"late")! || name=="recover"
            let provider=Provider(address:base+"/"+name,model:"fixture",streaming:stream)
            var phases=[String](), text=""
            do {
                _=try await provider.reply(["messages":[["role":"tool","content":"already ran"]]],automaticRetry:name != "background",onRetry:{status in
                    phases.append(status)
                    if name != "recover" {throw CancellationError()}
                },onText:{text+=$0})
                precondition(name=="recover" && phases.count==2 && text=="ok")
            }catch {
                precondition(name != "recover" && !error.localizedDescription.contains("PRIVATE"),name)
                precondition(phases.count==(retry ? 1:0),"\(name) \(phases) \(error)")
                if retry {precondition(error is CancellationError && phases[0].contains("15 秒后"),name)}
                if name=="long" {precondition(error.localizedDescription.contains("超过 60"))}
                precondition(text==(["late","late-rate"].contains(name) ? "partial":""),name)
            }
        }
        print("model transport + stream replay boundaries + HTTP retry policy passed")
    }
}
