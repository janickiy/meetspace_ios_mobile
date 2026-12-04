import Testing
@testable import MeetSpaceFeatures

struct InstallerDiagnosticsTests {
    @Test func formatsSupportedVPSAndSeparatesLocalChecksFromPublicReachability() {
        let report = InstallerDiagnostics(facts: [
            "distro": "ubuntu", "distro_version": "22.04", "arch": "x86_64", "cpu": "2",
            "ram_kib": "4194304", "disk_kib": "18874368", "sudo": "root",
            "docker": "missing", "docker_access": "unknown", "compose": "missing",
            "existing_paths": "no", "ports_known": "yes", "tcp_443": "free",
            "dns_domain": "203.0.113.10", "firewall": "ufw_active"
        ], publicIPv4: "203.0.113.10", domain: "meet.example.org")

        let rows = Dictionary(uniqueKeysWithValues: report.rows.map { ($0.id, $0) })
        #expect(!report.hasBlockers)
        #expect(rows["distro"]?.detail == "Ubuntu 22.04 · LTS")
        #expect(rows["distro"]?.status == .pass)
        #expect(rows["arch"]?.detail == "amd64")
        #expect(rows["cpu"]?.status == .pass)
        #expect(rows["ram_kib"]?.detail.hasPrefix("4 ГиБ") == true)
        #expect(rows["disk_kib"]?.detail.hasPrefix("18 ГиБ") == true)
        #expect(rows["sudo"]?.status == .warning)
        #expect(rows["docker"]?.status == .warning)
        #expect(rows["docker_access"]?.status == .unknown)
        #expect(rows["tcp_443"]?.detail == "Порт свободен на VPS.")
        #expect(rows["dns"]?.status == .pass)
        #expect(rows["tls"]?.status == .warning)
        #expect(rows["firewall"]?.status == .unknown)
    }

    @Test func distinguishesConfirmedBlockersFromDiskAndExistingInstallationWarnings() {
        let report = InstallerDiagnostics(facts: [
            "distro": "ubuntu", "distro_version": "20.04", "cpu": "1",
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
}
