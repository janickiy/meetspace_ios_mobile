import Foundation
import Network

struct InstallerDiagnosticRow: Identifiable {
    enum Status: Equatable { case pass, warning, blocked, unknown }

    let id: String
    let title: String
    let detail: String
    let status: Status
}

/// Представляет результаты предварительной проверки VPS. План установки повторно проверяет сервер.
struct InstallerDiagnostics {
    let rows: [InstallerDiagnosticRow]
    var hasBlockers: Bool { rows.contains { $0.status == .blocked } }

    /// Готовит строки для экрана диагностики на основе данных VPS.
    /// - Parameters:
    ///   - facts: Результат предварительной проверки по SSH.
    ///   - publicIPv4: Известный публичный IPv4 VPS, полученный независимо от DNS домена MeetSpace.
    ///   - domain: Домен будущего сервера MeetSpace.
    init(facts: [String: String], publicIPv4: String, domain: String) {
        let report = PreflightFacts(values: facts, domain: domain)
        rows = [
            report.system,
            report.architecture,
            report.cpu,
            report.memory,
            report.disk,
            report.permissions,
            report.docker,
            report.dockerAccess,
            report.compose,
            report.existingInstallation
        ] + report.ports + [
            report.relayPorts,
            report.dns(publicIPv4: publicIPv4),
            report.row("tls", "TLS домена с iOS", "HTTPS/TLS пока не подтверждён. Для нового сервера это ожидаемый пункт будущего плана.", .warning),
            report.firewall
        ]
    }
}

private struct PreflightFacts {
    typealias Row = InstallerDiagnosticRow

    let values: [String: String]
    let domain: String
    private let kiBPerGiB = 1_048_576

    /// Возвращает полученное значение, если проверка смогла его определить.
    /// - Parameter name: Ключ из результата диагностики VPS.
    private subscript(_ name: String) -> String? {
        guard let value = values[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != "unknown" else { return nil }
        return value
    }

    /// Создаёт строку с постоянным идентификатором и пояснением для её статуса.
    /// - Parameters:
    ///   - id: Идентификатор проверки.
    ///   - title: Название проверки.
    ///   - detail: Полученное значение или пояснение. При отсутствии проверка помечается как неизвестная.
    ///   - status: Статус полученного результата.
    func row(_ id: String, _ title: String, _ detail: String? = nil, _ status: Row.Status = .pass) -> Row {
        Row(id: id, title: title, detail: detail ?? "Не удалось определить.", status: detail == nil ? .unknown : status)
    }

    var system: Row {
        let id = "distro"
        let title = "Операционная система"
        guard let distro = self[id] else { return row(id, title) }
        let name = distro == "ubuntu" ? "Ubuntu" : distro
        guard let version = self["distro_version"] else { return row(id, title, name, .unknown) }
        guard let kernel = self["kernel"] else { return row(id, title, "\(name) \(version)", .unknown) }
        if kernel == "Linux", distro == "ubuntu", ["22.04", "24.04"].contains(version) {
            return row(id, title, "Ubuntu \(version) LTS, Linux. Поддерживается установщиком; окончательная готовность определяется при получении плана.")
        }
        let requirement = "Автоматическая установка поддерживает Ubuntu 22.04 и 24.04 LTS."
        if kernel == "Linux", distro == "debian", let major = version.split(separator: ".").first, major == "12" || major == "13" {
            return row(id, title, "\(distro) \(version), Linux. Подходит только для предварительной SSH-проверки. \(requirement)", .blocked)
        }
        return row(id, title, "Платформа \(distro) \(version) (\(kernel)) вне предварительной матрицы Ubuntu 22.04/24.04 и Debian 12/13. \(requirement)", .blocked)
    }

    var architecture: Row {
        let id = "arch"
        let title = "Архитектура"
        guard let arch = self[id] else { return row(id, title) }
        let supported = ["x86_64", "amd64", "aarch64", "arm64"].contains(arch)
        return row(id, title, "\(arch). Установщик поддерживает amd64 и arm64; окончательная совместимость проверяется в плане.", supported ? .pass : .blocked)
    }

    var cpu: Row {
        guard let count = self["cpu"].flatMap(Int.init), count > 0 else {
            return row("cpu", "CPU", "Не удалось определить число CPU.", .unknown)
        }
        return row("cpu", "CPU", "\(count) логических CPU. Минимум установщика: 2. Для параллельных встреч и записи рекомендуется от 4 CPU; это не гарантия вместимости медианагрузки.", count < 2 ? .blocked : .pass)
    }

    var memory: Row {
        resource("ram_kib", "Оперативная память", minimumGiB: 3, low: .blocked,
                 guidance: "Минимум установщика: VPS с 4 ГБ RAM (от 3 ГиБ доступно системе). Для параллельных встреч и записи рекомендуется 8 ГБ RAM; нагрузка зависит от участников и качества видео.")
    }

    var disk: Row {
        // Предварительная проверка замеряет /, а план проверяет диск по пути /opt/meetspace.
        resource("disk_kib", "Свободное место в /", minimumGiB: 18, low: .warning,
                 guidance: "Минимум для новой установки: 18 ГиБ свободно (около 20 ГБ). Рекомендуется 30 ГиБ и дополнительное место для записей.")
    }

    private func resource(_ id: String, _ title: String, minimumGiB: Int, low: Row.Status, guidance: String) -> Row {
        guard let kiB = self[id].flatMap(Int.init), kiB >= 0, kiB > 0 || id == "disk_kib" else {
            return row(id, title, "Ресурс не удалось определить.", .unknown)
        }
        let size = (Double(kiB) / Double(kiBPerGiB)).formatted(.number.precision(.fractionLength(0...1)))
        return row(id, title, "\(size) ГиБ. \(guidance) Окончательная готовность определяется при получении плана.",
                   kiB < minimumGiB * kiBPerGiB ? low : .pass)
    }

    var permissions: Row {
        let id = "sudo"
        let title = "Права пользователя"
        let prefix = self["uid"].map { "UID \($0): " } ?? ""
        switch self[id] {
        case "root": return row(id, title, prefix + "root-доступ. Будущий план должен явно перечислить привилегированные действия.", .warning)
        case "noninteractive": return row(id, title, prefix + "sudo -n true разрешён. Это не подтверждает разрешение всех команд установки; пароль в sudo не передаётся.")
        case "unavailable": return row(id, title, prefix + "noninteractive sudo не подтверждён. Настройка прав требует отдельного плана.", .blocked)
        default: return row(id, title)
        }
    }

    var docker: Row {
        guard let version = self["docker"], let major = majorVersion(version) else {
            return row("docker", "Docker", "Docker не обнаружен или версию не удалось проверить. Установка не выполнялась.", .warning)
        }
        return row("docker", "Docker", "Docker \(version) обнаружен. Совместимая версия будет определена будущим планом.", major < 24 ? .warning : .pass)
    }

    var dockerAccess: Row {
        let id = "docker_access"
        let title = "Доступ к Docker daemon"
        if self[id] == "yes" {
            return row(id, title, "Daemon доступен. Этот доступ обычно равносилен root; будущий план должен учитывать эту границу прав.", .warning)
        }
        return row(id, title, "Доступ не подтверждён; отсутствие ответа не означает отсутствие контейнеров.", .unknown)
    }

    var compose: Row {
        let id = "compose"
        let title = "Docker Compose v2"
        guard let version = self[id], let major = majorVersion(version) else {
            return row(id, title, "Docker Compose v2 отсутствует или недоступен для проверки. Установка компонентов не выполнялась.", .warning)
        }
        return row(id, title, "Обнаружена версия \(version); для production нужен совместимый Compose v2.", major < 2 ? .warning : .pass)
    }

    private func majorVersion(_ version: String) -> Int? {
        let numeric = version.first == "v" ? version.dropFirst() : version[...]
        guard let first = numeric.split(separator: ".").first else { return nil }
        return Int(first)
    }

    private var hasExistingInstallation: Bool {
        self["existing_paths"] == "yes" || self["existing_containers"] == "yes"
    }

    var existingInstallation: Row {
        let id = "existing_paths"
        let title = "Существующая установка"
        if hasExistingInstallation {
            return row(id, title, "Есть каталоги или контейнеры с именами MeetSpace/Meetrix/meeting. Нужны отдельный план обновления и backup; файлы и контейнеры не менялись.", .warning)
        }
        if self[id] == "no" {
            return row(id, title, "Существующая установка MeetSpace не обнаружена. Некоторые каталоги и ресурсы Docker остались непроверенными", .unknown)
        }
        return row(id, title)
    }

    var ports: [Row] {
        var result = [80, 443, 3478, 5349, 50010].map { port("TCP", number: $0) }
        result += [3478, 50010].map { port("UDP", number: $0) }
        if self["nginx_shared"] == "yes" {
            result.append(port("TCP", number: 19080))
        } else if amneziaOnHTTPS {
            result += [19443, 19444].map { port("TCP", number: $0) }
        }
        return result
    }

    private var amneziaOnHTTPS: Bool {
        self["tcp_443"] == "busy" && (self["amnezia_sni"] == "yes" || self["amnezia_sni"] == "missing_nft")
    }

    private func port(_ transport: String, number: Int) -> Row {
        let id = "\(transport.lowercased())_\(number)"
        let internalPort = ["tcp_19080", "tcp_19443", "tcp_19444"].contains(id)
        let title = internalPort ? "Внутренний порт \(number)/\(transport)" : "Порт \(number)/\(transport)"
        guard self["ports_known"] == "yes" else {
            return row(id, title, "ss недоступен: состояние порта неизвестно.", .unknown)
        }
        switch self[id] {
        case "free":
            return row(id, title, internalPort ? "Внутренний порт MeetSpace свободен." : "Порт не занят. Внешняя доступность через firewall/NAT не подтверждена.")
        case "busy":
            if self["nginx_shared"] == "yes", id == "tcp_80" || id == "tcp_443" {
                return row(id, title, "Порт используется действующим Nginx. При подготовке плана установщик проверит конфигурацию для \(domain).", .warning)
            }
            if id == "tcp_443", self["amnezia_sni"] == "docker_inactive" {
                return row(id, title, "Порт использует Amnezia. Служба Docker неактивна. Проверьте её состояние на VPS и повторите диагностику.", .blocked)
            }
            if id == "tcp_443", self["amnezia_sni"] == "unavailable" {
                return row(id, title, "Порт использует Amnezia. Не удалось прочитать правила nftables. Проверьте права доступа и поддержку nftables в ядре VPS.", .blocked)
            }
            if id == "tcp_443", self["amnezia_sni"] == "firewall" {
                return row(id, title, "Порт использует Amnezia. Политика INPUT может заблокировать VPN при включении SNI. Проверьте правила межсетевого экрана на VPS.", .blocked)
            }
            if amneziaOnHTTPS && id == "tcp_443" {
                guard self["tcp_80"] == "free", self["tcp_19443"] == "free", self["tcp_19444"] == "free" else {
                    return row(id, title, "Порт использует Amnezia. Для совместной работы нужны свободные порты TCP 80, 19443 и 19444.", .blocked)
                }
                if self["amnezia_sni"] == "missing_nft" {
                    return row(id, title, "Порт использует Amnezia. Для \(domain) можно подготовить план с SNI по IPv4. Пакет nftables не установлен. Установщик добавит его только с вашего согласия и проверит правила до переключения трафика.", .warning)
                }
                return row(id, title, "Порт использует Amnezia. Для \(domain) можно разделить трафик по SNI через IPv4. Установщик повторно проверит условия при подготовке плана.", .warning)
            }
            // При восстановлении существующей установки её порты уже могут прослушиваться.
            let advisory = (id == "tcp_80" && !amneziaOnHTTPS) || (hasExistingInstallation && !internalPort)
            return row(id, title, "Порт используется другой службой. Для продолжения установки необходимо настроить совместную работу сервисов. Изменения не вносились.",
                       advisory ? .warning : .blocked)
        default: return row(id, title)
        }
    }

    var relayPorts: Row {
        let id = "udp_relay_busy"
        let title = "TURN relay 49160–49259/UDP"
        guard self["ports_known"] == "yes", let count = self[id].flatMap(Int.init), count >= 0 else {
            return row(id, title, "Состояние relay-диапазона неизвестно.", .unknown)
        }
        let status: Row.Status = count == 0 ? .pass : (hasExistingInstallation ? .warning : .blocked)
        return row(id, title, "В диапазоне найдено \(count) локальных listeners. Это диапазон текущего production Compose; внешний UDP не проверен.", status)
    }

    /// Проверка плана для выделенного VPS требует ровно один адрес, без дополнительных A/AAAA.
    func dns(publicIPv4: String) -> Row {
        let id = "dns"
        let title = "DNS домена"
        let addresses = Set((self["dns_domain"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        guard !addresses.isEmpty else {
            return row(id, title, "Домен пока не разрешается или lookup недоступен. Настройте DNS перед будущим HTTPS запуском.", .warning)
        }
        let detail = "\(domain) → \(addresses.sorted().joined(separator: ", ")). "
        let expected = publicIPv4.trimmingCharacters(in: .whitespacesAndNewlines)
        let unmatched = "DNS отвечает, но совпадение с IP SSH host не подтверждено. Возможны proxy/NAT; проверьте целевые A/AAAA."
        guard IPv4Address(expected) != nil else {
            return row(id, title, detail + unmatched, .unknown)
        }
        if addresses == [expected] {
            return row(id, title, detail + "Есть IP, совпадающий с SSH host. Проверьте все A/AAAA, proxy и NAT; это не проверка ACME challenge.")
        }
        if addresses.contains(expected) {
            return row(id, title, detail + "Проверьте DNS: домен должен указывать только на публичный IPv4 этого VPS, без CDN и AAAA-записи.", .blocked)
        }
        return row(id, title, detail + unmatched, .blocked)
    }

    var firewall: Row {
        let detail: String
        switch self["firewall"] {
        case "ufw_active": detail = "UFW активен. Правила не изменялись; cloud firewall/NAT и внешний TCP/UDP требуют отдельной проверки."
        case "nft_readable": detail = "nftables доступен для чтения. Правила не изменялись; их корректность и cloud firewall/NAT не подтверждены."
        default: detail = "Полная проверка firewall без изменения прав не выполнена. Проверьте host/cloud firewall, NAT и внешний TCP/UDP отдельно."
        }
        return row("firewall", "Firewall и внешняя сеть", detail, .unknown)
    }
}
