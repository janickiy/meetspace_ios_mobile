import Foundation
import Crypto
import Security

public actor InstallerRepository {
    private let transport: any InstallerTransport
    private let defaults: UserDefaults
    private let storageKey = "meetspace.installer.public-ticket.v1"
    private let pinsKey = "meetspace.installer.host-pins.v1"
    /// Создаёт клиент установки с SSH-транспортом и хранилищем доверия и заданий.
    /// - Parameters:
    ///   - transport: Транспорт для проверки SSH-ключа и выполнения программы на сервере.
    ///   - defaults: Хранилище локальных настроек устройства.
    public init(transport: any InstallerTransport = NativeInstallerTransport(), defaults: UserDefaults = .standard) {
        self.transport = transport; self.defaults = defaults
    }
    /// Получает ключ SSH-сервера и проверяет его по ранее сохранённому ключу.
    /// - Parameter endpoint: Адрес, порт и имя пользователя SSH-сервера.
    public func inspect(_ endpoint: InstallerEndpoint) async throws -> (InstallerHostKey, Bool) {
        let actual = try await transport.inspect(endpoint)
        let saved = defaults.dictionary(forKey: pinsKey)?[endpoint.pinID] as? String
        return (actual, saved != nil && saved != actual.openSSH)
    }
    /// Запоминает подтверждённый ключ SSH для указанного хоста и порта.
    /// - Parameters:
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    public func trust(_ key: InstallerHostKey, endpoint: InstallerEndpoint) {
        var pins = defaults.dictionary(forKey: pinsKey) ?? [:]; pins[endpoint.pinID] = key.openSSH; defaults.set(pins, forKey: pinsKey)
    }
    /// Удаляет сохранённое доверие к SSH-серверу.
    /// - Parameter endpoint: Адрес, порт и имя пользователя SSH-сервера.
    public func forgetTrust(_ endpoint: InstallerEndpoint) {
        var pins = defaults.dictionary(forKey: pinsKey) ?? [:]; pins.removeValue(forKey: endpoint.pinID); defaults.set(pins, forKey: pinsKey)
    }
    /// Восстанавливает сохранённое задание и проверяет целостность его плана.
    public func pending() throws -> InstallerTicket? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        guard data.count <= 300 * 1024 else { throw InstallerFailure.response }
        let value = try JSONDecoder().decode(InstallerTicket.self, from: data)
        _ = try InstallerBundle(for: value.plan)
        guard UUID(uuidString: value.jobID) != nil else { throw InstallerFailure.response }
        return value
    }
    /// Сохраняет данные задания для восстановления наблюдения за установкой.
    /// - Parameter ticket: Сохранённые данные подключения, плана и идентификатора задания.
    public func remember(_ ticket: InstallerTicket) throws { defaults.set(try JSONEncoder().encode(ticket), forKey: storageKey) }
    /// Удаляет локальные данные последнего задания установки.
    public func forget() { defaults.removeObject(forKey: storageKey) }
    /// Передаёт программу SSH-транспорту после сверки ключа сервера.
    /// - Parameters:
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - input: Программа и входные данные, передаваемые установщику через SSH.
    private func execute(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey, input: Data) async throws -> Data {
        guard defaults.dictionary(forKey: pinsKey)?[endpoint.pinID] as? String == key.openSSH else { throw InstallerFailure.hostChanged }
        return try await transport.execute(endpoint, credentials: credentials, key: key, input: input)
    }
    /// Выполняет предварительные проверки сервера и разбирает полученные результаты.
    /// - Parameters:
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - domain: Доменное имя развёртываемого сервера MeetSpace.
    public func preflight(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey, domain: String) async throws -> [String:String] {
        let script = try InstallerBundle.verifiedPreflightScript(resource("preflight.sh"))
        let args = try canonical(["domain":domain,"host":endpoint.host])
        let input = Data("import base64,json,subprocess\na=json.loads(base64.b64decode('\(args.base64EncodedString())'))\nr=subprocess.run(['sh','-s','--',a['domain'],a['host']],input=base64.b64decode('\(script.base64EncodedString())'),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=90)\n__import__('sys').stdout.write(r.stdout.decode())\n".utf8)
        let output = try await execute(endpoint, credentials: credentials, key: key, input: input)
        return try Self.parsePreflight(output)
    }

    static func parsePreflight(_ output: Data) throws -> [String:String] {
        guard output.count <= 65_536, let text = String(data: output, encoding: .utf8) else { throw InstallerFailure.response }
        var values: [String:String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, fields[0] == "MSPF1", values[String(fields[1])] == nil,
                  fields[2].utf8.count <= 512,
                  !fields[2].unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw InstallerFailure.response
            }
            values[String(fields[1])] = String(fields[2])
        }
        guard values["complete"] == "1", values["protocol"] == "1" else { throw InstallerFailure.response }
        // Earlier MSPF1 probes did not report either field. Never trust a partial pair.
        if values["nginx_shared"] != nil || values["tcp_19080"] != nil {
            guard let shared = values["nginx_shared"], ["yes", "no"].contains(shared),
                  let loopback = values["tcp_19080"], ["busy", "free"].contains(loopback) else {
                throw InstallerFailure.response
            }
        }
        // A probe that predates SNI can omit the entire group, never one of its fields.
        if values["amnezia_sni"] != nil || values["tcp_19443"] != nil || values["tcp_19444"] != nil {
            guard let sni = values["amnezia_sni"],
                  ["yes", "no", "missing_nft", "docker_inactive", "firewall", "unavailable"].contains(sni),
                  let frontend = values["tcp_19443"], ["busy", "free"].contains(frontend),
                  let loopback = values["tcp_19444"], ["busy", "free"].contains(loopback),
                  sni == "no" || values["nginx_shared"] != "yes" else {
                throw InstallerFailure.response
            }
        }
        return values
    }
    /// Запрашивает план установки и проверяет его соответствие выбранным параметрам.
    /// - Parameters:
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - options: Выбранные параметры развёртывания сервера.
    public func plan(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey, options: InstallerOptions) async throws -> InstallerPlan {
        var requested = try options.validated()
        requested.allowSharedNginx = true
        requested.allowAmneziaSNI = true
        return try await requestPlan(endpoint, credentials: credentials, key: key, options: requested, bundle: InstallerBundle())
    }

    /// Проверяет прежнее задание тем же подписанным установщиком. Новый план всегда создаёт текущая версия.
    public func recoverPlan(_ ticket: InstallerTicket, credentials: InstallerCredentials) async throws -> InstallerPlan {
        let bundle = try InstallerBundle(for: ticket.plan)
        let result = try await requestPlan(ticket.endpoint, credentials: credentials, key: ticket.key,
                                           options: ticket.plan.options, bundle: bundle)
        if bundle.revision != .current && result.existingJobID == nil {
            return try await plan(ticket.endpoint, credentials: credentials, key: ticket.key, options: ticket.plan.options)
        }
        return result
    }

    private func requestPlan(_ endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey,
                             options requested: InstallerOptions, bundle: InstallerBundle) async throws -> InstallerPlan {
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(requested))
        let result = try await request("plan", endpoint: endpoint, credentials: credentials, key: key, body: ["options":body], bundle: bundle)
        let plan = try bundle.parsePlan(canonical(result))
        guard plan.options == requested else { throw InstallerFailure.response }
        return plan
    }
    /// Запускает подтверждённый план и сохраняет данные для восстановления задания.
    /// - Parameters:
    ///   - ticket: Сохранённые данные подключения, плана и идентификатора задания.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - docker: Подтверждение установки компонентов Docker при необходимости.
    ///   - acme: Согласие с условиями выдачи сертификата ACME.
    ///   - adminPassword: Пароль для создаваемой учётной записи администратора.
    ///   - smtpPassword: Пароль SMTP-сервера, если настроена отправка почты.
    ///   - confirmAmneziaSNI: Явное согласие на совместное использование порта 443 с Amnezia в подтверждении плана.
    public func apply(_ ticket: InstallerTicket, credentials: InstallerCredentials, docker: Bool, acme: Bool,
                      adminPassword: String, smtpPassword: String?, confirmAmneziaSNI: Bool = false) async throws -> InstallerStatus {
        guard ticket.plan.expiresAt > Date() else { throw InstallerFailure.expired }
        let bundle = try InstallerBundle(for: ticket.plan)
        guard acme, !ticket.plan.requiresDocker || docker, InstallerOptions.validAdminPassword(adminPassword) else { throw InstallerFailure.invalid("Подтвердите план и проверьте пароль администратора.") }
        var body: [String:Any] = ["plan":try JSONSerialization.jsonObject(with: ticket.plan.json),"jobId":ticket.jobID,"confirmedPlanHash":ticket.plan.hash,"confirmDockerInstall":docker,"acceptAcmeTerms":acme,"adminPassword":adminPassword]
        if ticket.plan.amneziaSNIPort != nil {
            guard confirmAmneziaSNI else {
                throw InstallerFailure.invalid(installerErrorMessage("AMNEZIA_SNI_CONSENT_REQUIRED"))
            }
            body["acceptAmneziaSNI"] = true
        }
        if ticket.plan.options.smtp != nil {
            guard let password = smtpPassword, !password.isEmpty, password.utf8.count <= 4096, !password.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else { throw InstallerFailure.invalid("Введите пароль SMTP.") }
            body["smtpPassword"] = password
        }
        // Persist only the public ticket BEFORE the mutation, so lost responses remain recoverable.
        try remember(ticket)
        return try parseStatus(await request("apply", endpoint: ticket.endpoint, credentials: credentials, key: ticket.key, body: body, bundle: bundle), ticket: ticket)
    }
    /// Запрашивает статус, отмену или продолжение сохранённого задания установки.
    /// - Parameters:
    ///   - action: Команда status, cancel или resume для текущего задания.
    ///   - ticket: Сохранённые данные подключения, плана и идентификатора задания.
    ///   - credentials: Данные доступа к SSH-серверу.
    public func control(_ action: String, ticket: InstallerTicket, credentials: InstallerCredentials) async throws -> InstallerStatus {
        guard ["status","cancel","resume"].contains(action) else { throw InstallerFailure.response }
        var body: [String:Any] = ["jobId":ticket.jobID,"planHash":ticket.planHash]
        if action == "resume" { body["confirmedPlanHash"] = ticket.planHash }
        return try parseStatus(await request(action, endpoint: ticket.endpoint, credentials: credentials, key: ticket.key,
                                             body: body, bundle: InstallerBundle(for: ticket.plan)), ticket: ticket)
    }
    /// Упаковывает команду установщика, исполняет её и проверяет ответ протокола MSI1.
    /// - Parameters:
    ///   - action: Название запрашиваемого действия.
    ///   - endpoint: Адрес, порт и имя пользователя SSH-сервера.
    ///   - credentials: Данные доступа к SSH-серверу.
    ///   - key: Публичный ключ SSH-сервера, которому доверяет пользователь.
    ///   - body: Словарь полей для команды протокола MSI1.
    ///   - bundle: Проверенная версия программы, соответствующая плану.
    private func request(_ action: String, endpoint: InstallerEndpoint, credentials: InstallerCredentials, key: InstallerHostKey,
                         body: [String:Any], bundle: InstallerBundle) async throws -> [String:Any] {
        let payload = try bundle.payload(action, body)
        let output = try await execute(endpoint, credentials: credentials, key: key, input: payload)
        let value = try object(output)
        guard value["protocol"] as? String == "MSI1", let ok = value["ok"] as? Bool else { throw InstallerFailure.response }
        if !ok {
            let code = value["errorCode"] as? String ?? "INVALID_RESPONSE"
            guard isInstallerErrorCode(code) else { throw InstallerFailure.response }
            throw InstallerFailure.invalid(installerErrorMessage(code))
        }
        guard let result = value["result"] as? [String:Any] else { throw InstallerFailure.response }
        return result
    }
}
/// Поясняет ошибку MSI1 при получении плана, запуске или наблюдении за установкой.
/// - Parameter code: Код ошибки установщика без произвольного вывода удалённого сервера.
public func installerErrorMessage(_ code: String) -> String {
    guard isInstallerErrorCode(code) else { return InstallerFailure.response.localizedDescription }
    return switch code {
    case "INVALID_ADMIN", "ADMIN_OPTIONS_INVALID", "ADMIN_PASSWORD_REQUIRED", "ADMIN_PASSWORD_INVALID":
        "Проверьте логин, HTTPS-порт и пароль администратора. Пароль должен содержать от 8 до 128 символов и вводится только при запуске установки."
    case "ADMIN_CONFIG_INVALID":
        "Не удалось проверить сохранённые данные создания администратора на сервере. Проверьте закрытый файл начальной настройки перед продолжением установки."
    case "ADMIN_ACCOUNT_MISMATCH":
        "На сервере уже есть другой администратор. Его учётная запись и пароль не изменены; проверьте существующий доступ к админке."
    case "ADMIN_BOOTSTRAP_FAILED", "ADMIN_BOOTSTRAP_INVALID":
        "Не удалось завершить создание администратора. Сохранённые данные не перезаписываются; подключитесь снова и продолжите установку."
    case "ADMIN_HTTPS_READINESS", "ADMIN_READINESS":
        "Административная панель не прошла проверку HTTPS или изоляции. Проверьте её порт и настройки сервера, затем продолжите установку."
    case "PREBUILT_INCOMPATIBLE":
        "Этот пакет образов не поддерживает текущую админку и LDAP. Обновите приложение для iOS и повторите получение плана или выберите режим «Сборка на сервере»."
    case "INVALID_SMTP", "SMTP_OPTIONS_INVALID", "SMTP_PASSWORD_REQUIRED", "SMTP_PASSWORD_INVALID":
        "Проверьте адрес, порт, отправителя и учётные данные SMTP. Пароль вводится только при запуске установки."
    case "SMTP_CONFIG_INVALID":
        "Не удалось проверить сохранённые настройки почты на сервере. Проверьте закрытый файл SMTP перед продолжением установки."
    case "SMTP_CONNECTION_FAILED", "SMTP_AUTH_FAILED", "SMTP_TLS_FAILED":
        "Не удалось подключиться к почтовому серверу. Проверьте SMTP, пароль и защищённое соединение TLS."
    case "INVALID_REQUEST":
        "Сервер не смог обработать запрос установщика. Обновите приложение для iOS и повторите получение плана; если ошибка сохраняется, сообщите код INVALID_REQUEST."
    case "DISK_SPACE":
        "Недостаточно места: для компактной установки нужно минимум 18 ГиБ свободного диска (около 20 ГБ); рекомендуется 30 ГиБ. Освободите место или увеличьте диск VPS."
    case "DNS_FAILED", "DNS_MISMATCH", "PUBLIC_DOMAIN_REQUIRED":
        "Проверьте DNS: домен должен указывать только на публичный IPv4 этого VPS, без CDN и AAAA-записи."
    case "PORT_OCCUPIED":
        "Необходимый порт занят. Проверьте службы и порты на сервере."
    case "AMNEZIA_SNI_CONSENT_REQUIRED":
        "Подтвердите совместное использование порта 443 с Amnezia."
    case "AMNEZIA_CHANGED":
        "Контейнер Amnezia или его порт изменился. Получите и проверьте новый план установки."
    case "SNI_UNAVAILABLE":
        "Не удалось настроить общий порт 443. Проверьте, что публичный IPv4 назначен серверу и доступны Docker, systemd и nftables."
    case "SNI_NFT_INSTALL_FAILED":
        "Не удалось установить пакет nftables. Проверьте работу APT и доступ к репозиториям Ubuntu на VPS, затем повторите попытку."
    case "SNI_NFT_UNAVAILABLE":
        "Не удалось проверить правила nftables. Проверьте права на чтение правил и поддержку nftables в ядре VPS."
    case "SNI_FIREWALL":
        "Межсетевой экран VPS может заблокировать доступ к VPN после перенаправления TCP 443. Нужна ручная проверка правил INPUT. Установщик не меняет политику межсетевого экрана."
    case "SNI_CONFLICT":
        "Совместному использованию порта 443 мешает другая служба или сетевое правило. Проверьте правила перенаправления и порты 19443 и 19444."
    case "SNI_PROXY_FAILED":
        "Служба маршрутизации Nginx stream не запустилась или не прошла проверку. Проверьте состояние службы meetspace-sni."
    case "SNI_ROLLBACK_FAILED":
        "Не удалось автоматически восстановить настройки порта 443. Перед повторной установкой вручную проверьте службу meetspace-sni и таблицу nftables ip meetspace_sni."
    case "NGINX_DOMAIN_OCCUPIED":
        "Для выбранного домена уже есть конфигурация Nginx. Проверьте её или укажите свободное имя."
    case "NGINX_SHARED_UNAVAILABLE", "NGINX_RELOAD_FAILED":
        "Не удалось применить конфигурацию сайта в действующем Nginx. Проверьте состояние службы и конфигурацию."
    case "NGINX_ACME_ROUTE":
        "Nginx не отдаёт файл проверки Let's Encrypt по HTTP для выбранного домена. Проверьте конфигурацию сайта и доступность TCP 80."
    case "EXISTING_INSTALLATION":
        "Обнаружена другая установка или данные. Автоматическая перезапись запрещена."
    case "RESOURCES_INSUFFICIENT":
        "Для установки нужны минимум 2 CPU и VPS с 4 ГБ RAM (от 3 ГиБ доступно системе). Для параллельных встреч и записи рекомендуются 4 CPU и 8 ГБ RAM; доступная нагрузка зависит от участников и качества видео."
    case "BUILDX_REQUIRED":
        "Не удалось подготовить Docker Buildx для сборки образов. Проверьте доступ VPS к официальному репозиторию Docker, затем подключитесь снова и продолжите установку."
    case "UNSUPPORTED_PLATFORM", "SYSTEMD_REQUIRED":
        "Поддерживаются Ubuntu 22.04 и 24.04 LTS с systemd, amd64 или arm64."
    case "PLAN_EXPIRED", "PLAN_CHANGED", "PLAN_INVALID":
        "План устарел или изменился. Получите и проверьте новый план."
    case "STATE_UNAVAILABLE":
        "Сервер не нашёл сохранённое задание. Запуск мог не состояться; повтор разрешён только вручную с тем же номером."
    case "SERVICE_UNHEALTHY":
        "Один или несколько сервисов не прошли проверку работоспособности. Проверьте журнал установки и устраните причину ошибки. Данные не удаляются автоматически."
    case "RELEASE_INVALID", "RELEASE_SIGNATURE", "RELEASE_CHECKSUM":
        "Подпись или контрольная сумма установщика не совпала. Запуск заблокирован."
    case "SOURCE_LOOKUP_FAILED", "SOURCE_RATE_LIMIT":
        "Не удалось получить актуальную версию из GitHub. Проверьте доступ сервера к GitHub и повторите получение плана."
    case "SOURCE_INVALID":
        "GitHub вернул некорректные данные исходного кода. Повторите получение плана; если ошибка сохраняется, сообщите код SOURCE_INVALID."
    case "INVALID_IMAGE_MODE":
        "Выберите готовые образы или сборку на сервере. Последний выпуск готовых образов выбирается автоматически."
    case "PREBUILT_UNAVAILABLE":
        "Готовый пакет для архитектуры VPS сейчас недоступен. Повторите получение плана позже или выберите режим «Сборка на сервере»."
    case "PREBUILT_INVALID", "PREBUILT_SECURITY":
        "Пакет готовых образов не прошёл проверку происхождения, архитектуры или безопасности. Установка остановлена; повторите получение плана."
    case "PREBUILT_SERVICE_UNAVAILABLE":
        "Сервис GitHub временно недоступен. Повторите попытку позже."
    case "PREBUILT_DOWNLOAD_FAILED":
        "Не удалось получить пакет готовых образов из GitHub. Проверьте доступ VPS к GitHub и повторите попытку."
    case "IMAGE_LOAD_FAILED":
        "Docker не смог загрузить проверенные образы. Проверьте свободное место и состояние Docker, затем продолжите установку."
    case "SOURCE_INCOMPATIBLE", "UNPINNED_BASE_IMAGE":
        "Новая версия бэкенда несовместима с этим установщиком. Обновите приложение для iOS; старая версия автоматически не устанавливается."
    case "ACME_FAILED", "HTTPS_READINESS":
        "Не удалось подтвердить HTTPS. Проверьте DNS и доступность портов 80/443, затем подключитесь и продолжите установку."
    default:
        "Установка требует внимания (\(code)). Подключитесь снова и проверьте состояние. Данные автоматически не удаляются."
    }
}

private func isInstallerErrorCode(_ code: String) -> Bool {
    (1...64).contains(code.utf8.count) && code.utf8.allSatisfy { (65...90).contains($0) || $0 == 95 }
}

func resource(_ name: String, subdirectory: String? = nil) throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: subdirectory) else { throw InstallerFailure.response }
    let data = try Data(contentsOf: url); guard data.count <= 256 * 1024 else { throw InstallerFailure.response }; return data
}
func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func object(_ data: Data) throws -> [String:Any] {
    guard data.count <= 256 * 1024, let value = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { throw InstallerFailure.response }; return value
}
/// Encodes compact ASCII JSON for the signed Python installer protocol.
/// - Parameter value: A JSON value from an installer request, response, or manifest.
func canonical(_ value: Any) throws -> Data {
    func encode(_ value: Any) throws -> String {
        if let object = value as? [String: Any] {
            // Python compares Unicode code points. UTF-8 byte order preserves that ordering.
            let entries = object.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            let fields = try entries.map { key, value in
                try encode(key) + ":" + encode(value)
            }
            return "{" + fields.joined(separator: ",") + "}"
        }
        if let array = value as? [Any] {
            return "[" + (try array.map(encode).joined(separator: ",")) + "]"
        }
        let raw = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .fragmentsAllowed])
        let text = String(decoding: raw, as: UTF8.self)
        guard raw.contains(where: { $0 >= 127 }) else { return text }
        return text.utf16.map { $0 >= 127 ? String(format: "\\u%04x", $0) : String(UnicodeScalar($0)!) }.joined()
    }
    return Data(try encode(value).utf8)
}
func parseStatus(_ value: [String:Any], ticket: InstallerTicket) throws -> InstallerStatus {
    let states = ["running","cancel_requested","cancelled","needs_recovery","failed","completed"]
    guard value["jobId"] as? String == ticket.jobID, value["planHash"] as? String == ticket.planHash,
          value["commit"] as? String == ticket.plan.commit, value["domain"] as? String == ticket.plan.options.domain,
          let state = value["state"] as? String, states.contains(state), let phase = value["phase"] as? String,
          phase.range(of: "^[a-z:-]{1,64}$", options: .regularExpression) != nil,
          let completed = value["completedPhases"] as? [String], Set(completed).count == completed.count,
          completed.allSatisfy(installerPhases.contains), state != "completed" || completed == installerPhases,
          let events = value["events"] as? [[String:Any]], events.count <= 64 else { throw InstallerFailure.response }
    let code = value["errorCode"] as? String
    if let code, !isInstallerErrorCode(code) { throw InstallerFailure.response }
    let lines = try events.map { item -> String in
        guard let phase = item["phase"] as? String, phase.range(of: "^[a-z:-]{1,64}$", options: .regularExpression) != nil,
              let state = item["state"] as? String, states.contains(state), let sequence = item["sequence"] as? Int else { throw InstallerFailure.response }
        return "\(sequence). \(phase) · \(state)"
    }
    return InstallerStatus(state: state, phase: phase, completed: completed, events: lines, errorCode: code)
}
