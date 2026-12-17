import Testing
@testable import MeetSpaceFeatures

struct InstallerDiagnosticsTests {
    @Test func formatsSupportedVPSAndSeparatesLocalChecksFromPublicReachability() {
        let report = InstallerDiagnostics(facts: [
            "kernel": "Linux", "distro": "ubuntu", "distro_version": "22.04", "arch": "x86_64", "cpu": "2",
            "ram_kib": "4194304", "disk_kib": "18874368", "sudo": "root",
            "docker": "missing", "docker_access": "unknown", "compose": "missing",
            "existing_paths": "no", "ports_known": "yes", "tcp_443": "free",
            "dns_domain": "203.0.113.10", "firewall": "ufw_active"
        ], publicIPv4: "203.0.113.10", domain: "meet.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        #expect(rows["distro"]?.detail.hasPrefix("Ubuntu 22.04 LTS, Linux. Поддерживается установщиком") == true)
        #expect(rows["distro"]?.status == .pass)
        #expect(rows["arch"]?.detail.contains("amd64 и arm64") == true)
        #expect(rows["cpu"]?.status == .pass)
        #expect(rows["ram_kib"]?.detail.hasPrefix("4 ГиБ") == true)
        #expect(rows["disk_kib"]?.detail.hasPrefix("18 ГиБ") == true)
        #expect(rows["sudo"]?.status == .warning)
        #expect(rows["docker"]?.status == .warning)
        #expect(rows["docker_access"]?.status == .unknown)
        #expect(rows["tcp_443"]?.title == "Порт 443/TCP")
        #expect(rows["tcp_443"]?.detail == "Порт не занят. Внешняя доступность через firewall/NAT не подтверждена.")
        #expect(rows["tcp_19080"] == nil)
        #expect(rows["compose"]?.detail.contains("Установка компонентов не выполнялась.") == true)
        #expect(rows["dns"]?.status == .pass)
        #expect(rows["tls"]?.status == .warning)
        #expect(rows["tls"]?.detail.hasPrefix("HTTPS/TLS пока не подтверждён.") == true)
        #expect(rows["firewall"]?.status == .unknown)
    }

    @Test func distinguishesConfirmedBlockersFromDiskAndExistingInstallationWarnings() {
        let report = InstallerDiagnostics(facts: [
            "kernel": "Linux", "distro": "ubuntu", "distro_version": "20.04", "cpu": "1",
            "ram_kib": "2097152", "disk_kib": "10485760", "existing_paths": "yes",
            "ports_known": "yes", "tcp_443": "busy", "dns_domain": "203.0.113.11"
        ], publicIPv4: "203.0.113.10", domain: "meet.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(report.hasBlockers)
        for id in ["distro", "cpu", "ram_kib", "dns"] { #expect(rows[id]?.status == .blocked) }
        for id in ["disk_kib", "existing_paths", "tcp_443"] { #expect(rows[id]?.status == .warning) }
    }

    @Test func doesNotApproveIncompletePortOrDNSChecks() {
        let report = InstallerDiagnostics(facts: [
            "ports_known": "no", "tcp_443": "free", "udp_relay_busy": "0",
            "distro": "ubuntu", "distro_version": "",
            "dns_domain": "203.0.113.10"
        ], publicIPv4: "vps.example.org", domain: "meet.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        for id in ["distro", "tcp_443", "udp_relay_busy", "dns"] { #expect(rows[id]?.status == .unknown) }
        #expect(rows["dns"]?.detail.contains("203.0.113.10") == true)
    }

    @Test func marksOccupiedPortsAndExtraDNSAddressesAsObstaclesForNewInstallation() {
        let report = InstallerDiagnostics(facts: [
            "existing_paths": "no", "ports_known": "yes", "tcp_443": "busy", "udp_relay_busy": "1",
            "dns_domain": "203.0.113.10,2001:db8::1"
        ], publicIPv4: "203.0.113.10", domain: "meet.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        for id in ["tcp_443", "udp_relay_busy", "dns"] { #expect(rows[id]?.status == .blocked) }
    }

    @Test func sharedNginxChecksInternalPortAndUsesTheRequestedDomain() {
        let report = InstallerDiagnostics(facts: [
            "existing_paths": "no", "ports_known": "yes", "nginx_shared": "yes",
            "tcp_80": "busy", "tcp_443": "busy", "tcp_19080": "free"
        ], publicIPv4: "203.0.113.10", domain: "team.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        for id in ["tcp_80", "tcp_443"] {
            #expect(rows[id]?.status == .warning)
            #expect(rows[id]?.detail == "Порт используется действующим Nginx. При подготовке плана установщик проверит конфигурацию для team.example.org.")
        }
        #expect(rows["tcp_19080"]?.title == "Внутренний порт 19080/TCP")
        #expect(rows["tcp_19080"]?.detail == "Внутренний порт MeetSpace свободен.")
        #expect(rows["tcp_19080"]?.status == .pass)
    }

    @Test func sharedNginxCannotOverrideInternalOrMediaPortConflicts() {
        let report = InstallerDiagnostics(facts: [
            "existing_paths": "no", "ports_known": "yes", "nginx_shared": "yes",
            "tcp_443": "busy", "tcp_19080": "busy", "tcp_3478": "busy", "udp_50010": "busy"
        ], publicIPv4: "203.0.113.10", domain: "team.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(report.hasBlockers)
        #expect(rows["tcp_443"]?.status == .warning)
        for id in ["tcp_19080", "tcp_3478", "udp_50010"] {
            #expect(rows[id]?.status == .blocked)
            #expect(rows[id]?.detail.hasPrefix("Порт используется другой службой.") == true)
        }
    }

    @Test func matchingDNSDoesNotMakeAnotherHTTPSServiceShareable() {
        let report = InstallerDiagnostics(facts: [
            "existing_paths": "no", "ports_known": "yes", "nginx_shared": "no",
            "tcp_80": "busy", "tcp_443": "busy", "tcp_19080": "free", "dns_domain": "203.0.113.10"
        ], publicIPv4: "203.0.113.10", domain: "team.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(rows["dns"]?.status == .pass)
        #expect(rows["tcp_80"]?.status == .warning)
        #expect(rows["tcp_443"]?.status == .blocked)
        #expect(rows["tcp_443"]?.detail.contains("Порт используется другой службой.") == true)
        #expect(rows["tcp_19080"] == nil)
        #expect(report.hasBlockers)
    }

    @Test func missingSocketInformationNeverConfirmsNginxOrLoopbackAvailability() {
        let report = InstallerDiagnostics(facts: [
            "ports_known": "no", "nginx_shared": "yes", "tcp_443": "busy", "tcp_19080": "free"
        ], publicIPv4: "203.0.113.10", domain: "team.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        for id in ["tcp_80", "tcp_443", "tcp_19080"] {
            #expect(rows[id]?.status == .unknown)
            #expect(rows[id]?.detail == "ss недоступен: состояние порта неизвестно.")
        }
    }

    private let amneziaFacts = [
        "existing_paths": "no", "ports_known": "yes", "nginx_shared": "no",
        "amnezia_sni": "yes", "tcp_443": "busy", "tcp_80": "free",
        "tcp_19443": "free", "tcp_19444": "free"
    ]

    @Test func confirmedAmneziaCanShareHTTPSOnlyForTheRequestedDomain() {
        let report = InstallerDiagnostics(facts: amneziaFacts, publicIPv4: "203.0.113.10", domain: "team.example.org")
        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        #expect(rows["tcp_443"]?.status == .warning)
        for token in ["Amnezia", "SNI", "IPv4", "team.example.org"] {
            #expect(rows["tcp_443"]?.detail.contains(token) == true)
        }
        #expect(rows["tcp_19080"] == nil)
        for id in ["tcp_80", "tcp_19443", "tcp_19444"] { #expect(rows[id]?.status == .pass) }
    }

    @Test func missingNftablesAllowsPlanningWithExplicitInstallationNotice() {
        var facts = amneziaFacts
        facts["amnezia_sni"] = "missing_nft"
        let report = InstallerDiagnostics(facts: facts, publicIPv4: "203.0.113.10", domain: "team.example.org")
        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        #expect(rows["tcp_443"]?.status == .warning)
        for token in ["team.example.org", "SNI", "nftables не установлен", "только с вашего согласия"] {
            #expect(rows["tcp_443"]?.detail.contains(token) == true)
        }
        for id in ["tcp_80", "tcp_19443", "tcp_19444"] { #expect(rows[id]?.status == .pass) }
    }

    @Test(arguments: ["tcp_80", "tcp_19443", "tcp_19444"], ["yes", "missing_nft"])
    func amneziaRequiresVerifiedFreePorts(_ id: String, _ mode: String) {
        for value in ["busy", "unknown"] {
            var facts = amneziaFacts
            facts["amnezia_sni"] = mode
            facts[id] = value
            let report = InstallerDiagnostics(facts: facts, publicIPv4: "203.0.113.10", domain: "team.example.org")
            let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
            #expect(report.hasBlockers)
            #expect(rows["tcp_443"]?.status == .blocked)
            #expect(rows[id]?.status == (value == "busy" ? .blocked : .unknown))
        }
    }

    @Test(arguments: ["unavailable", "firewall", "docker_inactive"])
    func amneziaExplainsMissingPrerequisite(_ issue: String) {
        var facts = amneziaFacts
        facts["amnezia_sni"] = issue
        let report = InstallerDiagnostics(facts: facts, publicIPv4: "203.0.113.10", domain: "team.example.org")
        let row = report.rows.first { $0.id == "tcp_443" }
        #expect(row?.status == .blocked)
        let detail = switch issue {
        case "firewall": "INPUT"
        case "docker_inactive": "Служба Docker неактивна"
        default: "Не удалось прочитать правила nftables"
        }
        #expect(row?.detail.contains(detail) == true)
    }

    @Test func unverifiedAmneziaAndUnknownSocketInformationDoNotPermitSharing() {
        var facts = amneziaFacts
        facts["amnezia_sni"] = "no"
        let otherService = InstallerDiagnostics(facts: facts, publicIPv4: "203.0.113.10", domain: "team.example.org")
        #expect(otherService.rows.first { $0.id == "tcp_443" }?.status == .blocked)
        #expect(!otherService.rows.contains { $0.id == "tcp_19443" || $0.id == "tcp_19444" })

        facts = amneziaFacts
        facts["ports_known"] = "no"
        let unknown = InstallerDiagnostics(facts: facts, publicIPv4: "203.0.113.10", domain: "team.example.org")
        for id in ["tcp_443", "tcp_19443", "tcp_19444"] {
            #expect(unknown.rows.first { $0.id == id }?.status == .unknown)
        }
    }
}
