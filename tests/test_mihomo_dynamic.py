#!/usr/bin/env python3
"""Dynamic regression tests against a real Mihomo binary.

Set MIHOMO_TEST_BIN to a v1.19.35 executable for the host OS.  The tests use
only loopback listeners and an isolated working directory; no real airport,
network destination or Android device is contacted.

The generated runtime is taken from module/runtime.awk.  For host execution
only bind/controller/probe endpoints are mapped to local ports, proxy rules
are replaced with a single MATCH rule, and health-check intervals are reduced
to one second.  Strategy types, filters, lazy flags, tolerance and
max-failed-times are kept as generated.
"""
from __future__ import annotations

import http.server
import json
import os
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
SECRET = "0123456789abcdef0123456789abcdef"
DISPLAY = "同名机场"
AI_GROUP = "🤖 人工智能"
AI_POOL = "🧠 AI候选"
FAST_GROUP = "⚡ 低延迟自动"
MAIN_GROUP = "🔰 节点选择"


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def _find_gawk():
    found = shutil.which("gawk")
    if found:
        return found
    candidate = Path(r"C:\Program Files\Git\usr\bin\gawk.exe")
    return str(candidate) if candidate.is_file() else None


def _find_mihomo():
    candidates = []
    if os.environ.get("MIHOMO_TEST_BIN"):
        candidates.append(Path(os.environ["MIHOMO_TEST_BIN"]))
    for name in ("mihomo", "mihomo.exe"):
        found = shutil.which(name)
        if found:
            candidates.append(Path(found))
    candidates.extend((ROOT / "module/bin/mihomo", ROOT / "tests/bin/mihomo"))
    for path in candidates:
        try:
            if path.is_file():
                r = subprocess.run([str(path), "-v"], capture_output=True, timeout=8)
                version = (r.stdout + r.stderr).decode("utf-8", "replace")
                if r.returncode == 0 and "v1.19.35" in version:
                    return str(path)
        except (OSError, subprocess.SubprocessError):
            continue
    return None


class _ProxyServer(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, index, state):
        self.index = index
        self.state = state
        super().__init__(("127.0.0.1", 0), _ProxyHandler)

    def handle_error(self, request, client_address):
        pass


class _ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        pass

    def _gate(self):
        state = self.server.state
        if state.get("delay"):
            time.sleep(state["delay"])
        if state.get("down"):
            self.send_response(502)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            return False
        return True

    def do_GET(self):
        if not self._gate():
            return
        if "generate_204" in self.path:
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            return
        body = ("via:%d %s" % (self.server.index, self.path)).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def do_HEAD(self):
        # Mihomo probes use HEAD and GET. This HTTP/1.0 fixture closes after
        # each response, so make that explicit for its Go HTTP client.
        if not self._gate():
            return
        if "generate_204" in self.path:
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", "0")
        self.send_header("Connection", "close")
        self.end_headers()

    def do_CONNECT(self):
        if not self._gate():
            return
        self.wfile.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
        self.wfile.flush()
        self.connection.settimeout(2)
        data = b""
        try:
            while b"\r\n\r\n" not in data and len(data) < 65536:
                chunk = self.connection.recv(4096)
                if not chunk:
                    break
                data += chunk
        except OSError:
            return
        if not data:
            return
        if b"generate_204" in data:
            header = b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"
            body = b""
        else:
            line = data.split(b"\r\n", 1)[0].decode("latin1", "replace")
            body = ("via:%d %s" % (self.server.index, line)).encode("utf-8")
            header = (b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: "
                      + str(len(body)).encode("ascii") + b"\r\nConnection: close\r\n\r\n")
        try:
            self.connection.sendall(header + body)
        except OSError:
            pass


class _SubscriptionServer(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, subscriptions, proxy_ports):
        self.subscriptions = subscriptions
        self.proxy_ports = proxy_ports
        self.requests = []
        super().__init__(("127.0.0.1", 0), _SubscriptionHandler)

    def handle_error(self, request, client_address):
        pass


class _SubscriptionHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        provider = self.path.rsplit("/", 1)[-1]
        self.server.requests.append((provider, time.monotonic()))
        entries = self.server.subscriptions.get(provider)
        if entries is None:
            self.send_error(404)
            return
        lines = ["proxies:"]
        for name, index in entries:
            lines.extend([
                "  - name: " + json.dumps(name, ensure_ascii=False),
                "    type: http",
                "    server: 127.0.0.1",
                "    port: %d" % self.server.proxy_ports[index],
            ])
        body = ("\n".join(lines) + "\n").encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/yaml; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class _Cluster:
    def __init__(self, gawk, mihomo, *, states, subscriptions, rule_group):
        self.gawk = gawk
        self.mihomo = mihomo
        self.states = states
        self.subscriptions = subscriptions
        self.rule_group = rule_group
        self.temp = None
        self.workdir = None
        self.config_path = None
        self.config = None
        self.proxy_servers = []
        self.subscription_server = None
        self.proc = None
        self.log_handle = None
        self.mixed_port = None
        self.control_port = None
        self.probe_url = "http://127.0.0.1:9/generate_204"
        self._opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def __enter__(self):
        try:
            base = ROOT / "build"
            base.mkdir(exist_ok=True)
            self.temp = tempfile.TemporaryDirectory(prefix="mihomo-dynamic-", dir=str(base))
            root = Path(self.temp.name)
            self.workdir = root / "workdir"
            self.workdir.mkdir()
            for index, state in enumerate(self.states):
                server = _ProxyServer(index, state)
                threading.Thread(target=server.serve_forever, daemon=True).start()
                self.proxy_servers.append(server)
            self._start_subscriptions()
            self.mixed_port = _free_port()
            self.control_port = _free_port()
            self._write_runtime(root)
            self._start_process()
            return self
        except BaseException:
            self.close()
            raise

    def __exit__(self, exc_type, exc, tb):
        self.close()
        self.temp.cleanup()
        self.temp = None

    def _start_subscriptions(self):
        ports = [server.server_address[1] for server in self.proxy_servers]
        self.subscription_server = _SubscriptionServer(self.subscriptions, ports)
        threading.Thread(target=self.subscription_server.serve_forever, daemon=True).start()

    def _write_runtime(self, root):
        registry = root / "airports.tsv"
        registry.write_text(
            "air1\t%s\thttps://a.example/sub?token=DUMMY_A\n"
            "air2\t%s\thttps://b.example/sub?token=DUMMY_B\n" % (DISPLAY, DISPLAY),
            encoding="utf-8",
        )
        secret_path = root / "secret"
        secret_path.write_text(SECRET, encoding="ascii")
        os.chmod(secret_path, 0o600)
        result = subprocess.run(
            [self.gawk, "-v", "secret_file=" + secret_path.as_posix(), "-f",
             str(ROOT / "module/runtime.awk"), str(registry), str(ROOT / "module/runtime.static.yaml")],
            capture_output=True, check=True,
        )
        cfg = yaml.safe_load(result.stdout.decode("utf-8"))
        # Host-only transport rewiring. Keep generated groups, providers,
        # override prefixes, health flags, lazy, tolerance and failure counts.
        cfg["mode"] = "rule"
        cfg["mixed-port"] = self.mixed_port
        cfg["port"] = 0
        cfg["socks-port"] = 0
        cfg["redir-port"] = 0
        cfg.pop("tproxy-port", None)
        cfg["allow-lan"] = False
        cfg["bind-address"] = "127.0.0.1"
        cfg["ipv6"] = False
        cfg["log-level"] = "warning"
        # Unified delay uses a two-round-trip HEAD probe that the tiny
        # HTTP/1.0 mock upstream does not model. Delay measurement mode does
        # not change url-test/fallback selection semantics.
        cfg["unified-delay"] = False
        cfg["external-controller"] = "127.0.0.1:%d" % self.control_port
        cfg["secret"] = SECRET
        # The generated config's DNS policy mentions geosite databases. This
        # loopback harness needs no DNS or sniffer; removing those sections
        # avoids an unrelated GeoSite download and keeps the test offline.
        cfg["dns"] = {"enable": False}
        cfg.pop("tun", None)
        cfg.pop("sniffer", None)
        cfg.pop("geo-auto-update", None)
        cfg.pop("geo-update-interval", None)
        cfg.pop("geodata-mode", None)
        cfg["rules"] = ["MATCH,%s" % self.rule_group]
        sub_port = self.subscription_server.server_address[1]
        for provider_id, provider in cfg["proxy-providers"].items():
            provider["url"] = "http://127.0.0.1:%d/sub/%s" % (sub_port, provider_id)
            provider["header"] = {"User-Agent": ["clash.meta/1.19.35"]}
            provider["health-check"]["url"] = self.probe_url
            provider["health-check"]["interval"] = 1
        for group in cfg["proxy-groups"]:
            if "url" in group:
                group["url"] = self.probe_url
            if "interval" in group:
                group["interval"] = 1
            if "timeout" in group:
                group["timeout"] = 500
        self.config = cfg
        self.config_path = root / "runtime.yaml"
        self.config_path.write_text(
            "# tproxy-runtime: generated-by-render-config-v1\n"
            + yaml.safe_dump(cfg, allow_unicode=True, sort_keys=False, width=1000),
            encoding="utf-8",
        )

    def _start_process(self):
        self.log_handle = (Path(self.temp.name) / "mihomo.log").open("a", encoding="utf-8")
        self.proc = subprocess.Popen(
            [self.mihomo, "-d", str(self.workdir), "-f", str(self.config_path)],
            stdout=self.log_handle, stderr=subprocess.STDOUT,
        )
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise AssertionError("mihomo exited during startup:\n" + self.log_tail())
            try:
                status, _ = self.api("GET", "/version", timeout=1)
                if status == 200:
                    return
            except OSError:
                pass
            time.sleep(0.1)
        raise AssertionError("mihomo API did not become ready:\n" + self.log_tail())

    def log_tail(self, size=5000):
        path = Path(self.temp.name) / "mihomo.log"
        return path.read_text(encoding="utf-8", errors="replace")[-size:] if path.is_file() else ""

    def stop_process(self):
        if self.proc is not None:
            if self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
                    self.proc.wait(timeout=5)
            self.proc = None
        if self.log_handle is not None:
            self.log_handle.close()
            self.log_handle = None

    def restart_process(self):
        self.stop_process()
        self._start_process()

    def close(self):
        self.stop_process()
        for server in self.proxy_servers:
            try:
                server.shutdown()
                server.server_close()
            except OSError:
                pass
        self.proxy_servers.clear()
        if self.subscription_server is not None:
            try:
                self.subscription_server.shutdown()
                self.subscription_server.server_close()
            except OSError:
                pass
            self.subscription_server = None

    def api(self, method, path, body=None, timeout=4):
        data = None if body is None else json.dumps(body, ensure_ascii=False).encode("utf-8")
        headers = {"Authorization": "Bearer " + SECRET}
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            "http://127.0.0.1:%d%s" % (self.control_port, path),
            data=data, method=method, headers=headers,
        )
        try:
            with self._opener.open(request, timeout=timeout) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            return error.code, error.read()

    def api_json(self, path):
        status, raw = self.api("GET", path)
        if status != 200:
            raise AssertionError("API GET %s returned %s: %r" % (path, status, raw[:300]))
        return json.loads(raw.decode("utf-8"))

    def proxies(self):
        return self.api_json("/proxies")["proxies"]

    def providers(self):
        return self.api_json("/providers/proxies")["providers"]

    def provider_nodes(self, provider_id):
        return self.providers()[provider_id]["proxies"]

    def select(self, group, target):
        status, raw = self.api("PUT", "/proxies/" + urllib.parse.quote(group, safe=""), {"name": target})
        if status not in (200, 204):
            raise AssertionError("selector PUT failed %s %r" % (status, raw[:300]))
        status, raw = self.api("DELETE", "/connections")
        if status not in (200, 204):
            raise AssertionError("connection close failed %s %r" % (status, raw[:300]))

    def request_via(self, timeout=3):
        proxy = "http://127.0.0.1:%d" % self.mixed_port
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({"http": proxy}))
        try:
            with opener.open("http://example.test/check", timeout=timeout) as response:
                return response.read().decode("utf-8", "replace")
        except Exception:
            return ""

    @staticmethod
    def via_index(body):
        if not body.startswith("via:"):
            return None
        try:
            return int(body[4:].split(" ", 1)[0])
        except (ValueError, IndexError):
            return None

    def actual_name(self, provider_id, original):
        return "[%s|%s] %s" % (provider_id, DISPLAY, original)

    def state(self, group):
        return self.proxies()[group]

    def node_delay_history(self, provider_id, actual_name):
        for node in self.provider_nodes(provider_id):
            if node.get("name") == actual_name:
                return [(item.get("delay"), item.get("time")) for item in node.get("history", [])]
        raise AssertionError("node not found: %r" % actual_name)

    def parse_nodes(self):
        status, group_raw = self.api("GET", "/proxies")
        if status != 200:
            raise AssertionError("GET /proxies failed %s" % status)
        status, providers_raw = self.api("GET", "/providers/proxies")
        if status != 200:
            raise AssertionError("GET /providers/proxies failed %s" % status)
        root = Path(self.temp.name)
        group_path = root / "nodes-groups.json"
        providers_path = root / "nodes-providers.json"
        group_path.write_bytes(group_raw)
        providers_path.write_bytes(providers_raw)
        result = subprocess.run(
            [self.gawk, "-f", str(ROOT / "module/nodes.awk"), str(group_path), str(providers_path)],
            capture_output=True,
        )
        if result.returncode != 0:
            raise AssertionError("nodes.awk failed: " + result.stderr.decode("utf-8", "replace"))
        return json.loads(result.stdout.decode("utf-8"))


def _wait_until(cluster, description, predicate, timeout=35, interval=0.2):
    deadline = time.monotonic() + timeout
    last = None
    last_error = None
    while time.monotonic() < deadline:
        try:
            value = predicate()
            last_error = None
            if value:
                return value
            last = value
        except Exception as error:  # API can be briefly busy while health checks rotate
            last_error = repr(error)
        time.sleep(interval)
    states = ""
    try:
        data = cluster.proxies()
        parts = []
        for name in (FAST_GROUP, AI_POOL, AI_GROUP):
            item = data.get(name, {})
            history = item.get("history") or []
            parts.append("%s now=%r alive=%r delay=%r" % (
                name, item.get("now"), item.get("alive"), history[-1].get("delay") if history else None))
        states = " | ".join(parts)
    except Exception as error:
        states = "state unavailable: %r" % error
    raise AssertionError(
        "timed out waiting for %s; last=%r error=%r; %s\nmihomo log:\n%s"
        % (description, last, last_error, states, cluster.log_tail())
    )


@unittest.skipIf(yaml is None, "PyYAML unavailable for dynamic Mihomo tests")
class MihomoDynamicRegressionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mihomo = _find_mihomo()
        cls.gawk = _find_gawk()
        if not cls.mihomo:
            raise unittest.SkipTest("set MIHOMO_TEST_BIN to a real Mihomo v1.19.35 executable")
        if not cls.gawk:
            raise unittest.SkipTest("gawk unavailable for generated runtime")

    def test_real_refresh_unique_names_qualified_routes_and_manual_persistence(self):
        states = [{"down": False, "delay": 0.0} for _ in range(4)]
        subscriptions = {
            "air1": [("共享节点", 0), ("AI-优化-JP", 1)],
            "air2": [("共享节点", 2), ("AI-优化-US", 3)],
        }
        with _Cluster(self.gawk, self.mihomo, states=states, subscriptions=subscriptions,
                      rule_group=MAIN_GROUP) as cluster:
            _wait_until(cluster, "two providers loaded", lambda: (
                len(cluster.provider_nodes("air1")) == 2 and len(cluster.provider_nodes("air2")) == 2))
            air1_names = [n["name"] for n in cluster.provider_nodes("air1")]
            air2_names = [n["name"] for n in cluster.provider_nodes("air2")]
            self.assertEqual(air1_names, ["[air1|同名机场] 共享节点", "[air1|同名机场] AI-优化-JP"])
            self.assertEqual(air2_names, ["[air2|同名机场] 共享节点", "[air2|同名机场] AI-优化-US"])
            self.assertEqual(len(set(air1_names + air2_names)), 4)
            snap = _wait_until(cluster, "qualified route snapshot", lambda: (
                lambda s: s if len(s["nodes"]) == 4 and s["main"].get("exitId") else None)(cluster.parse_nodes()))
            rows = {row["id"]: row for row in snap["nodes"]}
            self.assertEqual(set(rows), {
                "air1:[air1|同名机场] 共享节点", "air1:[air1|同名机场] AI-优化-JP",
                "air2:[air2|同名机场] 共享节点", "air2:[air2|同名机场] AI-优化-US",
            })
            self.assertIn(snap["main"]["exitId"], rows)

            chosen = cluster.actual_name("air2", "共享节点")
            cluster.select(MAIN_GROUP, chosen)
            _wait_until(cluster, "manual selector update", lambda: cluster.state(MAIN_GROUP).get("now") == chosen)
            _wait_until(cluster, "traffic through selected duplicate-name provider",
                        lambda: cluster.via_index(cluster.request_via()) == 2)
            snap = cluster.parse_nodes()
            self.assertEqual(snap["main"]["exit"], chosen)
            self.assertEqual(snap["main"]["exitId"], "air2:" + chosen)
            self.assertTrue(snap["main"]["alive"])
            self.assertGreater(snap["main"]["delay"], 0)

            cluster.restart_process()
            _wait_until(cluster, "persisted selector after restart",
                        lambda: cluster.state(MAIN_GROUP).get("now") == chosen)
            _wait_until(cluster, "traffic still uses persisted provider",
                        lambda: cluster.via_index(cluster.request_via()) == 2)
            snap = cluster.parse_nodes()
            self.assertEqual(snap["main"]["exitId"], "air2:" + chosen)

            # Refresh one real HTTP provider. Its new node must appear with the
            # same provider-qualified prefix while the other provider remains.
            cluster.subscriptions["air1"].append(("刷新新增", 2))
            status, raw = cluster.api("PUT", "/providers/proxies/air1")
            self.assertIn(status, (200, 204), raw[:300])
            _wait_until(cluster, "refreshed provider node",
                        lambda: any(n["name"] == "[air1|同名机场] 刷新新增" for n in cluster.provider_nodes("air1")))
            snap = _wait_until(cluster, "refreshed node in snapshot", lambda: (
                lambda s: s if any(r["id"] == "air1:[air1|同名机场] 刷新新增" for r in s["nodes"]) else None)(cluster.parse_nodes()))
            self.assertTrue(any(r["id"] == "air2:" + chosen for r in snap["nodes"]))
            self.assertEqual(cluster.state(MAIN_GROUP).get("now"), chosen)

    def test_real_ai_fallback_empty_pool_and_recovery(self):
        states = [
            {"down": False, "delay": 0.0},
            {"down": False, "delay": 0.03},
            {"down": False, "delay": 0.12},
            {"down": False, "delay": 0.18},
        ]
        subscriptions = {
            "air1": [("共享节点", 0), ("AI-优化-JP", 1)],
            "air2": [("共享节点", 2), ("AI-优化-US", 3)],
        }
        with _Cluster(self.gawk, self.mihomo, states=states, subscriptions=subscriptions,
                      rule_group=AI_GROUP) as cluster:
            # Real requests warm lazy groups and activate on-demand health checks.
            _wait_until(cluster, "initial traffic uses AI node", lambda: (
                cluster.via_index(cluster.request_via()) == 1
                and cluster.state(AI_POOL).get("now") == cluster.actual_name("air1", "AI-优化-JP")
                and cluster.state(AI_GROUP).get("now") == AI_POOL
                and cluster.state(AI_POOL).get("alive") is True), timeout=40)

            # Both AI-eligible nodes fail; ordinary nodes stay healthy. The
            # outer fallback must leave the REJECT-empty inner pool and use fast.
            states[1]["down"] = True
            states[3]["down"] = True
            _wait_until(cluster, "outer AI falls back to low-latency group", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(AI_GROUP).get("now") == FAST_GROUP
                and cluster.state(AI_POOL).get("alive") is False), timeout=45)

            # Restore one AI node: recovery must bring AI routing back.
            states[1]["down"] = False
            _wait_until(cluster, "AI routing recovers", lambda: (
                cluster.via_index(cluster.request_via()) == 1
                and cluster.state(AI_GROUP).get("now") == AI_POOL
                and cluster.state(AI_POOL).get("alive") is True
                ), timeout=30)

            # Every node fails, then only an ordinary node returns. The AI
            # wrapper must not stay stuck on the dead inner group.
            for state in states:
                state["down"] = True
            _wait_until(cluster, "all nodes down makes traffic fail",
                        lambda: cluster.via_index(cluster.request_via(timeout=1.5)) is None)
            states[0]["down"] = False
            _wait_until(cluster, "ordinary node recovers through outer fallback", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(FAST_GROUP).get("alive") is True), timeout=35)
            # Either the inner pool already reports unavailable or the next
            # request-driven health round switches the outer fallback to fast.
            _wait_until(cluster, "outer lands on fast after all-node outage", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(AI_GROUP).get("now") == FAST_GROUP
                and cluster.state(AI_POOL).get("alive") is False), timeout=25)

    def test_real_empty_ai_filter_pool_falls_back_to_low_latency(self):
        states = [{"down": False, "delay": 0.0} for _ in range(4)]
        # No region/keyword pair and no protocol marker matched by AI_FILTER.
        subscriptions = {
            "air1": [("普通甲", 0)],
            "air2": [("普通乙", 2)],
        }
        with _Cluster(self.gawk, self.mihomo, states=states, subscriptions=subscriptions,
                      rule_group=AI_GROUP) as cluster:
            _wait_until(cluster, "empty filtered AI pool", lambda: (
                cluster.state(AI_POOL).get("all") == ["REJECT"]
                and cluster.state(AI_POOL).get("alive") is False), timeout=25)
            _wait_until(cluster, "outer fallback chooses fast for empty AI pool", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(AI_GROUP).get("now") == FAST_GROUP), timeout=35)
            self.assertEqual(next(g for g in cluster.config["proxy-groups"] if g["name"] == AI_POOL)["empty-fallback"],
                             "REJECT")

    def test_real_url_test_failure_threshold_and_recovery(self):
        states = [
            {"down": False, "delay": 0.0},
            {"down": True, "delay": 0.0},
            {"down": False, "delay": 0.18},
            {"down": True, "delay": 0.0},
        ]
        subscriptions = {
            "air1": [("低速备选", 2), ("普通首选", 0)],
            "air2": [("停用甲", 1), ("停用乙", 3)],
        }
        with _Cluster(self.gawk, self.mihomo, states=states, subscriptions=subscriptions,
                      rule_group=FAST_GROUP) as cluster:
            first = cluster.actual_name("air1", "普通首选")
            backup = cluster.actual_name("air1", "低速备选")
            fast_group = next(g for g in cluster.config["proxy-groups"] if g["name"] == FAST_GROUP)
            self.assertEqual((fast_group["type"], fast_group["tolerance"], fast_group["max-failed-times"]),
                             ("url-test", 80, 3))
            _wait_until(cluster, "healthy primary selected", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(FAST_GROUP).get("now") == first), timeout=30)
            baseline = cluster.node_delay_history("air1", first)
            self.assertTrue(any(delay > 0 for delay, _ in baseline))

            states[0]["down"] = True
            # The threshold is three failed health rounds, so a single failed
            # dial must not immediately replace the current node.
            time.sleep(0.35)
            self.assertEqual(cluster.state(FAST_GROUP).get("now"), first,
                             "url-test switched before max-failed-times could accumulate")
            _wait_until(cluster, "failover after repeated current-node failures", lambda: (
                cluster.via_index(cluster.request_via()) == 2
                and cluster.state(FAST_GROUP).get("now") == backup), timeout=30)
            failed_history = cluster.node_delay_history("air1", first)
            self.assertGreater(len(failed_history), len(baseline), "failed node was not health-checked")
            failed_samples = [delay for delay, _ in failed_history[len(baseline):]]
            self.assertGreaterEqual(failed_samples.count(0), 1,
                                    "current node should have a recorded failed health sample: %r" % (failed_history,))

            states[0]["down"] = False
            _wait_until(cluster, "healthy faster node rejoins url-test", lambda: (
                cluster.via_index(cluster.request_via()) == 0
                and cluster.state(FAST_GROUP).get("now") == first), timeout=30)
            recovered = cluster.node_delay_history("air1", first)
            self.assertTrue(any(delay > 0 for delay, _ in recovered[-3:]),
                            "recovered node has no positive delay sample: %r" % (recovered,))


if __name__ == "__main__":
    unittest.main(verbosity=2)
