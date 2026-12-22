"""Offline regression tests for the signed iOS installer. No root or Docker required."""
import contextlib
import importlib.util
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest
from unittest.mock import MagicMock, patch

RESOURCES = Path(__file__).resolve().parents[1] / "Packages/MeetSpaceKit/Sources/Installer/Resources"
spec = importlib.util.spec_from_file_location("ios_installer", RESOURCES / "runner.py")
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)

JOB = "b14bab74-79d7-4ab8-8625-223dfc8a9b79"
IMAGE = "sha256:" + "e" * 64
OPTIONS = {"domain": "meet.example.org", "publicIpv4": "8.8.8.8", "allowSharedNginx": True,
           "allowAmneziaSNI": True, "admin": {"username": "admin", "httpsPort": 8081}}
SOCKETS = b'LISTEN 0 4096 0.0.0.0:443 0.0.0.0:* users:(("docker-proxy",pid=123,fd=7))\n'


class SNITests(unittest.TestCase):
    def setUp(self):
        self.recipe, self.bundle = r.load_bundle()
        self.sockets = SOCKETS
        self.vpn = {"name": "/amnezia-xray", "running": True, "id": "a" * 64,
                    "ports": {"443/tcp": [{"HostIp": "0.0.0.0", "HostPort": "443"}]}}
        self.commands = []
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.root = Path(self.dir.name)
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        for key, value in {
            "SNI_UNIT": self.root / "meetspace-sni.service", "ROOT": self.root,
            "no_symlink": lambda *args: None, "managed_marker": lambda: None, "run": self.command,
            "platform_facts": lambda: {"os": "ubuntu", "osVersion": "22.04", "arch": "amd64",
                                       "cpus": 2, "memoryKiB": 4 * 1024**2},
            "disk_free": lambda: 32 * 1024**3, "dns_check": lambda opts: [opts["publicIpv4"]],
            "docker_facts": lambda: {"installed": True, "installCompose": True},
        }.items():
            stack.enter_context(patch.object(r, key, value))
        stack.enter_context(patch.object(r.shutil, "which", return_value="/usr/bin/ss"))

    def command(self, args, **kwargs):
        self.commands.append((args, kwargs.get("data")))
        if args[:2] == ["nft", "-j"]:
            return r.canonical({"nftables": getattr(self, "firewall", [])})
        if args[0] == "iptables":
            return b"-P INPUT ACCEPT"
        if args[0] == "ss":
            return b"" if "-lnu" in args else self.sockets
        if args[:2] == ["docker", "inspect"]:
            self.assertEqual(args[-1], "amnezia-xray")
            return r.canonical(self.vpn)
        if args[0] == "ip":
            return b"2: eth0 inet 8.8.8.8/24 scope global"
        if args[:2] == ["systemctl", "show"]:
            return {"LoadState": b"not-found", "FragmentPath": str(r.SNI_UNIT).encode(), "DropInPaths": b""}[args[3]]
        if args[0] in ("systemctl", "nft", "docker"):
            return b""
        raise AssertionError(args)

    def rejected(self, expected, function, *args):
        with self.assertRaises(r.InstallError) as error:
            function(*args)
        self.assertEqual(error.exception.code, expected)

    def test_signed_plan_checks_live_owner_without_changing_server(self):
        plan = r.create_plan(OPTIONS, self.recipe)
        self.assertEqual(plan["ingress"], r.sni_ingress(self.vpn["id"]))
        self.assertEqual(r.manifest_for_plan(self.recipe, plan), self.recipe)
        self.assertIn("share-tcp-443-amnezia-sni", plan["actions"])
        self.assertEqual(plan["resourceProfile"], "compact-test")
        self.assertFalse(any(self.root.iterdir()))
        for args, _ in self.commands:
            self.assertIn(args[1], ("-H", "inspect", "-o", "is-active", "show", "-j", "-S", "list", "--check", "ps", "volume", "network"))
        self.assertTrue(any("--check" in args for args, _ in self.commands))

    def test_foreign_listener_and_invalid_ports_are_not_ignored(self):
        self.rejected("PORT_OCCUPIED", r.create_plan, dict(OPTIONS, allowAmneziaSNI=False), self.recipe)
        self.sockets = SOCKETS.replace(b"docker-proxy", b"caddy")
        self.rejected("PORT_OCCUPIED", r.create_plan, OPTIONS, self.recipe)
        for port in (80, 19443, 19444, 50010, 8081):
            self.sockets = SOCKETS + f"LISTEN 0 5 127.0.0.1:{port} 0.0.0.0:*\n".encode()
            self.rejected("SNI_CONFLICT" if port in (19443, 19444) else "PORT_OCCUPIED", r.create_plan, OPTIONS, self.recipe)
        self.sockets = SOCKETS
        for port in (19443, 19444):
            self.rejected("INVALID_ADMIN", r.create_plan, dict(OPTIONS, admin=dict(OPTIONS["admin"], httpsPort=port)), self.recipe)
        self.rejected("SNI_UNAVAILABLE", r.create_plan, dict(OPTIONS, publicIpv4="8.8.4.4"), self.recipe)
        self.rejected("INVALID_REQUEST", r.create_plan, dict(OPTIONS, allowAmneziaSNI=1), self.recipe)

    def test_container_name_and_active_ipv4_tcp_publication_are_mandatory(self):
        correct = self.vpn
        for fields in ({"running": False}, {"name": "/other"}, {"ports": {"443/udp": correct["ports"]["443/tcp"]}},
                       {"ports": {"443/tcp": [{"HostIp": "127.0.0.1", "HostPort": "443"}]}}):
            self.vpn = dict(correct, **fields)
            self.rejected("AMNEZIA_CHANGED", r.detect_ingress, OPTIONS)

    def test_default_deny_firewall_blocks_before_modification(self):
        self.firewall = [{"chain": {"family": "inet", "hook": "input", "policy": "drop"}}]
        self.rejected("SNI_FIREWALL", r.create_plan, OPTIONS, self.recipe)
        self.assertFalse(any(self.root.iterdir()))

    def test_missing_nft_is_an_explicit_read_only_plan_not_a_firewall_bypass(self):
        with patch.object(r.shutil, "which", side_effect=lambda name: None if name == "nft" else name):
            plan = r.create_plan(OPTIONS, self.recipe)
            self.assertIs(plan["ingress"]["installNftables"], True)
            self.assertEqual(plan["actions"][0], "install-nftables")
            self.assertEqual(r.manifest_for_plan(self.recipe, plan), self.recipe)
            self.assertFalse(any(args[0] in ("apt-get", "nft") for args, _ in self.commands))
            self.rejected("SNI_NFT_UNAVAILABLE", r.detect_amnezia, OPTIONS)
            req = {"jobId": JOB, "plan": plan, "confirmedPlanHash": plan["hash"], "acceptAcmeTerms": True}
            self.rejected("AMNEZIA_SNI_CONSENT_REQUIRED", r.apply, req, self.recipe, self.bundle)
            self.assertFalse(any(self.root.iterdir()))
            plan["actions"].remove("install-nftables")
            plan["hash"] = r.digest(r.canonical({k: v for k, v in plan.items() if k != "hash"}))
            self.rejected("PLAN_CHANGED", r.manifest_for_plan, self.recipe, plan)

    def test_missing_apt_or_blocked_input_cannot_be_deferred(self):
        with patch.object(r.shutil, "which", side_effect=lambda name: None if name in ("apt-get", "nft") else name):
            self.rejected("SNI_NFT_UNAVAILABLE", r.create_plan, OPTIONS, self.recipe)
        def drop(args, **kwargs):
            return b"-P INPUT DROP" if args[0] == "iptables" else self.command(args, **kwargs)
        with patch.object(r.shutil, "which", side_effect=lambda name: None if name == "nft" else name), patch.object(r, "run", drop):
            self.rejected("SNI_FIREWALL", r.create_plan, OPTIONS, self.recipe)

    def test_missing_nft_installed_once_even_when_docker_needs_no_updates(self):
        ready = False
        apt = []
        def command(args, **kwargs):
            nonlocal ready
            if args[0] != "apt-get":
                return self.command(args, **kwargs)
            apt.append(args)
            self.assertEqual(kwargs["env"]["NEEDRESTART_MODE"], "l")
            if "install" in args:
                ready = True
        worker = self.worker()
        worker.manifest = self.recipe
        with patch.object(r.shutil, "which", side_effect=lambda name: name if ready or name != "nft" else None), patch.object(r, "run", command):
            worker.plan = r.create_plan(OPTIONS, self.recipe)
            with patch.object(r, "docker_facts", return_value={"installed": True}):
                worker.phase_docker()
                worker.phase_docker()
        self.assertEqual(len(apt), 2)
        self.assertIn("update", apt[0])
        self.assertEqual(apt[1][-6:], ["install", "-y", "--no-install-recommends", "--no-upgrade", "--no-remove", "nftables"])
        self.assertFalse(any(a[:2] in (["systemctl", "start"], ["systemctl", "enable"]) for a, _ in self.commands))
        self.assertEqual(sum("--check" in args for args, _ in self.commands), 2)

    def test_recheck_blocks_after_package_install_or_if_vpn_changed(self):
        worker = self.worker()
        worker.plan["ingress"]["installNftables"] = True
        ready = False
        def command(args, **kwargs):
            nonlocal ready
            if args[0] == "apt-get":
                ready = "install" in args
                return
            return self.command(args, **kwargs)
        self.firewall = [{"chain": {"family": "ip", "hook": "input", "policy": "drop"}}]
        with patch.object(r.shutil, "which", side_effect=lambda name: name if ready or name != "nft" else None), patch.object(r, "run", command):
            self.rejected("SNI_FIREWALL", worker.prepare_sni_nftables)
            self.assertTrue(ready)
            self.assertFalse(any(args[0] == "nft" and "-f" in args for args, _ in self.commands))
            self.firewall = []
            self.vpn["id"] = "b" * 64
            ready = False
            self.rejected("AMNEZIA_CHANGED", worker.prepare_sni_nftables)
            self.assertFalse(ready)

    def test_explicit_consent_and_same_container_required_before_apply(self):
        plan = r.create_plan(OPTIONS, self.recipe)
        req = {"jobId": JOB, "plan": plan, "confirmedPlanHash": plan["hash"], "acceptAcmeTerms": True}
        for consent in (False, None, "true", 1):
            self.rejected("AMNEZIA_SNI_CONSENT_REQUIRED", r.apply, dict(req, acceptAmneziaSNI=consent), self.recipe, self.bundle)
        self.vpn["id"] = "b" * 64
        with patch.object(r, "lock_file", return_value=contextlib.nullcontext()), patch.object(r, "initialize_layout") as init:
            self.rejected("PLAN_CHANGED", r.apply, dict(req, acceptAmneziaSNI=True), self.recipe, self.bundle)
            init.assert_not_called()

    def test_no_tls_termination_udp_or_recursive_dnat(self):
        config = r.sni_nginx_config(OPTIONS["domain"], OPTIONS["publicIpv4"])
        self.assertIn("meet.example.org 127.0.0.1:19444;", config)
        self.assertIn("default 127.0.0.1:443;", config)
        self.assertNotIn("ssl_certificate", config)
        self.assertNotIn("proxy_protocol", config)
        self.rejected("INVALID_DOMAIN", r.sni_nginx_config, "*.example.org", "8.8.8.8")
        routes = r.sni_nft_routes("8.8.8.8")
        self.assertEqual(routes.count("ip daddr 8.8.8.8 tcp dport 443 dnat to 8.8.8.8:19443"), 2)
        self.assertNotIn("udp", routes)
        self.assertNotIn("127.0.0.1", routes)
        guard = r.sni_nft_guard("8.8.8.8", JOB)
        self.assertIn("ct original proto-dst 443 ct status dnat", guard)
        self.assertIn("tcp dport 19443 drop", guard)
        self.assertNotIn("flush ruleset", guard)

    def worker(self):
        worker = object.__new__(r.Worker)
        worker.options = OPTIONS
        worker.plan = {"ingress": r.sni_ingress(self.vpn["id"])}
        worker.directory = self.root / JOB
        worker.env_file = self.root / "server.env"
        worker.config = self.root / "config"
        worker.compose_file = worker.config / "compose.json"
        return worker

    def test_compose_keeps_http_admin_and_loopback_https_separate(self):
        worker = self.worker()
        values = {key: "fixture" for key in ("APP_ENV", "PUBLIC_FRONTEND_URL", "MINIO_PUBLIC_ENDPOINT", "MINIO_ROOT_USER", "MINIO_ROOT_PASSWORD", "RABBIT_MQ_USER", "RABBIT_MQ_PASSWORD", "MINIO_BUCKET")}
        worker.write_compose(values, dict.fromkeys(r.PREBUILT_SERVICES, IMAGE))
        services = json.loads(worker.compose_file.read_bytes())["services"]
        self.assertEqual(services["proxy"]["ports"], ["80:80", "127.0.0.1:19444:443", "8081:8081"])
        self.assertFalse(any("443:443" in service.get("ports", []) for service in services.values()))

    def test_compact_rabbitmq_checks_amqp_without_starting_an_erlang_cli(self):
        worker = self.worker()
        worker.plan["resourceProfile"] = "compact-test"
        values = {key: "fixture" for key in ("APP_ENV", "PUBLIC_FRONTEND_URL", "MINIO_PUBLIC_ENDPOINT",
                  "MINIO_ROOT_USER", "MINIO_ROOT_PASSWORD", "RABBIT_MQ_USER", "RABBIT_MQ_PASSWORD", "MINIO_BUCKET")}
        worker.write_compose(values, dict.fromkeys(r.PREBUILT_SERVICES, IMAGE))
        broker = json.loads(worker.compose_file.read_bytes())["services"]["rabbitmq"]
        self.assertEqual(broker["mem_limit"], "320m")
        self.assertEqual(broker["memswap_limit"], "320m")
        healthcheck = broker["healthcheck"]
        self.assertEqual(healthcheck["start_period"], "75s")
        test = healthcheck["test"]
        self.assertEqual(test[:3], ["CMD", "bash", "-ec"])
        self.assertEqual(test[-2:], ["127.0.0.1", "5672"])
        for reply, expected in ((b"\x01", 0), (b"HTTP/1.1 200 OK", 1), (b"", 1)):
            with self.subTest(reply=reply), socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
                listener.bind(("127.0.0.1", 0))
                listener.listen(1)
                listener.settimeout(4)
                command = test[1:3] + [test[3].replace("$$", "$")] + test[4:-1] + [str(listener.getsockname()[1])]
                with subprocess.Popen(command, stderr=subprocess.PIPE) as probe:
                    with listener.accept()[0] as peer:
                        peer.settimeout(4)
                        with peer.makefile("rb") as stream:
                            self.assertEqual(stream.read(8), b"AMQP\x00\x00\x09\x01")
                        if reply:
                            peer.sendall(reply)
                    self.assertEqual(probe.wait(timeout=6), expected)

    def test_public_admin_denial_is_checked_via_sni_not_vpn(self):
        worker = self.worker()
        responses = [MagicMock(status=status) for status in (200, 401, 404)]
        with patch.object(r.http.client, "HTTPSConnection") as https, patch.object(r.socket, "create_connection") as connect, \
                patch.object(r.ssl, "create_default_context") as context:
            https.return_value.getresponse.side_effect = responses
            worker.verify_administrator_https()
            self.assertEqual([call.args[0] for call in connect.call_args_list],
                             [("127.0.0.1", 8081), ("127.0.0.1", 8081), (OPTIONS["publicIpv4"], 443)])
            self.assertEqual(context.return_value.wrap_socket.call_args.kwargs["server_hostname"], OPTIONS["domain"])

    def test_failure_after_switch_disables_service_and_does_not_stop_vpn(self):
        worker = self.worker()
        with self.assertRaisesRegex(r.InstallError, "HTTPS_READINESS"):
            with worker.sni_routing(IMAGE):
                r.fail("HTTPS_READINESS")
        commands = [args for args, _ in self.commands]
        self.assertIn(["systemctl", "disable", "--now", r.SNI_UNIT.name], commands)
        self.assertFalse(any(cmd[:2] in (["docker", "stop"], ["docker", "rm"]) for cmd in commands))
        self.assertNotIn(["systemctl", "enable", r.SNI_UNIT.name], commands)

    def test_cleanup_refuses_to_delete_foreign_table(self):
        def command(args, **kwargs):
            if args == ["nft", "list", "tables"]:
                return b"table ip meetspace_sni\n"
            self.assertEqual(args[:5], ["nft", "list", "chain", "ip", "meetspace_sni"])
            r.fail(kwargs["code"])
        with patch.object(r, "run", side_effect=command):
            self.rejected("SNI_ROLLBACK_FAILED", r.sni_cleanup, JOB)


if __name__ == "__main__":
    unittest.main()
