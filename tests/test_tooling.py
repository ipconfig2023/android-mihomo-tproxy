#!/usr/bin/env python3
"""Host-side tests for the Python configuration/build tooling.

Run from the repository root:
    python -m pip install pyyaml
    python -m unittest discover -s tests -p 'test_*.py' -v
"""
from __future__ import annotations

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "scripts"
try:
    import yaml
except ImportError:  # pragma: no cover
    yaml = None


def run(args, **kw):
    return subprocess.run(args, text=True, capture_output=True, **kw)


class RenderConfigTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def render(self, *args):
        return run([sys.executable, str(SCRIPTS / "render-config.py"), *args, "--out-dir", str(self.out)])

    def test_http_rejected_by_default(self):
        r = self.render("--subscription-url", "http://insecure.example/sub?token=DUMMY")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("must use HTTPS", r.stdout + r.stderr)
        self.assertFalse((self.out / "runtime.yaml").exists())

    def test_explicit_http_escape_hatch_is_local_only(self):
        r = self.render("--allow-http", "--subscription-url", "http://127.0.0.1:1/sub?token=DUMMY")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue((self.out / "runtime.yaml").is_file())

    @unittest.skipIf(yaml is None, "PyYAML not installed")
    def test_dual_provider_auto_selection_and_fixed_ports(self):
        r = self.render(
            "--subscription-url", "https://a.example/sub?token=DUMMY_A",
            "--subscription-url-2", "https://b.example/sub?token=DUMMY_B",
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertNotIn("DUMMY_A", r.stdout + r.stderr)
        self.assertNotIn("DUMMY_B", r.stdout + r.stderr)
        rendered = (self.out / "runtime.yaml").read_text(encoding="utf-8")
        self.assertTrue(rendered.startswith("# tproxy-runtime: generated-by-render-config-v1\n"))
        cfg = yaml.safe_load(rendered)
        self.assertEqual(list(cfg["proxy-providers"]), ["ovo", "mj"])
        self.assertEqual({p["interval"] for p in cfg["proxy-providers"].values()}, {86400})
        self.assertEqual({p["proxy"] for p in cfg["proxy-providers"].values()}, {"DIRECT"})
        self.assertEqual({p["health-check"]["enable"] for p in cfg["proxy-providers"].values()}, {True})
        self.assertEqual({p["health-check"]["interval"] for p in cfg["proxy-providers"].values()}, {600})
        self.assertIs(cfg["tun"]["enable"], False)
        self.assertEqual(cfg["tproxy-port"], 7893)
        self.assertEqual(cfg["mixed-port"], 7890)
        self.assertEqual(cfg["dns"]["listen"], "127.0.0.1:1053")
        self.assertEqual(cfg["external-controller"], "127.0.0.1:19093")
        self.assertEqual(cfg["mode"], "rule")
        self.assertEqual(cfg["proxy-groups"][0]["proxies"][0], "♻️ 自动选择")
        self.assertEqual(set(cfg["proxy-groups"][0]["use"]), {"ovo", "mj"})
        groups = {g["name"]: g for g in cfg["proxy-groups"]}
        self.assertEqual(groups["♻️ 自动选择"]["interval"], 600)
        self.assertEqual(groups["♻️ 自动选择"]["tolerance"], 100)
        self.assertIs(groups["♻️ 自动选择"]["lazy"], False)
        self.assertEqual(groups["🚥 故障转移"]["interval"], 300)
        self.assertIs(groups["🚥 故障转移"]["lazy"], True)
        self.assertEqual(groups["🎛 负载均衡"]["interval"], 900)
        self.assertIs(groups["🎛 负载均衡"]["lazy"], True)
        ai = groups["🤖 人工智能"]
        self.assertEqual(ai["type"], "url-test")
        self.assertEqual(ai["interval"], 600)
        self.assertIn("新加坡", ai["filter"])
        self.assertIn("日本", ai["filter"])
        self.assertNotIn("香港", ai["filter"])
        self.assertNotIn("HK", ai["filter"])
        secret = (self.out / "secret").read_text(encoding="utf-8")
        self.assertEqual(len(secret), 32)
        self.assertEqual(cfg["secret"], secret)

    @unittest.skipIf(yaml is None, "PyYAML not installed")
    def test_second_provider_optional(self):
        r = self.render("--subscription-url", "https://a.example/sub?token=DUMMY_A")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        cfg = yaml.safe_load((self.out / "runtime.yaml").read_text(encoding="utf-8"))
        self.assertEqual(list(cfg["proxy-providers"]), ["ovo"])
        for group in cfg["proxy-groups"]:
            self.assertNotIn("mj", group.get("use", []))

    def test_placeholder_rejected(self):
        r = self.render("--subscription-url", "https://your-airport.example/sub?token=YOUR_SUBSCRIPTION_TOKEN")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("placeholder", r.stdout + r.stderr)

    def test_api_secret_must_be_32_hex_characters(self):
        base = ("--subscription-url", "https://a.example/sub?token=DUMMY_A")
        for bad in ("short", "z" * 32, "abc123!@#abc123!@#abc123!@#abc123"):
            r = self.render(*base, "--secret", bad)
            self.assertNotEqual(r.returncode, 0, bad)
            self.assertIn("32 hexadecimal", r.stdout + r.stderr)
        r = self.render(*base, "--secret", "A1B2C3D4E5F60718293A4B5C6D7E8F90")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class BuildHardeningTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        # 10 MiB is the minimum accepted by build_module.py. Content is not executed.
        self.fake = self.dir / "fake-mihomo"
        self.fake.write_bytes(b"\0" * (10 * 1024 * 1024))
        self.sha = hashlib.sha256(self.fake.read_bytes()).hexdigest()

    def tearDown(self):
        self.tmp.cleanup()

    def build(self, *args):
        return run([sys.executable, str(SCRIPTS / "build_module.py"), *args])

    def test_unknown_version_without_sha_is_rejected(self):
        r = self.build("--mihomo", str(self.fake), "--version", "v9.9.9", "--output", str(self.dir / "x.zip"))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("--sha256 is required", r.stdout + r.stderr)
        self.assertFalse((self.dir / "x.zip").exists())

    def test_wrong_sha_is_rejected(self):
        r = self.build("--mihomo", str(self.fake), "--version", "v9.9.9", "--sha256", "0" * 64, "--output", str(self.dir / "x.zip"))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SHA-256 mismatch", r.stdout + r.stderr)

    def test_matching_sha_for_any_version_builds_and_zip_has_no_runtime_secrets(self):
        out = self.dir / "x.zip"
        r = self.build("--mihomo", str(self.fake), "--version", "v9.9.9", "--sha256", self.sha, "--output", str(out))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        with zipfile.ZipFile(out) as z:
            self.assertIsNone(z.testzip())
            names = set(z.namelist())
            for required in ("module.prop", "service.sh", "ctl.sh", "lib.sh", "redact.awk", "uninstall.sh", "bin/mihomo"):
                self.assertIn(required, names)
            for forbidden in names:
                self.assertNotIn("runtime.yaml", forbidden)
                self.assertNotIn("secret", forbidden)
                self.assertNotIn("provider", forbidden)

    def test_default_version_wrong_binary_is_rejected(self):
        r = self.build("--mihomo", str(self.fake), "--output", str(self.dir / "x.zip"))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("SHA-256 mismatch", r.stdout + r.stderr)


class StaticSecurityAssertions(unittest.TestCase):
    def read(self, name):
        return (ROOT / name).read_text(encoding="utf-8")

    def test_status_never_embeds_secret_field(self):
        ctl = self.read("module/ctl.sh")
        self.assertNotIn('"secret":"%s"', ctl)
        self.assertNotIn("get-api-secret)", ctl)
        self.assertIn("mihomo_api_proxy", ctl)
        self.assertIn("allowlisted", ctl)
        self.assertIn("apiSecretConfigured", ctl)

    def test_runtime_files_never_edited_with_sed(self):
        for name in ("module/lib.sh", "module/ctl.sh", "module/service.sh", "module/uninstall.sh"):
            self.assertNotIn("sed -i", self.read(name), name)

    def test_no_hardcoded_interface_in_iw_fallback(self):
        lib = self.read("module/lib.sh")
        for line in lib.splitlines():
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            self.assertNotIn("iw dev wlan0", stripped)

    def test_traps_cover_exit_term_int_hup(self):
        service = self.read("module/service.sh")
        for sig in ("EXIT", "TERM", "INT", "HUP"):
            self.assertIn("trap 'cleanup %s' %s" % (sig, sig), service)

    def test_ipv6_and_hotspot_limitations_are_explicit(self):
        ctl = self.read("module/ctl.sh")
        docs = self.read("docs/ROUTING.md")
        self.assertIn("ipv6Policy", ctl)
        self.assertIn("hotspotClients", ctl)
        self.assertIn("热点", docs)
        self.assertIn("REJECT", docs)

    def test_secret_is_hex_and_redactor_is_literal(self):
        render = self.read("scripts/render-config.py")
        redact = self.read("module/redact.awk")
        self.assertIn("[0-9a-fA-F]{32}", render)
        self.assertIn("index(rest, secret)", redact)
        self.assertNotIn('gsub(secret,', redact)

    def test_runtime_requires_renderer_provenance_marker(self):
        self.assertIn("RUNTIME_MARKER", self.read("module/lib.sh"))
        self.assertIn("generated-by-render-config-v1", self.read("scripts/render-config.py"))

    def test_api_gateway_has_no_raw_credential_dumps_and_filters_output(self):
        lib = self.read("module/lib.sh")
        gateway = lib[lib.index("mihomo_api_proxy()"):lib.index("preflight_runtime()")]
        self.assertNotIn("configs) _path", gateway)
        self.assertNotIn("proxies) _path", gateway)
        self.assertNotIn("providers) _path", gateway)
        for op in ("version) _path", "rules) _path", "connections) _path", "refresh)"):
            self.assertIn(op, gateway)
        self.assertIn("sanitize_api_output", gateway)
        self.assertIn('"[REDACTED]"', lib)

    def test_config_readers_are_redacted(self):
        ctl = self.read("module/ctl.sh")
        self.assertIn("redact_config_output < \"$f\"", ctl)
        self.assertIn("redact_stream < \"$PROFILES_DIR/index.json\"", ctl)
        self.assertIn("redact_config_output < \"$RUNDIR/test.out\"", ctl)

    def test_controller_ui_uses_only_safe_backend_commands(self):
        java = self.read("controller-app/app/src/main/java/dev/tproxy/controller/MainActivity.java")
        for command in ("ui-status", "get-packages whitelist", "ui-set-whitelist", "mode "):
            self.assertIn(command, java)
        self.assertNotIn("get-api-secret", java)
        self.assertNotIn("/configs", java)
        self.assertNotIn("/proxies", java)
        self.assertIn("searchInput", java)
        self.assertIn("onlySelectedBox", java)
        ctl = self.read("module/ctl.sh")
        for command in ("ui-status)", "mode)", "ui-set-whitelist)"):
            self.assertIn(command, ctl)
        lib = self.read("module/lib.sh")
        self.assertIn("/proxies/GLOBAL", lib)


if __name__ == "__main__":
    unittest.main(verbosity=2)
