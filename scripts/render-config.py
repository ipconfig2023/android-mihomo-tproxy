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
import os
import re
import secrets
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("PyYAML is required: python -m pip install pyyaml")

PLACEHOLDERS = ("your-airport.example", "YOUR_SUBSCRIPTION_TOKEN", "__SUBSCRIPTION_URL")
RUNTIME_MARKER = "# tproxy-runtime: generated-by-render-config-v1"


def validate_url(value: str, label: str, allow_http: bool = False) -> str:
    url = value.strip()
    if not url:
        sys.exit(f"Missing {label}")
    if not url.startswith(("https://", "http://")):
        sys.exit(f"{label} must start with https:// or http://")
    if url.startswith("http://") and not allow_http:
        sys.exit(f"{label} must use HTTPS (subscription tokens must not travel in cleartext); --allow-http is an explicit local-testing escape hatch")
    if any(marker in url for marker in PLACEHOLDERS):
        sys.exit(f"{label} still looks like a placeholder")
    return url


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
    providers["ovo"]["url"] = url
    if url2:
        providers["mj"]["url"] = url2
        enabled = ["ovo", "mj"]
    else:
        providers.pop("mj")
        for group in cfg["proxy-groups"]:
            if "use" in group:
                group["use"] = [name for name in group["use"] if name != "mj"]
        enabled = ["ovo"]

    # Hard checks so a template regression cannot silently point at a proxy
    # group (self-loop) or re-enable the Android VPN interface.
    for name, prov in providers.items():
        if prov.get("proxy") != "DIRECT":
            sys.exit(f"provider {name} egress must stay DIRECT")
    if cfg.get("tun", {}).get("enable") is not False:
        sys.exit("tun must stay disabled for the no-VPN-slot design")
    if cfg["proxy-groups"][0].get("proxies", [None])[0] != "♻️ 自动选择":
        sys.exit("primary selector default must be the automatic group")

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
