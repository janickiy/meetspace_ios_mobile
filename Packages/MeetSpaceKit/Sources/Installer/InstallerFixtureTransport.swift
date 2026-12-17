#if DEBUG
import Foundation

/// Only constructed by explicit UI-test launches. Never selected by normal Debug/Release app use.
public actor InstallerFixtureTransport: InstallerTransport {
    private var job: String?
    private var plan: [String:Any] = [:]
    private let sharedNginx: Bool
    private let amneziaSNI: Bool
    private let missingNft: Bool
    /// Создаёт транспорт с локальной имитацией установки для тестов.
    public init(sharedNginx: Bool = false, amneziaSNI: Bool = false, missingNft: Bool = false) {
        self.sharedNginx = sharedNginx
        self.amneziaSNI = amneziaSNI
        self.missingNft = missingNft
    }
    /// Возвращает фиксированный ключ тестового SSH-хоста.
    /// - Parameter endpoint: Адрес, порт и имя пользователя SSH-сервера.
    public func inspect(_ endpoint: InstallerEndpoint) async throws -> InstallerHostKey {
        try InstallerHostKey(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILPNQ7HnSGlQJ4uTYrYbvyr5w0zOvE6rFNQXUuI8IJZx")
    }
    /// Имитирует проверку сервера и команды установки, сохраняя тестовое состояние задания.
    /// - Parameters:
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - input: Программа и входные данные, передаваемые установщику через SSH.
    public func execute(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey, input: Data) async throws -> Data {
        try Task.checkCancellation()
        let text = String(decoding: input, as: UTF8.self)
        if text.contains("MSPF1") || text.contains("subprocess.run") {
            var fields = ["protocol":"1","complete":"1","kernel":"Linux","distro":"ubuntu","distro_version":"24.04","arch":"x86_64","cpu":"4","ram_kib":"8388608","disk_kib":"52428800","sudo":"root","docker":"missing","docker_access":"unknown","compose":"missing","existing_paths":"no","ports_known":"yes","udp_relay_busy":"0","dns_domain":"203.0.113.10","firewall":"unknown"]
            if amneziaSNI {
                fields["docker"] = "29.0.0"
                fields["docker_access"] = "yes"
            }
            var result = fields.map { "MSPF1\t\($0.key)\t\($0.value)" }
            result.append("MSPF1\tnginx_shared\t\(sharedNginx ? "yes" : "no")")
            let sni = amneziaSNI ? (missingNft ? "missing_nft" : "yes") : "no"
            result.append("MSPF1\tamnezia_sni\t\(sni)")
            result += [80,443,3478,5349,50010,19080,19443,19444].map { port in
                let busy = (sharedNginx && (port == 80 || port == 443)) || (amneziaSNI && port == 443)
                return "MSPF1\ttcp_\(port)\t\(busy ? "busy" : "free")"
            }
            result += [3478,50010].map { "MSPF1\tudp_\($0)\tfree" }
            return Data((result.joined(separator: "\n") + "\n").utf8)
        }
        guard let range = text.range(of: "_d=json.loads(base64.b64decode('"),
              let end = text[range.upperBound...].firstIndex(of: "'"), let data = Data(base64Encoded: String(text[range.upperBound..<end])) else { throw InstallerFailure.response }
        guard data.count <= 512 * 1024, let payload = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw InstallerFailure.response }
        guard let action = payload["action"] as? String, let request = payload["request"] as? [String:Any] else { throw InstallerFailure.response }
        let result: [String:Any]
        if action == "plan" {
            let manifest = try InstallerBundle().manifest
            plan = ["options":request["options"]!,"runnerSha256":manifest["runnerSha256"]!,"releaseSha256":try sha(canonical(manifest)),"commit":manifest["commit"]!,"releaseVersion":manifest["version"]!,"platform":["arch":"amd64"],"docker":["installed":false],"expiresAt":Int(Date().addingTimeInterval(900).timeIntervalSince1970),"resourceProfile":"standard"]
            if amneziaSNI {
                guard let options = request["options"] as? [String: Any], options["allowAmneziaSNI"] as? Bool == true else {
                    return try canonical(["protocol":"MSI1","ok":false,"errorCode":"PORT_OCCUPIED"])
                }
                plan["docker"] = ["installed": true, "installCompose": true]
                var ingress: [String: Any] = ["mode": "amnezia-sni", "frontendPort": 19443, "loopbackPort": 19444,
                                              "containerID": String(repeating: "a", count: 64)]
                if missingNft {
                    ingress["installNftables"] = true
                    plan["actions"] = ["install-nftables", "install-compose", "share-tcp-443-amnezia-sni"]
                }
                plan["ingress"] = ingress
            } else if sharedNginx {
                guard let options = request["options"] as? [String: Any], options["allowSharedNginx"] as? Bool == true else {
                    return try canonical(["protocol":"MSI1","ok":false,"errorCode":"PORT_OCCUPIED"])
                }
                plan["ingress"] = ["mode": "nginx", "loopbackPort": 19080]
            }
            plan["hash"] = try sha(canonical(plan)); result = plan
        } else {
            if action == "apply" {
                if amneziaSNI {
                    guard request["acceptAmneziaSNI"] as? Bool == true else {
                        return try canonical(["protocol":"MSI1","ok":false,"errorCode":"AMNEZIA_SNI_CONSENT_REQUIRED"])
                    }
                } else if request["acceptAmneziaSNI"] != nil {
                    throw InstallerFailure.response
                }
                job = request["jobId"] as? String
                plan = request["plan"] as? [String:Any] ?? [:]
            }
            guard let job else { return try canonical(["protocol":"MSI1","ok":false,"errorCode":"STATE_UNAVAILABLE"]) }
            let state = action == "cancel" ? "cancelled" : action == "status" ? "completed" : "running"
            result = ["jobId":job,"planHash":plan["hash"]!,"commit":plan["commit"]!,"domain":(plan["options"] as! [String:Any])["domain"]!,"state":state,"phase":state == "completed" ? "readiness" : "docker","completedPhases":state == "completed" ? installerPhases : [],"events":[]]
        }
        return try canonical(["protocol":"MSI1","ok":true,"result":result])
    }
}
#endif
