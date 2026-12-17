"""Exercise the shipped MSPF1 probe with a private PATH and no real services."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


PROBE = Path(__file__).resolve().parents[1] / "Packages/MeetSpaceKit/Sources/Installer/Resources/preflight.sh"
LISTENER = 'LISTEN 0 4096 0.0.0.0:443 0.0.0.0:* users:(("docker-proxy",pid=123,fd=7))'
CONTAINER = "/amnezia-xray true 443/tcp=0.0.0.0:443 443/tcp=:::443 "


class AmneziaPreflightTests(unittest.TestCase):
    def probe(self, *, nft=True, apt=True, iptables=True, **settings):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("awk", "grep", "uname", "getconf", "df"):
                (root / name).symlink_to(shutil.which(name))
            (root / "python3").symlink_to(sys.executable)

            def stub(name, script):
                path = root / name
                path.write_text("#!/bin/sh\n" + script + "\n")
                path.chmod(0o700)

            stub("id", "echo 0")
            stub("timeout", 'test "$1" = 4 || exit 125; shift; exec "$@"')
            stub("ss", """
                case "$*" in
                  '-H -ltnp') echo "$LISTENERS"; exit "$SS_STATUS" ;;
                  '-H -lun') exit 0 ;;
                  *) exit 1 ;;
                esac""")
            stub("systemctl", """
                case "$*" in
                  'is-active --quiet nginx') exit "$NGINX_STATUS" ;;
                  'is-active --quiet docker.service') exit "$DOCKER_STATUS" ;;
                  *) echo invalid >> "$UNEXPECTED"; exit 1 ;;
                esac""")
            stub("docker", """
                case "$1" in
                  --version) echo 'Docker version 29.0.0, build stub' ;;
                  info|ps) exit 0 ;;
                  compose) echo '2.30.0' ;;
                  inspect)
                    test "$2 $3 $4 $6" = '--type container --format amnezia-xray' || exit 1
                    case "$5" in *NetworkSettings.Ports*) ;; *) exit 1 ;; esac
                    echo "$INSPECT"; exit "$INSPECT_STATUS" ;;
                  *) echo invalid >> "$UNEXPECTED"; exit 1 ;;
                esac""")
            if nft:
                stub("nft", """
                    case "$*" in
                      '-j list chains') echo "$CHAINS"; exit "$NFT_STATUS" ;;
                      'list ruleset') exit "$NFT_STATUS" ;;
                      *) echo invalid >> "$UNEXPECTED"; exit 1 ;;
                    esac""")
            if apt:
                stub("apt-get", 'echo invalid >> "$UNEXPECTED"; exit 1')
            if iptables:
                stub("iptables", """
                    test "$*" = '-S INPUT' || { echo invalid >> "$UNEXPECTED"; exit 1; }
                    echo "$POLICY"; exit "$IPTABLES_STATUS" """)
            unexpected = root / "unexpected"
            env = {
                "PATH": directory, "LC_ALL": "C", "PYTHONDONTWRITEBYTECODE": "1",
                "UNEXPECTED": str(unexpected), "LISTENERS": LISTENER, "SS_STATUS": "0",
                "NGINX_STATUS": "3", "DOCKER_STATUS": "0", "INSPECT": CONTAINER, "INSPECT_STATUS": "0",
                "POLICY": "-P INPUT ACCEPT", "IPTABLES_STATUS": "0", "NFT_STATUS": "0",
                "CHAINS": '{"nftables":[]}', **settings,
            }
            result = subprocess.run(
                ["/bin/sh", "-s", "--", "meet.example.org", "192.0.2.1"],
                input=PROBE.read_bytes(), capture_output=True, env=env, timeout=10, check=True,
            )
            self.assertFalse(unexpected.exists(), "Probe attempted a command outside its read-only checks")
            fields = {}
            for line in result.stdout.decode().splitlines():
                prefix, key, value = line.split("\t")
                self.assertEqual(prefix, "MSPF1")
                self.assertNotIn(key, fields)
                self.assertLessEqual(len(value.encode()), 512)
                fields[key] = value
            self.assertEqual(fields["protocol"], "1")
            self.assertEqual(fields["complete"], "1")
            self.assertEqual(fields["tcp_19443"], "free")
            self.assertEqual(fields["tcp_19444"], "free")
            self.assertIn(fields["amnezia_sni"], ("yes", "no", "missing_nft", "docker_inactive", "unavailable", "firewall"))
            return fields

    def test_missing_nft_with_apt_is_distinct_from_no_package_manager(self):
        result = self.probe(nft=False)
        self.assertEqual(result["amnezia_sni"], "missing_nft")
        self.assertEqual(result["tcp_443"], "busy")
        self.assertEqual(result["nginx_shared"], "no")
        self.assertEqual(self.probe(nft=False, apt=False)["amnezia_sni"], "unavailable")

    def test_docker_service_is_checked_separately(self):
        self.assertEqual(self.probe(nft=False, DOCKER_STATUS="3")["amnezia_sni"], "docker_inactive")
        self.assertEqual(self.probe(DOCKER_STATUS="124")["amnezia_sni"], "unavailable")

    def test_input_drop_blocks_even_without_nft(self):
        for nft in (False, True):
            with self.subTest(nft=nft):
                self.assertEqual(self.probe(nft=nft, POLICY="-P INPUT DROP")["amnezia_sni"], "firewall")

    def test_native_input_policy_matches_runner(self):
        for family, hook, expected in (("ip", "input", "firewall"), ("inet", "input", "firewall"),
                                       ("ip6", "input", "yes"), ("ip", "forward", "yes")):
            with self.subTest(family=family, hook=hook):
                chains = json.dumps({"nftables": [{"chain": {"family": family, "hook": hook, "policy": "drop"}}]})
                self.assertEqual(self.probe(iptables=False, CHAINS=chains)["amnezia_sni"], expected)

    def test_failed_or_malformed_reads_do_not_pass(self):
        for settings in ({"NFT_STATUS": "1"}, {"NFT_STATUS": "124"}, {"CHAINS": "not-json"},
                         {"CHAINS": "{}"}, {"IPTABLES_STATUS": "124"}, {"POLICY": ""}):
            with self.subTest(settings=settings):
                self.assertEqual(self.probe(**settings)["amnezia_sni"], "unavailable")

    def test_only_verified_docker_listener_and_live_container_qualify(self):
        for settings in (
            {"LISTENERS": LISTENER.replace("docker-proxy", "caddy")},
            {"LISTENERS": LISTENER.replace("0.0.0.0:443", "127.0.0.1:443")},
            {"LISTENERS": LISTENER[:-1] + ',("other",pid=75,fd=4))'},
            {"LISTENERS": LISTENER + "\n" + LISTENER.replace("docker-proxy", "other")},
            {"INSPECT": CONTAINER.replace("true", "false")},
            {"INSPECT": CONTAINER.replace("amnezia-xray", "other")},
            {"INSPECT": CONTAINER.replace("/tcp", "/udp")},
            {"INSPECT": CONTAINER.replace("0.0.0.0:443", "0.0.0.0:4430")},
            {"INSPECT_STATUS": "124"}, {"SS_STATUS": "124"},
        ):
            with self.subTest(settings=settings):
                self.assertEqual(self.probe(nft=False, **settings)["amnezia_sni"], "no")

    def test_available_nft_and_shared_nginx_remain_supported(self):
        self.assertEqual(self.probe(apt=False)["amnezia_sni"], "yes")
        nginx = self.probe(NGINX_STATUS="0", LISTENERS=LISTENER.replace("docker-proxy", "nginx"))
        self.assertEqual((nginx["nginx_shared"], nginx["amnezia_sni"]), ("yes", "no"))


if __name__ == "__main__":
    unittest.main()
