#!/usr/bin/env python3
"""Render config/runtime.example.yaml into private runtime files.

Outputs (inside --out-dir):
  runtime.yaml  - mihomo config with real provider URL(s) and API secret
  secret        - the same API secret, for /data/adb/tproxy_meta/secret

The first subscription fills the "ovo" provider. An optional second
subscription fills the "mj" provider; when omitted, the second provider and
its references are removed so the result stays a valid single-provider config.

The subscription URLs and secret are never printed. The output directory is
listed in .gitignore; keep it that way.
"""
from __future__ import annotations

import argparse
import ipaddress
import os
import re
import secrets
import sys
import unicodedata
from pathlib import Path
from urllib.parse import urlsplit

try:
    import yaml
except ImportError:
    sys.exit("PyYAML is required: python -m pip install pyyaml")

PLACEHOLDERS = (
    "YOUR-AIRPORT.EXAMPLE",
    "YOUR_SUBSCRIPTION_TOKEN",
    "__SUBSCRIPTION_URL",
    "YOUR_SUBSCRIPTION_URL",
    "YOUR_TOKEN_HERE",
    "REPLACE_WITH_",
    "CHANGE_ME",
    "PLACEHOLDER",
    "SUBSCRIPTION_TOKEN_HERE",
)
MAX_URL_LEN = 2048
RUNTIME_MARKER = "# tproxy-runtime: generated-by-render-config-v1"


def _valid_hostname(host: str) -> bool:
    """Accept an IP literal or a conservative DNS hostname (IDNA allowed)."""
    if not host:
        return False
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        pass
    try:
        ascii_host = host.encode("idna").decode("ascii")
    except (UnicodeError, ValueError):
        return False
    if len(ascii_host) > 253:
        return False
    ascii_host = ascii_host[:-1] if ascii_host.endswith(".") else ascii_host
    if not ascii_host:
        return False
    labels = ascii_host.split(".")
    if all(label.isdigit() for label in labels):
        return False
    for label in labels:
        if not (1 <= len(label) <= 63):
            return False
        if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label):
            return False
    return True


def validate_url(value: str, label: str, allow_http: bool = False) -> str:
    if not value:
        sys.exit(f"Missing {label}")
    if len(value) < 12 or len(value) > MAX_URL_LEN:
        sys.exit(f"{label} length must be between 12 and {MAX_URL_LEN} characters")
    # Strict RFC3986 ASCII only. This rejects leading/trailing/internal
    # whitespace, C0/C1 controls, DEL, non-ASCII IDNs, BOM and Unicode format
    # characters (Cf/Cs) before urlsplit can normalise them.
    for ch in value:
        if not (0x21 <= ord(ch) <= 0x7E):
            category = unicodedata.category(ch)
            if category == "Cf":
                sys.exit(f"{label} contains Unicode format characters")
            sys.exit(f"{label} contains whitespace, control characters or non-ASCII characters")
    if any(ch in value for ch in '"<>\\^`{|}'):
        sys.exit(f"{label} contains a backslash or forbidden URL character")
    if any(not re.fullmatch(r"%[0-9A-Fa-f]{2}", value[i:i + 3]) for i, ch in enumerate(value) if ch == "%"):
        sys.exit(f"{label} contains an invalid percent escape")
    upper_value = value.upper()
    if any(marker in upper_value for marker in PLACEHOLDERS):
        sys.exit(f"{label} still looks like a placeholder")
    try:
        parts = urlsplit(value)
        host = parts.hostname
        port = parts.port
    except ValueError as exc:
        sys.exit(f"{label} is not a valid URL: {exc}")
    if parts.scheme not in ("https", "http") or not parts.netloc:
        sys.exit(f"{label} must start with https:// or http://")
    if parts.scheme == "http" and not allow_http:
        sys.exit(f"{label} must use HTTPS (subscription tokens must not travel in cleartext); --allow-http is an explicit local-testing escape hatch")
    if not host or not _valid_hostname(host):
        sys.exit(f"{label} must contain a valid hostname or IP address")
    if port is not None and not (1 <= port <= 65535):
        sys.exit(f"{label} port must be between 1 and 65535")
    if parts.netloc.endswith(":"):
        sys.exit(f"{label} contains an empty port")
    if parts.username is not None or parts.password is not None:
        sys.exit(f"{label} must not embed credentials in the URL authority")
    return value


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--subscription-url",
        default=os.environ.get("AIRPORT_SUBSCRIPTION_URL", ""),
        help="primary airport Clash subscription URL (or env AIRPORT_SUBSCRIPTION_URL)",
    )
    ap.add_argument(
        "--subscription-url-2",
        default=os.environ.get("AIRPORT_SUBSCRIPTION_URL_2", ""),
        help="optional second airport Clash subscription URL (or env AIRPORT_SUBSCRIPTION_URL_2)",
    )
    ap.add_argument(
        "--secret",
        default=os.environ.get("MIHOMO_API_SECRET", ""),
        help="optional API secret; exactly 32 hex characters; random 32-hex is generated when omitted",
    )
    ap.add_argument(
        "--allow-http",
        action="store_true",
        help="explicitly allow cleartext http:// subscription URLs (local testing only; default is HTTPS-only)",
    )
    ap.add_argument(
        "--out-dir",
        default=str(Path(__file__).resolve().parent.parent / "build"),
        help="output directory for runtime.yaml and secret (default: ./build)",
    )
    args = ap.parse_args()

    url = validate_url(args.subscription_url, "--subscription-url (or AIRPORT_SUBSCRIPTION_URL)", args.allow_http)
    url2 = validate_url(args.subscription_url_2, "--subscription-url-2", args.allow_http) if args.subscription_url_2.strip() else ""

    api_secret = args.secret.strip() or secrets.token_hex(16)
    if not re.fullmatch(r"[0-9a-fA-F]{32}", api_secret):
        sys.exit("API secret must be exactly 32 hexadecimal characters (0-9, a-f, A-F)")

    root = Path(__file__).resolve().parent.parent
    template = root / "config" / "runtime.example.yaml"
    with template.open(encoding="utf-8") as fh:
        cfg = yaml.safe_load(fh)

    cfg["secret"] = api_secret
    providers = cfg["proxy-providers"]
    for name, provider in providers.items():
        if name.startswith("ovo"):
            provider["url"] = url
        elif name.startswith("mj"):
            if url2:
                provider["url"] = url2
        else:
            sys.exit(f"unexpected provider name in template: {name}")
    if not url2:
        for name in [n for n in providers if n.startswith("mj")]:
            providers.pop(name)
    enabled = ["ovo", "mj"] if url2 else ["ovo"]
    existing_providers = set(providers)
    for group in cfg["proxy-groups"]:
        if "use" in group:
            group["use"] = [name for name in group["use"] if name in existing_providers]

    # Hard checks so a template regression cannot silently point at a proxy
    # group (self-loop) or re-enable the Android VPN interface.
    for name, prov in providers.items():
        if prov.get("proxy") != "DIRECT":
            sys.exit(f"provider {name} egress must stay DIRECT")
    if cfg.get("tun", {}).get("enable") is not False:
        sys.exit("tun must stay disabled for the no-VPN-slot design")
    primary = cfg["proxy-groups"][0].get("proxies", [None, None])
    if primary[:2] != ["⚡ 低延迟自动", "♻️ 稳定回退"]:
        sys.exit("primary selector must offer native low-latency url-test then stable fallback")
    groups_by_name = {g.get("name"): g for g in cfg["proxy-groups"]}
    if groups_by_name["⚡ 低延迟自动"].get("type") != "url-test" or groups_by_name["♻️ 稳定回退"].get("type") != "fallback":
        sys.exit("automatic groups must remain native url-test and fallback")

    rendered = yaml.safe_dump(cfg, allow_unicode=True, sort_keys=False, default_flow_style=False, width=100000)
    if "__SUBSCRIPTION_URL" in rendered or "__API_SECRET__" in rendered:
        sys.exit("unreplaced placeholder remains in rendered config")

    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    runtime = out_dir / "runtime.yaml"
    secret_file = out_dir / "secret"
    # The on-device validator treats this marker as the provenance boundary:
    # only runtime files produced by this renderer are accepted. The header is
    # a YAML comment, so mihomo parses the remaining document unchanged.
    runtime.write_text(RUNTIME_MARKER + "\n" + rendered, encoding="utf-8", newline="\n")
    secret_file.write_text(api_secret, encoding="utf-8")
    for path in (runtime, secret_file):
        try:
            path.chmod(0o600)
        except OSError:
            pass

    print(f"Wrote {runtime}")
    print(f"Wrote {secret_file}")
    print(f"Enabled providers: {', '.join(enabled)}")
    print("Both files contain secrets. Do not add them to git or share them.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
