#!/usr/bin/env python3
"""Host-side tests for the Python configuration/build tooling.

Run from the repository root:
    python -m pip install pyyaml
    python -m unittest discover -s tests -p 'test_*.py' -v
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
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
        for name in ("ovo", "mj"):
            self.assertIs(cfg["proxy-providers"][name]["health-check"]["enable"], True)
            self.assertEqual(cfg["proxy-providers"][name]["health-check"]["interval"], 300)
        self.assertIs(cfg["tun"]["enable"], False)
        self.assertEqual(cfg["tproxy-port"], 7893)
        self.assertEqual(cfg["mixed-port"], 7890)
        self.assertEqual(cfg["dns"]["listen"], "127.0.0.1:1053")
        self.assertEqual(cfg["external-controller"], "127.0.0.1:19093")
        self.assertEqual(cfg["mode"], "rule")
        self.assertEqual(cfg["find-process-mode"], "off", "YAML must keep the string off, not boolean false")
        self.assertEqual(cfg["proxy-groups"][0]["proxies"][0], "⚡ 低延迟自动")
        self.assertEqual(cfg["proxy-groups"][0]["proxies"][1], "♻️ 稳定回退")
        self.assertIs(cfg["proxy-groups"][0]["include-all-providers"], True)
        self.assertNotIn("use", cfg["proxy-groups"][0])
        groups = {g["name"]: g for g in cfg["proxy-groups"]}
        auto = groups["♻️ 稳定回退"]
        self.assertEqual(auto["type"], "fallback")
        self.assertIs(auto["include-all-providers"], True)
        self.assertNotIn("use", auto)
        self.assertNotIn("filter", auto, "filtering belongs to provider clones so unfiltered fallback is always present")
        self.assertEqual(auto["interval"], 300)
        self.assertEqual((auto["timeout"], auto["max-failed-times"]), (5000, 3))
        self.assertIs(auto["lazy"], True)
        self.assertEqual(auto["url"], "https://www.gstatic.com/generate_204")
        fast = groups["⚡ 低延迟自动"]
        self.assertEqual(fast["type"], "url-test")
        self.assertIs(fast["include-all-providers"], True)
        self.assertNotIn("use", fast)
        self.assertEqual((fast["url"], fast["interval"], fast["tolerance"], fast["timeout"], fast["max-failed-times"], fast["lazy"]), ("https://www.gstatic.com/generate_204", 300, 80, 5000, 3, False))
        self.assertEqual(groups["🚥 故障转移"]["interval"], 300)
        self.assertIs(groups["🚥 故障转移"]["lazy"], True)
        self.assertEqual(groups["🎛 负载均衡"]["interval"], 900)
        self.assertIs(groups["🎛 负载均衡"]["lazy"], True)
        ai = groups["🤖 人工智能"]
        self.assertEqual(ai["type"], "fallback")
        self.assertEqual(ai["proxies"], ["🧠 AI候选", "⚡ 低延迟自动"])
        inner_ai = groups["🧠 AI候选"]
        self.assertEqual((inner_ai["type"], inner_ai["include-all-providers"], inner_ai["empty-fallback"]), ("url-test", True, "REJECT"))
        self.assertIn("filter", inner_ai)
        self.assertEqual(ai["interval"], 300)
        self.assertIs(ai["lazy"], True)
        self.assertEqual((ai["timeout"], ai["max-failed-times"]), (5000, 3))
        # Filters must be broad/generic, containing neither complete author
        # node names nor an airport-specific exact match.
        providers = cfg["proxy-providers"]
        self.assertEqual(set(providers), {"ovo", "mj"})
        stable_patterns = []
        ai_patterns = [inner_ai["filter"]]
        for pattern in stable_patterns + ai_patterns:
            for personal_name in ("新加坡1X-Reality", "香港WAP-优化", "美国LA-优化-GPT", "英国-优化-GPT"):
                self.assertNotIn(personal_name, pattern)
        for pattern in ai_patterns:
            for region in ("新加坡", "日本", "台湾", "美国", "英国", "德国", "加拿大", "韩国", "SG", "JP", "US", "UK"):
                self.assertIn(region, pattern)
            for forbidden in ("香港", "HK", "HY2"):
                self.assertNotIn(forbidden, pattern)
        for pattern in stable_patterns + ai_patterns:
            for keyword in ("优化", "GPT", "Reality", "Vless", "Vmess"):
                self.assertIn(keyword, pattern)
        secret = (self.out / "secret").read_text(encoding="utf-8")
        self.assertEqual(len(secret), 32)
        self.assertEqual(cfg["secret"], secret)

    @unittest.skipIf(yaml is None, "PyYAML not installed")
    def test_generic_filters_match_other_airports_and_empty_fails_closed(self):
        template = yaml.safe_load((ROOT / "config/runtime.example.yaml").read_text(encoding="utf-8"))
        groups = {g["name"]: g for g in template["proxy-groups"]}
        providers = template["proxy-providers"]
        self.assertEqual(set(providers), {"ovo", "mj"})
        ai = groups["🤖 人工智能"]
        inner = groups["🧠 AI候选"]
        ai_rx = re.compile(inner["filter"])
        self.assertEqual(ai["type"], "fallback")
        self.assertEqual(ai["proxies"], ["🧠 AI候选", "⚡ 低延迟自动"])
        self.assertEqual(inner["type"], "url-test")
        self.assertIs(inner["include-all-providers"], True)
        self.assertEqual(inner["empty-fallback"], "REJECT")
        self.assertNotIn("use", inner)
        # Keyword filters are only a candidate pool and never proof of quality.
        self.assertEqual(groups["⚡ 低延迟自动"]["type"], "url-test")
        self.assertNotIn("filter", groups["⚡ 低延迟自动"])
        self.assertNotIn("filter", groups["♻️ 稳定回退"])
        self.assertIs(groups["⚡ 低延迟自动"]["include-all-providers"], True)
        self.assertIs(groups["♻️ 稳定回退"]["include-all-providers"], True)
        for name in ("新加坡-优化-GPT", "日本JP-Reality", "US-LA-优化", "伦敦-Vless", "GPT-新加坡"):
            self.assertIsNotNone(ai_rx.search(name), name)
        for name in ("RandomNode-01", "香港HK-HY2", "新加坡SG-HY2", "日本JP-A", "AnyTLS-Unknown"):
            self.assertIsNone(ai_rx.search(name), name)
        for provider in providers.values():
            self.assertNotIn("filter", provider)
        self.assertIs(providers["ovo"]["health-check"]["enable"], True)
        self.assertEqual(providers["ovo"]["health-check"]["interval"], 300)
        # No group reference cycles (walking nested groups must terminate).
        def visit(name, stack):
            self.assertNotIn(name, stack, "group reference cycle: " + " -> ".join(stack + [name]))
            group = groups.get(name)
            if not group:
                return
            for child in group.get("proxies", []):
                if isinstance(child, str) and child in groups:
                    visit(child, stack + [name])
        for name in groups:
            visit(name, [])

    @unittest.skipIf(yaml is None, "PyYAML not installed")
    def test_second_provider_optional(self):
        r = self.render("--subscription-url", "https://a.example/sub?token=DUMMY_A")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        cfg = yaml.safe_load((self.out / "runtime.yaml").read_text(encoding="utf-8"))
        self.assertEqual(list(cfg["proxy-providers"]), ["ovo"])
        expanded = {"🔰 节点选择", "⚡ 低延迟自动", "♻️ 稳定回退", "🚥 故障转移", "🎛 负载均衡", "🧠 AI候选"}
        for group in cfg["proxy-groups"]:
            self.assertTrue(all(not name.startswith("mj") for name in group.get("use", [])))
            if group["name"] in expanded:
                self.assertIs(group["include-all-providers"], True)
        self.assertNotIn("include-all-providers", next(g for g in cfg["proxy-groups"] if g["name"] == "🎯 全球直连"))
        self.assertEqual(cfg["proxy-providers"]["ovo"]["override"]["additional-prefix"], "[ovo|ovo] ")
        if "mj" in cfg["proxy-providers"]:
            self.assertEqual(cfg["proxy-providers"]["mj"]["override"]["additional-prefix"], "[mj|mj] ")
        self.assertEqual(cfg["proxy-groups"][0]["proxies"][:2], ["⚡ 低延迟自动", "♻️ 稳定回退"])

    def test_placeholder_rejected(self):
        r = self.render("--subscription-url", "https://your-airport.example/sub?token=YOUR_SUBSCRIPTION_TOKEN")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("placeholder", r.stdout + r.stderr)

    def test_malformed_subscription_urls_rejected_without_echoing_token(self):
        bad_urls = [
            "https:///sub?token=TOP_SECRET",
            "https://?token=TOP_SECRET",
            "https://:443/sub?token=TOP_SECRET",
            "https://exa mple.com/sub?token=TOP_SECRET",
            "https://example.com/\tsub?token=TOP_SECRET",
            " https://example.com/sub?token=TOP_SECRET",
            "https://example.com/sub?token=TOP_SECRET\n",
            "https://exa\x1bmple.com/sub?token=TOP_SECRET",
            "https://example.com\\@evil.example/sub?token=TOP_SECRET",
            "https://-bad.example/sub?token=TOP_SECRET",
            "https://bad-.example/sub?token=TOP_SECRET",
            "https://bad..example/sub?token=TOP_SECRET",
            "https://bad_host.example/sub?token=TOP_SECRET",
            "https://127.0.0.999/sub?token=TOP_SECRET",
            "https://example.com:abc/sub?token=TOP_SECRET",
            "https://example.com:70000/sub?token=TOP_SECRET",
            "https://example.com:0/sub?token=TOP_SECRET",
            "https://example.com:/sub?token=TOP_SECRET",
            "https://[::1/sub?token=TOP_SECRET",
            "https://user:pass@example.com/sub?token=TOP_SECRET",
            "ftp://example.com/sub?token=TOP_SECRET",
            "https://example.com/\u200bsub?token=TOP_SECRET",
        ]
        for bad in bad_urls:
            with self.subTest(url=repr(bad)):
                r = self.render("--subscription-url", bad)
                self.assertNotEqual(r.returncode, 0)
                self.assertFalse((self.out / "runtime.yaml").exists())
                self.assertNotIn("TOP_SECRET", r.stdout + r.stderr)

    def test_valid_hostname_ipv4_ipv6_and_explicit_port_accepted(self):
        for good in (
            "https://sub.example.com:8443/path?token=DUMMY",
            "https://127.0.0.1:8443/path?token=DUMMY",
            "https://[::1]:8443/path?token=DUMMY",
            "https://xn--r8jz45g.xn--zckzah/path?token=DUMMY",
        ):
            with self.subTest(url=good):
                r = self.render("--subscription-url", good)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertNotIn("DUMMY", r.stdout + r.stderr)

    def test_python_and_awk_subscription_url_validators_agree_on_malformed_matrix(self):
        gawk = shutil.which("gawk")
        if not gawk:
            candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
            if candidate.is_file():
                gawk = str(candidate)
        if not gawk:
            self.skipTest("gawk unavailable for on-device URL validator test")
        bad_urls = [
            "https:///sub?token=SECRET1",
            "https://:443/sub?token=SECRET1",
            "https://user@example.com/sub?token=SECRET1",
            "https://:pass@example.com/sub?token=SECRET1",
            "https://user:@example.com/sub?token=SECRET1",
            "https://256.0.0.1/sub?token=SECRET1",
            "https://01.2.3.4/sub?token=SECRET1",
            "https://bad..example.com/sub?token=SECRET1",
            "https://bad_host.example.com/sub?token=SECRET1",
            "https://[gggg::1]/sub?token=SECRET1",
            "https://[2001:db8:::1]/sub?token=SECRET1",
            "https://example.com:abc/sub?token=SECRET1",
            "https://example.com:+443/sub?token=SECRET1",
            "https://example.com:0/sub?token=SECRET1",
            "https://example.com:65536/sub?token=SECRET1",
            "https://example.com:/sub?token=SECRET1",
            "https://example.com:443:444/sub?token=SECRET1",
            " https://example.com/sub?token=SECRET1",
            "https://example.com/sub?token=SECRET1 ",
            "https://example.com/sub?token=SECRET1\t",
            "https://example.com/sub?token=SECRET1\n",
            "https://example.com/sub?token=SECRET1\r\n",
            "https://example.com/sub\x00?token=SECRET1",
            "https://example.com/sub\x1f?token=SECRET1",
            "https://example.com/sub\x7f?token=SECRET1",
            "https://example.com\\@evil.example/sub?token=SECRET1",
            "https://example.com/a|b?token=SECRET1",
            "https://example.com/{token}?token=SECRET1",
            "https://example.com/path?token=%ZZ",
            "https://example.com/path?token=%2",
            "https://example.com/\u200bpath?token=SECRET1",
            "https://example.com/\u202epath?token=SECRET1",
            "https://example.com/\u2060path?token=SECRET1",
            "https://example.com/\ufeffpath?token=SECRET1",
            "https://例子.测试/path?token=SECRET1",
            "https://example.com/CHANGE_ME?token=SECRET1",
            "https://example.com/sub?token=YOUR_TOKEN_HERE",
            "https://example.com/sub?token=__SUBSCRIPTION_URL",
            "ftp://example.com/sub?token=SECRET1",
        ]
        for bad in bad_urls:
            with self.subTest(url=repr(bad)):
                # POSIX argv cannot carry NUL; the stdin-fed AWK validator
                # still has to reject that raw control byte.
                if "\x00" not in bad:
                    r = self.render("--subscription-url", bad)
                    self.assertNotEqual(r.returncode, 0, "Python validator accepted malformed URL")
                    self.assertNotIn("SECRET1", r.stdout + r.stderr)
                raw = bad.encode("utf-8", "surrogatepass")
                a = subprocess.run([gawk, "-f", str(ROOT / "module/urlvalidate.awk")], input=raw, capture_output=True)
                self.assertNotEqual(a.returncode, 0, "AWK validator accepted malformed URL: " + repr(bad))
                self.assertEqual(a.stdout, b"")
        for good in (
            "https://sub.example.com:8443/path?token=DUMMY%20OK",
            "https://127.0.0.1:65535/path?token=DUMMY",
            "https://[::1]:8443/path?token=DUMMY",
            "https://[2001:db8::1]/path?token=DUMMY",
            "https://xn--r8jz45g.xn--zckzah/path?token=DUMMY",
            "https://EXAMPLE.COM./path?token=DUMMY",
        ):
            with self.subTest(good=good):
                r = self.render("--subscription-url", good)
                self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
                self.assertNotIn("DUMMY", r.stdout + r.stderr)
                a = subprocess.run([gawk, "-f", str(ROOT / "module/urlvalidate.awk")], input=good.encode("ascii"), capture_output=True)
                self.assertEqual(a.returncode, 0, "AWK validator rejected valid URL: " + good)
                self.assertEqual(a.stdout, b"")
                (self.out / "runtime.yaml").unlink()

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

    def test_api_gateway_is_strict_projection_and_hides_secret_from_argv(self):
        lib = self.read("module/lib.sh")
        gateway = lib[lib.index("mihomo_api_proxy()"):lib.index("preflight_runtime()")]
        for forbidden in ("configs)", "proxies)", "providers)", "rules)", "connections)"):
            self.assertNotIn(forbidden + " _path", gateway)
        for op in ("version) _path", "close-connections)", "refresh)"):
            self.assertIn(op, gateway)
        self.assertIn("emit_version_allowlist", gateway)
        self.assertNotIn("sanitize_api_output", lib)
        self.assertNotIn('-H "Authorization: Bearer $_sec"', lib)
        self.assertIn("--config", gateway)
        self.assertIn("mihomo_curl_auth_config", lib)
        refresh = self.read("scripts/refresh_sub.sh")
        self.assertIn('--config "$AUTH_CFG"', refresh)
        self.assertNotIn('Bearer $SEC', refresh)
        self.assertIn("trap 'rm -f \"$AUTH_CFG\"'", refresh)

    def test_config_readers_return_metadata_only(self):
        ctl = self.read("module/ctl.sh")
        self.assertNotIn("redact_config_output", ctl)
        self.assertNotIn("redact_stream < \"$PROFILES_DIR/index.json\"", ctl)
        for key in ('"profile":"%s","kind":"%s","bytes":%d,"sha256":"%s"', '"uuid":"%s","bytes":%d,"sha256":"%s"'):
            self.assertIn(key, ctl)
        self.assertIn('"ok":true,"exitCode":0', ctl)
        self.assertIn('"ok":false,"exitCode":%d', ctl)
        self.assertIn("Enumerating validated directory IDs", ctl)

    def test_save_profiles_is_removed(self):
        ctl = self.read("module/ctl.sh")
        self.assertNotIn("save-profiles)", ctl)
        self.assertNotIn("save-profiles|", ctl)
        self.assertNotIn("index.json.tmp", ctl)
        self.assertIn("Do not return index.json", ctl)

    def test_log_redactor_fails_closed_without_busybox(self):
        lib = self.read("module/lib.sh")
        fn = lib[lib.index("redact_stream()"):lib.index("redact_text()")]
        self.assertIn("refusing output", fn)
        self.assertIn("return 1", fn)
        self.assertNotIn("sed -E", fn)
        self.assertIn("return $?", fn)

    def test_controller_exemption_merges_new_and_legacy_packages(self):
        lib = self.read("module/lib.sh")
        self.assertIn('APP_PKGS="${TPROXY_APP_PKGS:-dev.tproxy.controller io.github.igngserver.tproxymeta}"', lib)
        self.assertIn("resolve_app_uids()", lib)
        for old in ("--uid-owner \"$OWN_UID\"", "resolve_uid \"$APP_PKG\""):
            self.assertNotIn(old, lib)
        self.assertEqual(lib.count('for u in $OWN_UIDS; do'), 3)

    def test_release_signing_is_not_debug_and_ci_verifies_fingerprint(self):
        gradle = self.read("controller-app/app/build.gradle")
        self.assertNotIn("signingConfigs.debug", gradle)
        self.assertIn("TPROXY_RELEASE_STORE_FILE", gradle)
        self.assertIn("if (hasReleaseSigning)", gradle)
        verify = self.read("controller-app/scripts/verify-release.sh")
        workflow = self.read("controller-app/ci/controller-release.yml")
        fingerprint = "5367d369d1ef5ecd2bba341dbbc5db9fa78a81bedfd6900fe22f5e23ade2cfc2"
        self.assertIn(fingerprint, verify)
        self.assertIn(fingerprint, workflow)
        self.assertIn("verify --verbose --print-certs", workflow)
        self.assertIn("APKSIGNER", workflow)
        self.assertIn("sha256sum", workflow)
        self.assertIn("secrets.TPROXY_RELEASE_KEYSTORE_BASE64", workflow)
        self.assertNotIn("storePassword '", gradle)

    def test_controller_mode_result_jvm_regressions(self):
        javac = shutil.which("javac")
        java = shutil.which("java")
        if not javac or not java:
            self.skipTest("JDK not available for ModeResult JVM regression")
        with tempfile.TemporaryDirectory(prefix="tproxy-controller-test-") as tmp:
            subprocess.run([
                javac, "-encoding", "UTF-8", "-d", tmp,
                str(ROOT / "controller-app/app/src/main/java/dev/tproxy/controller/ModeResult.java"),
                str(ROOT / "tests/controller/ModeResultTest.java"),
            ], check=True, capture_output=True, text=True)
            run = subprocess.run([java, "-cp", tmp, "dev.tproxy.controller.ModeResultTest"], check=True, capture_output=True, text=True)
            self.assertIn("ModeResultTest: 15 assertions passed", run.stdout)

    def test_controller_probe_status_jvm_boundaries(self):
        javac = shutil.which("javac")
        java = shutil.which("java")
        if not javac or not java:
            self.skipTest("JDK not available for ProbeStatus JVM regression")
        with tempfile.TemporaryDirectory(prefix="tproxy-probe-test-") as tmp:
            subprocess.run([
                javac, "-encoding", "UTF-8", "-d", tmp,
                str(ROOT / "controller-app/app/src/main/java/dev/tproxy/controller/ProbeStatus.java"),
                str(ROOT / "tests/controller/ProbeStatusTest.java"),
            ], check=True, capture_output=True, text=True)
            run = subprocess.run([java, "-cp", tmp, "dev.tproxy.controller.ProbeStatusTest"], check=True, capture_output=True, text=True)
            self.assertIn("ProbeStatusTest: 26 assertions passed", run.stdout)

    def test_controller_ui_uses_only_safe_backend_commands(self):
        java = self.read("controller-app/app/src/main/java/dev/tproxy/controller/MainActivity.java")
        for command in ("ui-status", "ui-nodes", "ui-select-node", "airports-list", "airport-add", "airport-delete", "airport-refresh", "get-packages whitelist", "ui-set-whitelist", "mode "):
            self.assertIn(command, java)
        self.assertNotIn("get-api-secret", java)
        self.assertNotIn("/configs", java)
        self.assertNotIn("/proxies", java)
        self.assertIn("searchInput", java)
        self.assertIn("onlySelectedBox", java)
        ctl = self.read("module/ctl.sh")
        for command in ("ui-status)", "mode)", "ui-set-whitelist)"):
            self.assertIn(command, ctl)
        self.assertIn("ui-nodes)", ctl)
        self.assertIn("ui-select-node)", ctl)
        self.assertIn('mihomo_api_request PUT "/proxies/%F0%9F%94%B0%20%E8%8A%82%E7%82%B9%E9%80%89%E6%8B%A9"', ctl)
        self.assertIn('IFS= read -r _ui_node', ctl)
        self.assertIn('mihomo_api_request DELETE /connections', ctl)
        for command in ("airports-list)", "airport-add)", "airport-delete)", "airport-refresh)"):
            self.assertIn(command, ctl)
        self.assertIn('. "$MODDIR/airports.sh"', ctl)
        lib = self.read("module/lib.sh")
        self.assertIn("/proxies/GLOBAL", lib)
        self.assertIn("mihomo_nodes_snapshot()", lib)
        self.assertIn("nodes.awk", lib)
        for marker in ("showAllNodesDialog", "renderNodeCard", "全部节点", "当前节点", "delayColor", "region_of"):
            self.assertIn(marker, java + self.read("module/nodes.awk"))
        for marker in ("showAirportsDialog", "showAddAirportDialog", "performAirportRefreshAll", "全部更新并检测", "订阅链接已隐藏"):
            self.assertIn(marker, java)
        # Compact UI removes redundant subtitle/hint copy; running indicator is a
        # separate green breathing dot driven by a finite-lifecycle animator.
        for removed_copy in ("mihomo · Root 本地控制", "直连网络", "仅白名单应用", "所有应用走代理", "分应用代理模式下仅勾选的应用进入代理"):
            self.assertNotIn(removed_copy, java)
        for breath_marker in ("BREATH_GREEN", "#22C55E", "ValueAnimator.ofFloat", "ValueAnimator.REVERSE", "ValueAnimator.INFINITE", "startStatusBreath", "stopStatusBreath", "statusDot.setAlpha", "statusDot.setScaleX"):
            self.assertIn(breath_marker, java)
        self.assertIn("stopStatusBreath()", java[java.index("protected void onPause()"):java.index("protected void onDestroy()")])
        # White + royal-blue theme regression markers.
        for color in ("#FFFFFF", "#1D4ED8", "#12213A", "#E3EDFF"):
            self.assertIn(color, java)
        self.assertIn('BG = Color.parseColor("#FFFFFF")', java)
        self.assertIn('CARD_DARK = Color.parseColor("#FFFFFF")', java)
        self.assertNotIn("#F4F7FC", java)
        self.assertNotIn("#F7FAFF", java)
        theme = self.read("controller-app/app/src/main/res/values/styles.xml")
        self.assertIn("Theme.Material.Light.NoActionBar", theme)
        self.assertIn("windowLightStatusBar\">true", theme)
        self.assertIn('windowBackground">#FFFFFF', theme)
        # The launcher icon stays installed, while the in-app page header shows
        # text only at the same 12sp size as the top-right status label.
        self.assertNotIn("R.drawable.ic_app", java)
        self.assertIn('textView("TProxy 控制台", 14, DANGER, true)', java)
        self.assertIn('textView("读取中…", 12, MUTED, true)', java)
        # Header sits slightly lower; status text has white background and no outline.
        self.assertIn("root.setPadding(dp(16), dp(36), dp(16), dp(10))", java)
        self.assertIn('setStatusIndicator("运行中", ACCENT, BREATH_GREEN, true)', java)
        self.assertIn("statusPill.setBackground(rounded(CARD, 20, CARD, 0))", java)
        self.assertIn("private void setStatusIndicator(String label, int textColor, int dotColor, boolean breathing)", java)
        # Left title is red at the same 14sp bold size as centered mode labels;
        # it is lowered independently while right status stays anchored on top.
        self.assertIn("header.setGravity(Gravity.TOP)", java)
        self.assertIn("titles.setPadding(0, dp(16), 0, 0)", java)
        self.assertIn("card.title = textView(title, 14, TEXT, true)", java)
        self.assertIn("card.title.setGravity(Gravity.CENTER)", java)
        self.assertIn("new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)", java)
        # All-nodes rows and the restore-auto action are interactive; target
        # names travel over stdin and only the built-in main selector changes.
        for selection_marker in ("performNodeSelect(n.name, false)", "addStrategyAction(strategies, dialog, snap.fast", "addStrategyAction(strategies, dialog, snap.auto", "addStrategyAction(strategies, dialog, snap.failover", 'runRoot(CTL + "ui-select-node", target + "\\n")', "⚡ 低延迟自动 · 原生 url-test，80ms 容差", "♻️ 稳定回退 · 原生 fallback，按顺序故障回退", "🛡 故障转移 · 当前节点失效才切换", "🔒 手动锁定", "strategyLabel", "按顺序故障回退", "URL测速"):
            self.assertIn(selection_marker, java)
        for guard_marker in ("if (!selectable(n))", "已禁止手动选择", "n.hasHistory", "当前不可用 · 有历史测速记录", "n.id.equals(snap.main.exitId)", "n.id.equals(snap.ai.exitId)", "TextView name = textView(n.name, 14, TEXT, true)", "ProbeStatus.state", "ProbeStatus.label", "测速失败/超时", "待测速", "个可用 / ", "renderAirportsEntry();"):
            self.assertIn(guard_marker, java)
        # All probe threshold decisions are centralized; UI code must not
        # maintain a separate hardcoded timeout or an unreachable label.
        ui_no_comments = "\n".join(line for line in java.splitlines() if not line.lstrip().startswith("//"))
        self.assertNotIn("5000", ui_no_comments)
        self.assertNotIn('"测速超时"', java)
        self.assertIn("static final int TIMEOUT_MS = 5000;", self.read("controller-app/app/src/main/java/dev/tproxy/controller/ProbeStatus.java"))
        # A successful refresh badge must not hide live provider counts.
        status_body = java[java.index("private String airportStatusText"):java.index("private TextView airportButton", java.index("private String airportStatusText"))]
        self.assertLess(status_body.index("ProviderStat p = providerStat"), status_body.index('if (chk != null) {'))
        self.assertIn('r.exitId = o.optString("exitId", "")', java)
        refresh_ui = java[java.index("private AirportCheck airportCheckFromResponse"):java.index("private void performAirportRefresh")]
        for stale in ("original", "stable", '"ai"'):
            self.assertNotIn(stale, refresh_ui)
        self.assertIn('j.optInt("refreshed", 0)', refresh_ui)
        self.assertIn('j.optInt("total", 0)', refresh_ui)
        self.assertIn('j.optBoolean("full", false)', refresh_ui)
        # No custom composite scoring is exposed or used for routing.
        for forbidden_scoring in ("综合分", "中位", "P95", "丢包/失败", "failRate", "consecutiveFailures", "weightedScore", "uselightgbm", "prefer-asn"):
            self.assertNotIn(forbidden_scoring, java)
        self.assertIn("节点已失效或不在主选择列表", ctl)
        self.assertIn("节点已失效或不在主选择列表", java)
        # Android toybox tr octal ranges corrupted '-'/'_'; json_escape must
        # use explicit AWK control-byte replacement and preserve punctuation.
        self.assertNotIn("tr '\\000-\\010", ctl)

    def test_airport_runtime_generator_supports_add_delete_and_keeps_original_fallback(self):
        gawk = shutil.which("gawk")
        if not gawk:
            candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
            if candidate.is_file():
                gawk = str(candidate)
        if not gawk:
            self.skipTest("gawk unavailable for runtime.awk test")
        secret = "0123456789abcdef0123456789abcdef"
        with tempfile.TemporaryDirectory(prefix="tproxy-airports-test-") as tmp:
            reg = Path(tmp) / "airports.tsv"
            secret_path = Path(tmp) / "secret"
            secret_path.write_text(secret, encoding="utf-8")
            os.chmod(secret_path, 0o600)
            reg.write_text(
                "ovo\tOVO 机场\thttps://a.example/sub?token=DUMMY_A\n"
                "mj\t魔戒机场\thttps://b.example/sub?token=DUMMY_B\n"
                "air1\t新机场\thttps://c.example/sub?token=DUMMY_C\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                [gawk, "-v", "secret_file=" + secret_path.as_posix(), "-f", str(ROOT / "module/runtime.awk"), str(reg), str(ROOT / "module/runtime.static.yaml")],
                capture_output=True, text=True, encoding="utf-8", check=True,
            )
        text = result.stdout
        if yaml is None:
            self.skipTest("PyYAML unavailable")
        cfg = yaml.safe_load(text)
        self.assertTrue(text.startswith("# tproxy-runtime: generated-by-render-config-v1\n"))
        self.assertEqual(cfg["secret"], secret)
        self.assertEqual(cfg["find-process-mode"], "off")
        self.assertEqual(list(cfg["proxy-providers"]), ["ovo", "mj", "air1"])
        groups = {g["name"]: g for g in cfg["proxy-groups"]}
        expanded = {"🔰 节点选择", "⚡ 低延迟自动", "♻️ 稳定回退", "🚥 故障转移", "🎛 负载均衡", "🧠 AI候选"}
        for name, group in groups.items():
            self.assertNotIn("use", group)
            if name not in expanded:
                self.assertNotIn("include-all-providers", group)
                continue
            self.assertIs(group["include-all-providers"], True)
            self.assertIs(group["include-all-proxies"], False)
        self.assertEqual(groups["🤖 人工智能"]["proxies"], ["🧠 AI候选", "⚡ 低延迟自动"])
        self.assertEqual(cfg["proxy-providers"]["ovo"]["override"]["additional-prefix"], "[ovo|OVO 机场] ")
        self.assertEqual(cfg["proxy-providers"]["air1"]["override"]["additional-prefix"], "[air1|新机场] ")
        self.assertIs(groups["⚡ 低延迟自动"]["lazy"], False)
        for name in ("♻️ 稳定回退", "🚥 故障转移", "🧠 AI候选", "🤖 人工智能"):
            self.assertIs(groups[name]["lazy"], True)
        self.assertNotIn("filter", groups["♻️ 稳定回退"])
        self.assertNotIn("filter", groups["⚡ 低延迟自动"])
        self.assertEqual(groups["🧠 AI候选"]["empty-fallback"], "REJECT")
        self.assertIn("filter", groups["🧠 AI候选"])
        self.assertEqual(groups["🔰 节点选择"]["proxies"][:2], ["⚡ 低延迟自动", "♻️ 稳定回退"])
        fast = groups["⚡ 低延迟自动"]
        self.assertEqual(fast["type"], "url-test")
        self.assertEqual((fast["interval"], fast["tolerance"], fast["timeout"], fast["max-failed-times"], fast["lazy"]), (300, 80, 5000, 3, False))
        self.assertEqual(groups["♻️ 稳定回退"]["type"], "fallback")
        self.assertEqual((groups["♻️ 稳定回退"]["timeout"], groups["♻️ 稳定回退"]["max-failed-times"]), (5000, 3))
        self.assertEqual(groups["🚥 故障转移"]["type"], "fallback")
        self.assertEqual(groups["🤖 人工智能"]["type"], "fallback")
        self.assertEqual(cfg["proxy-providers"]["air1"]["url"], "https://c.example/sub?token=DUMMY_C")
        self.assertEqual(cfg["proxy-providers"]["air1"]["path"], "./air1_provider.yaml")
        # Removing an airport is just generating from a registry without it.
        with tempfile.TemporaryDirectory(prefix="tproxy-airports-delete-") as tmp:
            reg = Path(tmp) / "airports.tsv"
            secret_path = Path(tmp) / "secret"
            secret_path.write_text(secret, encoding="utf-8")
            os.chmod(secret_path, 0o600)
            reg.write_text("ovo\tOVO 机场\thttps://a.example/sub?token=DUMMY_A\n", encoding="utf-8")
            result2 = subprocess.run(
                [gawk, "-v", "secret_file=" + secret_path.as_posix(), "-f", str(ROOT / "module/runtime.awk"), str(reg), str(ROOT / "module/runtime.static.yaml")],
                capture_output=True, text=True, encoding="utf-8", check=True,
            )
        cfg2 = yaml.safe_load(result2.stdout)
        self.assertNotIn("mj", cfg2["proxy-providers"])
        groups2 = {g["name"]: g for g in cfg2["proxy-groups"]}
        self.assertEqual(list(cfg2["proxy-providers"]), ["ovo"])
        self.assertEqual(groups2["⚡ 低延迟自动"]["include-all-providers"], True)
        self.assertEqual(groups2["🤖 人工智能"]["proxies"], ["🧠 AI候选", "⚡ 低延迟自动"])
        self.assertEqual(groups2["🧠 AI候选"]["empty-fallback"], "REJECT")
        for name in ("ovo_stable", "ovo_ai"):
            self.assertNotIn(name, cfg2["proxy-providers"])
        airports = self.read("module/airports.sh")
        for marker in ("airport_add_from_stdin", "airport_delete", "airport_refresh", "airports_list_json"):
            self.assertIn(marker, airports)
        self.assertIn("airports_list_json", airports)
        self.assertIn("URLs never leave this root-only file", airports)
        self.assertIn("airports.rollback.$$", airports)
        self.assertNotIn('awk -v secret=', airports)
        self.assertIn('secret_file="$SECRET_FILE"', airports)
        self.assertIn('stat -c %a "$SECRET_FILE"', airports)
        runtime_awk = self.read("module/runtime.awk")
        self.assertIn("getline line < secret_file", runtime_awk)
        self.assertNotIn(" -v secret=", runtime_awk)
        self.assertIn("runtime.pre-airports.bak", airports)
        self.assertIn("cleanup_uninstall_airport_state", airports)
        self.assertIn("cleanup_uninstall_airport_state", self.read("module/uninstall.sh"))
        self.assertIn("urlvalidate.awk", airports)
        refresh_fn = airports[airports.index("airport_refresh()"):airports.index("airports_list_json()")]
        self.assertIn('_provider="$_rid"', refresh_fn)
        self.assertIn('mihomo_api_request PUT "/providers/proxies/$_provider"', refresh_fn)
        self.assertIn('"refreshed":%d,"total":1,"full":%s%s', refresh_fn)
        self.assertNotIn("for _kind in original stable ai", refresh_fn)
        self.assertNotIn("_stable", refresh_fn)
        self.assertNotIn('_ai"', refresh_fn)
        self.assertNotIn("_ai_", refresh_fn)
        self.assertNotIn("_stable_provider.yaml", airports)
        self.assertNotIn("_ai_provider.yaml", airports)
        lib_cleanup = self.read("module/lib.sh")
        for marker in ("tproxy_temp_register", "tproxy_temp_cleanup", "tproxy_install_cleanup_traps", "exit 129", "exit 130", "exit 143"):
            self.assertIn(marker, lib_cleanup)
        java = self.read("controller-app/app/src/main/java/dev/tproxy/controller/MainActivity.java")
        for result_label in ("全部成功", "部分成功", "全部失败"):
            self.assertIn(result_label, java)

    def test_runtime_prefix_uses_provider_id_when_display_names_collide(self):
        gawk = shutil.which("gawk")
        if not gawk:
            candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
            if candidate.is_file():
                gawk = str(candidate)
        if not gawk or yaml is None:
            self.skipTest("gawk and PyYAML required for runtime.awk prefix test")
        secret = "0123456789abcdef0123456789abcdef"
        with tempfile.TemporaryDirectory(prefix="tproxy-prefix-collision-") as tmp:
            reg = Path(tmp) / "airports.tsv"
            secret_path = Path(tmp) / "secret"
            secret_path.write_text(secret, encoding="utf-8")
            os.chmod(secret_path, 0o600)
            reg.write_text(
                "air1\t同名机场\thttps://a.example/sub\n"
                "air2\t同名机场\thttps://b.example/sub\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                [gawk, "-v", "secret_file=" + secret_path.as_posix(), "-f", str(ROOT / "module/runtime.awk"), str(reg), str(ROOT / "module/runtime.static.yaml")],
                capture_output=True, text=True, encoding="utf-8", check=True,
            )
        cfg = yaml.safe_load(result.stdout)
        providers = cfg["proxy-providers"]
        self.assertEqual(list(providers), ["air1", "air2"])
        self.assertEqual(providers["air1"]["override"]["additional-prefix"], "[air1|同名机场] ")
        self.assertEqual(providers["air2"]["override"]["additional-prefix"], "[air2|同名机场] ")
        for prefix in ("[air1|", "[air2|"):
            self.assertIn(prefix, result.stdout)
        self.assertNotIn("[ovo|", result.stdout)

    def test_airport_refresh_shell_runs_exactly_one_provider_put(self):
        bash = None
        for candidate in (Path(r"C:\Program Files\Git\bin\bash.exe"), Path(shutil.which("bash") or "")):
            if candidate.is_file():
                probe = subprocess.run([str(candidate), "--version"], capture_output=True)
                if probe.returncode == 0:
                    bash = str(candidate)
                    break
        if not bash:
            self.skipTest("bash unavailable for airport_refresh unit test")
        build = ROOT / "build"
        build.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="tproxy-refresh-unit-", dir=str(build)) as tmp:
            tmp_path = Path(tmp)
            rel = tmp_path.relative_to(ROOT).as_posix()
            (tmp_path / "airports.tsv").write_text("air1\t同名机场\thttps://a.example/sub\n", encoding="utf-8")
            script = r'''
set -u
MODDIR=module
DATADIR="$1"
TARGET="$2"
# airports.sh invokes "$BUSYBOX" awk ...; env forwards to awk in this host fixture.
BUSYBOX=env
json_escape() { printf '%s' "$1"; }
. "$MODDIR/airports.sh"
is_mihomo_running() { return 0; }
mihomo_api_request() {
  printf '%s %s\n' "$1" "$2" >> "$TPROXY_TEST_CALLS"
  [ "${TPROXY_TEST_RC:-0}" = "0" ]
}
sleep() { :; }
airport_refresh "$TARGET"
'''
            for mode, rc_expected in (("0", 0), ("1", 1)):
                calls = tmp_path / ("calls-" + mode + ".log")
                env = os.environ.copy()
                env.update({
                    "TPROXY_TEST_CALLS": rel + "/" + calls.name,
                    "TPROXY_TEST_RC": mode,
                    "PYTHONUTF8": "1",
                })
                result = subprocess.run([bash, "-c", script, "bash", rel, "air1"], cwd=str(ROOT), env=env, capture_output=True)
                self.assertEqual(result.returncode, rc_expected, result.stdout.decode("utf-8", "replace") + result.stderr.decode("utf-8", "replace"))
                payload = json.loads(result.stdout.decode("utf-8"))
                self.assertEqual(payload["id"], "air1")
                self.assertEqual((payload["total"], payload["full"]), (1, mode == "0"))
                self.assertEqual(payload["ok"], mode == "0")
                self.assertEqual(payload["refreshed"], 1 if mode == "0" else 0)
                self.assertFalse({"original", "stable", "ai"} & set(payload))
                called = calls.read_text(encoding="utf-8").splitlines()
                expected = ["PUT /providers/proxies/air1"] * (1 if mode == "0" else 3)
                self.assertEqual(called, expected)
                if mode == "1":
                    self.assertIn("error", payload)

    def test_ui_nodes_parser_outputs_only_allowlisted_fields(self):
        gawk = shutil.which("gawk")
        if not gawk:
            candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
            if candidate.is_file():
                gawk = str(candidate)
        if not gawk:
            self.skipTest("gawk unavailable for nodes.awk fixture test")
        groups_fixture = {
            "proxies": {
                "DIRECT": {"alive": True, "history": [], "type": "Direct"},
                "🔰 节点选择": {"all": ["♻️ 稳定回退"], "now": "♻️ 稳定回退", "type": "Selector"},
                "♻️ 稳定回退": {"all": ["[ovo|OVO 机场] 日本JP-HY2", "[ovo|OVO 机场] US洛杉矶2X-Reality电信用"], "now": "[ovo|OVO 机场] 日本JP-HY2", "type": "Fallback"},
                "🤖 人工智能": {"now": "[ovo|OVO 机场] US洛杉矶2X-Reality电信用", "type": "Fallback"},
            }
        }
        ovo = "[ovo|OVO 机场] "
        providers_fixture = {
            "providers": {
                "default": {"vehicleType": "Compatible", "proxies": [{"name": "SHOULD_NOT_OUTPUT", "type": "Vless", "alive": True}]},
                "ovo": {
                    "name": "ovo", "vehicleType": "HTTP",
                    "proxies": [
                        {"alive": True, "history": [{"delay": 100}, {"delay": 73}], "name": ovo + "日本JP-HY2", "type": "Hysteria2", "password": "LEAK_PASSWORD", "url": "vless://LEAK_URI"},
                        {"alive": False, "history": [{"delay": 0}], "name": ovo + "US洛杉矶2X-Reality电信用", "type": "Vless", "uuid": "LEAK_UUID", "secret": "LEAK_SECRET"},
                        {"alive": True, "history": [{"delay": 180}], "name": ovo + "香港-优化", "type": "Vmess", "token": "LEAK_TOKEN"},
                        {"alive": True, "history": [], "name": ovo + "新加坡-优化-GPT", "type": "Vmess"},
                        {"alive": False, "history": [], "name": ovo + "UnknownRegion", "type": "Trojan"},
                    ],
                },
                "air2": {
                    "name": "air2", "vehicleType": "HTTP",
                    "proxies": [{"alive": True, "history": [{"delay": 999}], "name": "[air2|同名机场] 日本JP-HY2", "type": "Hysteria2", "uuid": "LEAK_DUP"}],
                },
            }
        }
        with tempfile.TemporaryDirectory(prefix="tproxy-nodes-test-") as tmp:
            groups_path = Path(tmp) / "groups.json"
            providers_path = Path(tmp) / "providers.json"
            groups_path.write_text(json.dumps(groups_fixture, ensure_ascii=False), encoding="utf-8")
            providers_path.write_text(json.dumps(providers_fixture, ensure_ascii=False), encoding="utf-8")
            result = subprocess.run([gawk, "-f", str(ROOT / "module/nodes.awk"), str(groups_path), str(providers_path)], text=True, encoding="utf-8", capture_output=True, check=True)
        out = result.stdout
        data = json.loads(out)
        self.assertEqual(data["main"]["exit"], ovo + "日本JP-HY2")
        self.assertEqual(data["main"]["exitId"], "ovo:" + ovo + "日本JP-HY2")
        self.assertEqual((data["main"]["region"], data["main"]["delay"], data["main"]["alive"]), ("日本", 73, True))
        self.assertEqual(data["auto"]["exit"], ovo + "日本JP-HY2")
        self.assertEqual(data["auto"]["exitId"], "ovo:" + ovo + "日本JP-HY2")
        self.assertEqual((data["ai"]["exit"], data["ai"]["exitId"], data["ai"]["region"], data["ai"]["delay"], data["ai"]["alive"]), (ovo + "US洛杉矶2X-Reality电信用", "ovo:" + ovo + "US洛杉矶2X-Reality电信用", "美国", 0, False))
        rows = {n["id"]: n for n in data["nodes"]}
        self.assertEqual(len(rows), 6, "same name from two providers must remain two identities")
        self.assertEqual(rows["ovo:" + ovo + "日本JP-HY2"]["delay"], 73)
        self.assertEqual(rows["air2:[air2|同名机场] 日本JP-HY2"]["delay"], 999)
        self.assertEqual(rows["ovo:" + ovo + "香港-优化"]["region"], "香港")
        self.assertEqual(rows["ovo:" + ovo + "新加坡-优化-GPT"]["region"], "新加坡")
        self.assertEqual(rows["ovo:" + ovo + "UnknownRegion"]["region"], "其他")
        self.assertFalse(any("SHOULD_NOT_OUTPUT" in k for k in rows))
        for forbidden in ("LEAK_PASSWORD", "LEAK_URI", "LEAK_UUID", "LEAK_SECRET", "LEAK_TOKEN", "LEAK_DUP", "SHOULD_NOT_OUTPUT", "password", "uuid", "secret", "token", "vless://"):
            self.assertNotIn(forbidden, out)
        self.assertEqual(set(data["main"]), {"group", "selected", "exit", "exitId", "type", "region", "delay", "alive", "hasHistory"})
        self.assertEqual(set(rows["ovo:" + ovo + "日本JP-HY2"]), {"id", "provider", "name", "type", "region", "delay", "alive", "hasHistory"})

    def test_ui_nodes_handles_abnormal_names_empty_history_duplicates_missing_fields_and_large_pools(self):
        gawk = shutil.which("gawk")
        if not gawk:
            candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
            if candidate.is_file():
                gawk = str(candidate)
        if not gawk:
            self.skipTest("gawk unavailable for nodes.awk robustness test")
        groups = {"proxies": {
            "🔰 节点选择": {"type": "Selector", "now": "dup", "all": ["dup"]},
            "♻️ 稳定回退": {"type": "Fallback", "now": "empty-history-alive", "all": []},
            "🤖 人工智能": {"type": "Fallback", "now": "empty-history-dead", "all": []},
        }}
        weird = 'edge"quote\\slash\nline\ttab\bback\fform\x01controlz'
        nodes = [
            {"name": weird, "type": "Hysteria2", "alive": True, "history": []},
            {"name": "dup", "type": "Vless", "alive": True, "history": [{"delay": 12}]},
            {"name": "dup", "type": "Vless", "alive": True, "history": [{"delay": 999}]},
            {"name": "empty-history-alive", "type": "Hysteria2", "alive": True, "history": []},
            {"name": "empty-history-dead", "type": "Trojan", "alive": False, "history": []},
            {"name": "", "type": "Vless", "alive": True, "history": [{"delay": 20}]},
            {"type": "Trojan", "alive": True, "history": [{"delay": 30}]},
            {"name": "missing-type", "alive": True, "history": [{"delay": 40}]},
            {"name": "null-type", "type": None, "alive": True, "history": [{"delay": 50}]},
        ]
        providers = {"providers": {
            "ovo": {"vehicleType": "HTTP", "proxies": nodes},
            "mj": {"vehicleType": "HTTP", "proxies": [
                {"name": "dup", "type": "Vless", "alive": True, "history": [{"delay": 888}]},
                {"name": "dup", "type": "Vless", "alive": True, "history": [{"delay": 777}]},
            ]},
            "default": {"vehicleType": "Compatible", "proxies": [{"name": "not-real", "type": "Vless", "alive": True}]},
        }}
        with tempfile.TemporaryDirectory(prefix="tproxy-nodes-abnormal-") as tmp:
            gp = Path(tmp) / "groups.json"
            pp = Path(tmp) / "providers.json"
            gp.write_text(json.dumps(groups, ensure_ascii=False), encoding="utf-8")
            pp.write_text(json.dumps(providers, ensure_ascii=False), encoding="utf-8")
            result = subprocess.run([gawk, "-f", str(ROOT / "module/nodes.awk"), str(gp), str(pp)], capture_output=True, check=True)
        out = result.stdout
        # No raw C0/DEL bytes may survive in the serialized JSON. They must be
        # escaped as \\n/\\t/\\b/\\f/\\u00xx so every consumer can parse it.
        self.assertFalse(any(b < 0x20 or b == 0x7F for b in out.rstrip(b"\n")))
        data = json.loads(out.decode("utf-8"))
        rows = {n["id"]: n for n in data["nodes"]}
        self.assertEqual(set(rows), {"ovo:" + weird, "ovo:dup", "ovo:empty-history-alive", "ovo:empty-history-dead", "mj:dup"})
        parsed_weird = next(n for n in data["nodes"] if "edge\"quote" in n["name"])
        self.assertTrue(parsed_weird["name"].startswith('edge"quote\\slash\nline\ttab\bback\fform'))
        self.assertTrue(parsed_weird["name"].endswith("controlz"))
        self.assertEqual((parsed_weird["delay"], parsed_weird["alive"]), (-1, True))
        self.assertEqual(rows["ovo:dup"]["delay"], 12)
        self.assertEqual(rows["mj:dup"]["delay"], 888)
        self.assertEqual(data["main"]["exit"], "dup")
        # A colliding real wire name has no unambiguous provider owner. Fail
        # closed instead of borrowing the first provider's latency/type/alive.
        self.assertEqual(data["main"]["exitId"], "")
        self.assertEqual((data["main"]["type"], data["main"]["delay"], data["main"]["alive"]), ("", -1, False))
        self.assertEqual(data["auto"]["exit"], "empty-history-alive")
        self.assertEqual(data["auto"]["exitId"], "ovo:empty-history-alive")
        self.assertEqual((data["auto"]["delay"], data["auto"]["alive"]), (-1, True))
        self.assertEqual(data["ai"]["exit"], "empty-history-dead")
        self.assertEqual(data["ai"]["exitId"], "ovo:empty-history-dead")
        self.assertEqual((data["ai"]["delay"], data["ai"]["alive"]), (-1, False))
        self.assertNotIn("not-real", rows)
        self.assertNotIn("missing-type", rows)
        # Large pool: 1500 unique nodes must round-trip without truncation or corruption.
        count = 1500
        huge_nodes = [
            {"name": "pool-%04d" % i, "type": "Vless", "alive": True, "history": [{"delay": (i % 500) + 1}]}
            for i in range(count)
        ]
        groups2 = {"proxies": {
            "🔰 节点选择": {"type": "Selector", "now": "pool-0000"},
            "♻️ 稳定回退": {"type": "Fallback", "now": "pool-0001"},
            "🤖 人工智能": {"type": "Fallback", "now": "pool-0002"},
        }}
        providers2 = {"providers": {"ovo": {"vehicleType": "HTTP", "proxies": huge_nodes}}}
        with tempfile.TemporaryDirectory(prefix="tproxy-nodes-huge-") as tmp:
            gp = Path(tmp) / "groups.json"
            pp = Path(tmp) / "providers.json"
            gp.write_text(json.dumps(groups2, ensure_ascii=False), encoding="utf-8")
            pp.write_text(json.dumps(providers2, ensure_ascii=False), encoding="utf-8")
            result2 = subprocess.run([gawk, "-f", str(ROOT / "module/nodes.awk"), str(gp), str(pp)], capture_output=True, check=True)
        big = json.loads(result2.stdout.decode("utf-8"))
        self.assertEqual(len(big["nodes"]), count)
        self.assertEqual(len({n["name"] for n in big["nodes"]}), count)
        self.assertEqual(big["nodes"][0]["name"], "pool-0000")
        self.assertEqual(big["nodes"][-1]["name"], "pool-1499")
        self.assertEqual(big["providers"], [{"id": "ovo", "count": count, "alive": count}])
        self.assertEqual(big["main"]["exitId"], "ovo:pool-0000")
        self.assertEqual(big["ai"]["exitId"], "ovo:pool-0002")


if __name__ == "__main__":
    unittest.main(verbosity=2)
