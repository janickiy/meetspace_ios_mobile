import Foundation
import Security

struct InstallerBundle {
    enum Revision: String {
        case current = "6d324f07f01ec260d61e38aba6d9f3d78be3aa6059556829e924977ea5273ac5"
        case sourcePinsLegacy = "11ec34f7d998448c09dbc3c711ee931eef9cd62d58fa4487a24837881d3efa10"
        case nftLegacy = "5a6eeafd096584987b622396f5046f9027858c86ea4caa65f211e6c9ff04e9bf"
        case sniLegacy = "3e3c96d4405a4ebff2d0c8c57dc1e7eeec0f8fb41a417df49da558e6d6846eaf"
        case nginxLegacy = "316fdb69738220300c3b38a5fc0b0ba091906ebcca1555a04707d86523f9824d"
        case legacy = "144333d90e2dff3de2ab16d9d69a4de2a5895a925edf9d2043ce35a60139143b"
    }

    let revision: Revision
    let files: [String:Data]
    let manifest: [String:Any]

    /// Восстанавливает только проверенный комплект, с которым было создано задание.
    init(for plan: InstallerPlan) throws {
        guard let digest = try object(plan.json)["runnerSha256"] as? String,
              let revision = Revision(rawValue: digest) else { throw InstallerFailure.response }
        try self.init(revision: revision)
        guard try parsePlan(plan.json) == plan else { throw InstallerFailure.response }
    }

    /// Загружает ресурсы установщика, проверяет контрольные суммы и подпись манифеста.
    init(revision: Revision = .current) throws {
        self.revision = revision
        let directory: String? = switch revision {
        case .current: nil
        case .sourcePinsLegacy: "legacy-0.6.26"
        case .nftLegacy: "legacy-0.6.25"
        case .sniLegacy: "legacy-0.6.24"
        case .nginxLegacy: "legacy-0.6.23"
        case .legacy: "legacy-0.6.22"
        }
        files = try [
            "runner.py": resource("runner.py", subdirectory: directory),
            "release.json": resource("release.json", subdirectory: directory),
            "release.sig": resource("release.sig", subdirectory: directory),
            "trust-root.pem": resource("trust-root.pem"),
            "docker.asc": resource("docker.asc")
        ]
        manifest = try object(files["release.json"]!)
        // All recovery bundles use the same publisher key as the current recipe.
        guard sha(files["trust-root.pem"]!) == "9f16201125cd17dc9fb90a7579e78589c76ecbfdb1ee80df3428ee34d6b90dfc",
              sha(files["runner.py"]!) == revision.rawValue,
              manifest["runnerSha256"] as? String == revision.rawValue,
              manifest["dockerKeySha256"] as? String == sha(files["docker.asc"]!),
              manifest["installerVersion"] as? String == "1.0.0", manifest["profile"] as? String == "source-v1" else { throw InstallerFailure.response }
        let pem = String(decoding: files["trust-root.pem"]!, as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("---") }.joined()
        guard let spki = Data(base64Encoded: pem) else { throw InstallerFailure.response }
        // SubjectPublicKeyInfo: SEQUENCE { algorithm SEQUENCE, BIT STRING { 0, PKCS1 RSA } }.
        func tlv(_ bytes: Data, _ offset: inout Int) throws -> Data {
            guard offset + 2 <= bytes.count else { throw InstallerFailure.response }
            offset += 1; var length = Int(bytes[offset]); offset += 1
            if length & 128 != 0 {
                let count = length & 127; guard count > 0, count <= 4, offset + count <= bytes.count else { throw InstallerFailure.response }
                length = 0; for _ in 0..<count { length = length * 256 + Int(bytes[offset]); offset += 1 }
            }
            guard offset + length <= bytes.count else { throw InstallerFailure.response }
            defer { offset += length }; return Data(bytes[offset..<offset+length])
        }
        var offset = 0; let sequence = try tlv(spki, &offset); offset = 0
        _ = try tlv(sequence, &offset); let bits = try tlv(sequence, &offset)
        guard bits.first == 0, let key = SecKeyCreateWithData(Data(bits.dropFirst()) as CFData,
            [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, files["release.json"]! as CFData, files["release.sig"]! as CFData, nil) else { throw InstallerFailure.response }
    }

    /// Проверяет комплектный сценарий диагностики перед запуском с привилегиями на сервере.
    /// - Parameter data: Байты preflight.sh из бандла приложения.
    static func verifiedPreflightScript(_ data: Data) throws -> Data {
        // The read-only probe is pinned separately from the signed application recipe.
        guard sha(data) == "f6b645a57129c3d07981c3fb9d16ae1ca4c706db7b5bf1e87c57b0997e3c879d" else {
            throw InstallerFailure.response
        }
        return data
    }

    /// Собирает исполняемый запрос установщика из проверенного комплекта и параметров команды.
    /// - Parameters:
    ///   - action: Название запрашиваемого действия.
    ///   - request: Поля запроса выбранной команды установщика.
    func payload(_ action: String, _ request: [String:Any]) throws -> Data {
        guard ["plan","apply","status","cancel","resume"].contains(action) else { throw InstallerFailure.response }
        let data = try canonical(["bundle":files.mapValues { $0.base64EncodedString() },"action":action,"request":request])
        let python = "import base64,json\n_d=json.loads(base64.b64decode('\(data.base64EncodedString())'))\n_b={k:base64.b64decode(v) for k,v in _d['bundle'].items()}\n_g={'__name__':'meetspace_bootstrap','BOOTSTRAP_BUNDLE':_b}\nexec(compile(_b['runner.py'],'meetspace-signed-installer','exec'),_g)\n_g['entry'](_d['action'],_d['request'])\n"
        guard python.utf8.count <= 512 * 1024 else { throw InstallerFailure.response }; return Data(python.utf8)
    }
    /// Сверяет план установки с манифестом и проверяет параметры, контрольные суммы и версию выпуска.
    /// - Parameter data: JSON-план, полученный от удалённого установщика.
    func parsePlan(_ data: Data) throws -> InstallerPlan {
        let value = try object(data); var unhashed = value; unhashed.removeValue(forKey: "hash")
        guard let hash = value["hash"] as? String, hash == sha(try canonical(unhashed)),
              value["runnerSha256"] as? String == manifest["runnerSha256"] as? String,
              let optionsValue = value["options"] as? [String:Any],
              let platform = value["platform"] as? [String:Any], let architecture = platform["arch"] as? String, ["amd64","arm64"].contains(architecture),
              let version = value["releaseVersion"] as? String, let commit = value["commit"] as? String,
              commit.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              let expiry = value["expiresAt"] as? Double, let docker = value["docker"] as? [String:Any], let installed = docker["installed"] as? Bool else { throw InstallerFailure.response }
        let options = try JSONDecoder().decode(InstallerOptions.self, from: canonical(optionsValue)).validated()
        var nginxProxyPort: Int?
        var amneziaSNIPort: Int?
        var installNftables: Bool?
        if let ingress = value["ingress"] {
            guard let settings = ingress as? [String: Any] else { throw InstallerFailure.response }
            switch settings["mode"] as? String {
            case "nginx":
                guard revision != .legacy, options.allowSharedNginx == true,
                      Set(settings.keys) == ["mode", "loopbackPort"],
                      let port = settings["loopbackPort"] as? Int, port == 19080,
                      options.admin.httpsPort != port else { throw InstallerFailure.response }
                nginxProxyPort = port
            case "amnezia-sni":
                let supportsNftables = revision == .current || revision == .sourcePinsLegacy || revision == .nftLegacy
                var fields: Set<String> = ["mode", "loopbackPort", "frontendPort", "containerID"]
                if let flag = settings["installNftables"] {
                    guard supportsNftables, let number = flag as? NSNumber,
                          CFGetTypeID(number) == CFBooleanGetTypeID(), number.boolValue else {
                        throw InstallerFailure.response
                    }
                    fields.insert("installNftables")
                    installNftables = true
                }
                guard supportsNftables || revision == .sniLegacy, options.allowAmneziaSNI == true,
                      Set(settings.keys) == fields,
                      let frontend = settings["frontendPort"] as? Int, frontend == 19443,
                      let backend = settings["loopbackPort"] as? Int, backend == 19444,
                      let id = settings["containerID"] as? String, id.utf8.count == 64,
                      id.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                      ![frontend, backend].contains(options.admin.httpsPort) else { throw InstallerFailure.response }
                amneziaSNIPort = frontend
            default:
                throw InstallerFailure.response
            }
        }
        guard let actions = (value["actions"] ?? [String]()) as? [String],
              actions.filter({ $0 == "install-nftables" }).count == (installNftables == true ? 1 : 0) else {
            throw InstallerFailure.response
        }
        var effective = manifest
        if let lock = value["sourceLock"] as? [String:Any] {
            guard value["recipeSha256"] as? String == sha(try canonical(manifest)),
                  lock["repository"] as? String == "janickiy/meet-space", lock["commit"] as? String == commit,
                  lock["version"] as? String == version, lock["sourceUrl"] as? String == "https://codeload.github.com/janickiy/meet-space/tar.gz/\(commit)",
                  let sourceHash = lock["sourceSha256"] as? String, sourceHash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                  let hashes = lock["sourceFiles"] as? [String:String], let original = manifest["sourceFiles"] as? [String:String], Set(hashes.keys) == Set(original.keys),
                  hashes.values.allSatisfy({ $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }),
                  let channel = lock["channel"] as? String, ["default-branch","prebuilt"].contains(channel) else { throw InstallerFailure.response }
            for name in ["version","commit","builtAt","sourceUrl","sourceSha256","sourceFiles"] { effective[name] = lock[name] }
            effective["backendTag"] = channel == "prebuilt" ? (lock["ref"] ?? NSNull()) : NSNull()
            if var dockerfiles = effective["dockerfiles"] as? [String:[String:Any]] {
                for (name, var file) in dockerfiles { guard let path = file["path"] as? String, let digest = hashes[path] else { throw InstallerFailure.response }; file["sha256"] = digest; dockerfiles[name] = file }
                effective["dockerfiles"] = dockerfiles
            }
        }
        guard value["releaseSha256"] as? String == sha(try canonical(effective)), effective["commit"] as? String == commit, effective["version"] as? String == version else { throw InstallerFailure.response }
        if options.imageMode == "images" {
            let repository = manifest["prebuiltRepository"] as? String ?? "janickiy/meet-space"
            guard ["janickiy/meet-space","janickiy/meetspace_docker_built"].contains(repository),
                  let lock = value["imageLock"] as? [String:Any], lock["repository"] as? String == repository,
                  lock["commit"] as? String == commit, lock["version"] as? String == version, lock["platform"] as? String == "linux/\(architecture)",
                  lock["url"] as? String == "https://github.com/\(repository)/releases/download/\(version)/meetspace-\(version)-linux-\(architecture).tar.gz",
                  let size = lock["sizeBytes"] as? Int, (1...2*1024*1024*1024).contains(size),
                  ["sha256","indexSha256"].allSatisfy({ (lock[$0] as? String)?.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }) else { throw InstallerFailure.response }
        } else if value["imageLock"] != nil { throw InstallerFailure.response }
        return InstallerPlan(json: data, hash: hash, commit: commit, version: version, architecture: architecture,
            resourceProfile: value["resourceProfile"] as? String ?? "standard", requiresDocker: !installed || docker["installCompose"] as? Bool == true || docker["installBuildx"] as? Bool == true,
            expiresAt: Date(timeIntervalSince1970: expiry), options: options, existingJobID: value["existingJobId"] as? String,
            existingPlanHash: value["existingPlanHash"] as? String, nginxProxyPort: nginxProxyPort,
            amneziaSNIPort: amneziaSNIPort, installNftables: installNftables)
    }
}
