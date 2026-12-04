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
        let report = PreflightFacts(values: facts)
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
        ] + [80, 443, 3478, 5349, 50010].map { report.port("TCP", number: $0) }
          + [3478, 50010].map { report.port("UDP", number: $0) }
          + [
            report.relayPorts,
            report.dns(publicIPv4: publicIPv4, domain: domain),
            report.row("tls", "TLS", "Сертификат будет настроен при установке HTTPS.", .warning),
            report.firewall
        ]
    }
}

private struct PreflightFacts {
    typealias Row = InstallerDiagnosticRow

    let values: [String: String]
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
        let supported = distro == "ubuntu" && ["22.04", "24.04"].contains(version)
        let explanation = supported ? "LTS" : "требуется Ubuntu 22.04 или 24.04 LTS"
        return row(id, title, "\(name) \(version) · \(explanation)", supported ? .pass : .blocked)
    }

    var architecture: Row {
        let id = "arch"
        let title = "Архитектура"
        switch self[id] {
        case "x86_64": return row(id, title, "amd64")
        case "aarch64": return row(id, title, "arm64")
        case let value?: return row(id, title, "\(value) · требуется amd64 или arm64", .blocked)
        case nil: return row(id, title)
        }
    }

    var cpu: Row {
        let id = "cpu"
        let title = "Процессор"
        guard let count = self[id].flatMap(Int.init), count > 0 else { return row(id, title) }
        return resource(id, title, value: count, detail: "\(count) CPU", compact: 2, standard: 4, minimum: "2 CPU")
    }

    var memory: Row {
        let id = "ram_kib"
        let title = "Оперативная память"
        guard let kiB = self[id].flatMap(Int.init), kiB > 0 else { return row(id, title) }
        return resource(id, title, value: kiB, detail: gibibytes(kiB), compact: 3 * kiBPerGiB,
                        standard: 7 * kiBPerGiB, minimum: "3 ГиБ")
    }

    /// Сопоставляет измеренные CPU или память с обоими профилями установки.
    /// - Parameters:
    ///   - id: Идентификатор проверки.
    ///   - title: Название ресурса.
    ///   - value: Измеренное количество.
    ///   - detail: Значение для отображения с единицей измерения.
    ///   - compact: Минимум для компактного профиля.
    ///   - standard: Минимум для стандартного профиля.
    ///   - minimum: Нижняя граница в единицах отображения.
    private func resource(_ id: String, _ title: String, value: Int, detail: String, compact: Int, standard: Int,
                          minimum: String) -> Row {
        if value < compact { return row(id, title, "\(detail) · требуется минимум \(minimum)", .blocked) }
        if value < standard { return row(id, title, "\(detail) · подходит для компактного профиля", .pass) }
        return row(id, title, detail)
    }

    var disk: Row {
        let id = "disk_kib"
        let title = "Свободный диск"
        guard let kiB = self[id].flatMap(Int.init), kiB >= 0 else { return row(id, title) }
        let detail = "\(gibibytes(kiB)) на разделе /"
        // Предварительная проверка замеряет /, а план проверяет диск по пути /opt/meetspace.
        if kiB < 18 * kiBPerGiB {
            return row(id, title, "\(detail) · для новой установки требуется от 18 ГиБ", .warning)
        }
        if kiB < 30 * kiBPerGiB { return row(id, title, "\(detail) · компактный профиль", .pass) }
        return row(id, title, detail)
    }

    /// Преобразует объём из КиБ в ГиБ и форматирует его для текущей локали.
    /// - Parameter kiB: Объём в КиБ по данным VPS.
    private func gibibytes(_ kiB: Int) -> String {
        "\((Double(kiB) / Double(kiBPerGiB)).formatted(.number.precision(.fractionLength(0...1)))) ГиБ"
    }

    var permissions: Row {
        let id = "sudo"
        let title = "Права пользователя"
        switch self[id] {
        case "root": return row(id, title, "Проверка выполнялась с полными правами root.", .warning)
        case "noninteractive": return row(id, title, "Доступен sudo без запроса пароля.")
        case "unavailable": return row(id, title, "Требуется root или sudo без запроса пароля.", .blocked)
        default: return row(id, title)
        }
    }

    var docker: Row {
        let id = "docker"
        let title = "Docker"
        guard let version = self[id] else { return row(id, title) }
        if version == "missing" {
            return row(id, title, "Docker отсутствует. Установщик запросит разрешение.", .warning)
        }
        return versionRow(id, title, version, minimumMajor: 24)
    }

    var dockerAccess: Row {
        let id = "docker_access"
        let title = "Доступ к Docker daemon"
        switch self[id] {
        case "yes": return row(id, title, "Docker доступен. Доступ даёт полные права на хост.", .warning)
        case "no": return row(id, title, "Docker daemon не ответил. Проверьте его состояние.", .warning)
        default:
            return self["docker"] == "missing"
                ? row(id, title, "Проверка станет доступна после установки Docker.", .unknown)
                : row(id, title)
        }
    }

    var compose: Row {
        let id = "compose"
        let title = "Docker Compose"
        guard let version = self[id] else { return row(id, title) }
        if version == "missing" { return row(id, title, "Требуется установка Compose.", .warning) }
        return versionRow(id, title, version, minimumMajor: 2)
    }

    /// Сопоставляет версию утилиты с минимальной основной версией установщика.
    /// - Parameters:
    ///   - id: Идентификатор проверки.
    ///   - title: Название утилиты.
    ///   - version: Версия, возвращённая VPS.
    ///   - minimumMajor: Минимальный номер основной версии.
    private func versionRow(_ id: String, _ title: String, _ version: String, minimumMajor: Int) -> Row {
        let numeric = version.first == "v" ? version.dropFirst() : version[...]
        guard let first = numeric.split(separator: ".").first, let major = Int(first) else {
            return row(id, title, "Версия \(version) требует проверки.", .unknown)
        }
        if major < minimumMajor { return row(id, title, "\(version) · требуется версия \(minimumMajor) или новее", .warning) }
        return row(id, title, version)
    }

    var existingInstallation: Row {
        let id = "existing_paths"
        let title = "Существующая установка"
        if self[id] == "yes" || self["existing_containers"] == "yes" {
            return row(id, title, "Найдены признаки установки MeetSpace. План уточнит возможность продолжения.", .warning)
        }
        if self[id] == "no" {
            return row(id, title, "В проверенных путях признаки установки не найдены. План проверит другие ресурсы.", .unknown)
        }
        return row(id, title)
    }

    /// Показывает результат проверки прослушиваемых портов на самом VPS.
    /// - Parameters:
    ///   - transport: Протокол TCP или UDP.
    ///   - number: Номер проверяемого порта.
    func port(_ transport: String, number: Int) -> Row {
        let id = "\(transport.lowercased())_\(number)"
        let title = "\(transport) \(number)"
        guard self["ports_known"] == "yes" else { return row(id, title) }
        switch self[id] {
        case "free": return row(id, title, "Порт свободен на VPS.")
        case "busy": return row(id, title, "Порт занят на VPS.", occupiedPortStatus)
        default: return row(id, title)
        }
    }

    // У существующей установки могут быть свои слушающие порты.
    private var occupiedPortStatus: Row.Status {
        self["existing_paths"] == "no" && self["existing_containers"] != "yes" ? .blocked : .warning
    }

    var relayPorts: Row {
        let id = "udp_relay_busy"
        let title = "UDP 49160–49259"
        guard self["ports_known"] == "yes", let count = self[id].flatMap(Int.init), count >= 0 else {
            return row(id, title)
        }
        if count == 0 { return row(id, title, "Диапазон свободен на VPS.") }
        return row(id, title, "Записей о занятых портах на VPS: \(count).", occupiedPortStatus)
    }

    /// Сравнивает адреса домена, полученные на VPS, с известным адресом сервера.
    /// - Parameters:
    ///   - publicIPv4: Публичный IPv4 VPS, полученный независимо от DNS домена MeetSpace.
    ///   - domain: Домен будущего сервера MeetSpace.
    func dns(publicIPv4: String, domain: String) -> Row {
        let id = "dns"
        let title = "DNS"
        guard let resolved = self["dns_domain"] else { return row(id, title) }
        let addresses = Set(resolved.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        guard !addresses.isEmpty else { return row(id, title) }
        let detail = "\(domain) → \(addresses.sorted().joined(separator: ", "))"
        let expected = publicIPv4.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IPv4Address(expected) != nil else {
            return row(id, title, "\(detail). Сверьте адрес с публичным IPv4 VPS.", .unknown)
        }
        if addresses == [expected] { return row(id, title, "\(detail). Адрес совпадает с IPv4 VPS.") }
        return row(id, title, "\(detail). Для установки нужен адрес \(expected).", .blocked)
    }

    var firewall: Row {
        let detail: String
        switch self["firewall"] {
        case "ufw_active": detail = "UFW активен. Проверьте доступность портов и правила провайдера."
        case "nft_readable": detail = "Правила nftables доступны. Внешняя доступность портов неизвестна."
        default: detail = "Внешняя доступность портов неизвестна. Проверьте правила в панели VPS."
        }
        return row("firewall", "Firewall", detail, .unknown)
    }
}
