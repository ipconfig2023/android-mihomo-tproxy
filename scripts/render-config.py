#!/usr/bin/env python3
"""Render config/runtime.example.yaml into private runtime files.

Outputs (inside --out-dir):
  runtime.yaml  - mihomo config with real provider URL and API secret
  secret        - the same API secret, for /data/adb/tproxy_meta/secret

The subscription URL and secret are never printed. The output directory is
listed in .gitignore; keep it that way.
"""
from __future__ import annotations

import argparse
import os
import secrets
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("PyYAML is required: python -m pip install pyyaml")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--subscription-url",
        default=os.environ.get("AIRPORT_SUBSCRIPTION_URL", ""),
        help="airport Clash subscription URL (or env AIRPORT_SUBSCRIPTION_URL)",
    )
    ap.add_argument(
        "--secret",
        default=os.environ.get("MIHOMO_API_SECRET", ""),
        help="optional API secret; random 32-hex is generated when omitted",
    )
    ap.add_argument(
        "--out-dir",
        default=str(Path(__file__).resolve().parent.parent / "build"),
        help="output directory for runtime.yaml and secret (default: ./build)",
    )
    args = ap.parse_args()

    url = args.subscription_url.strip()
    if not url:
        sys.exit("Missing --subscription-url (or AIRPORT_SUBSCRIPTION_URL)")
    if not url.startswith(("https://", "http://")):
        sys.exit("Subscription URL must start with https:// or http://")
    if any(marker in url for marker in ("your-airport.example", "YOUR_SUBSCRIPTION_TOKEN", "__SUBSCRIPTION_URL__")):
        sys.exit("Subscription URL still looks like a placeholder")

    api_secret = args.secret.strip() or secrets.token_hex(16)
    if len(api_secret) < 16:
        sys.exit("API secret is too short; use at least 16 characters")

    root = Path(__file__).resolve().parent.parent
    template = root / "config" / "runtime.example.yaml"
    with template.open(encoding="utf-8") as fh:
        cfg = yaml.safe_load(fh)

    cfg["secret"] = api_secret
    cfg["proxy-providers"]["ovo"]["url"] = url
    # Hard checks so a template regression cannot silently point at a proxy
    # group (self-loop) or re-enable the Android VPN interface.
    prov = cfg["proxy-providers"]["ovo"]
    if prov.get("proxy") != "DIRECT":
        sys.exit("provider egress must stay DIRECT")
    if cfg.get("tun", {}).get("enable") is not False:
        sys.exit("tun must stay disabled for the no-VPN-slot design")

    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    runtime = out_dir / "runtime.yaml"
    secret_file = out_dir / "secret"
    with runtime.open("w", encoding="utf-8", newline="\n") as fh:
        yaml.safe_dump(cfg, fh, allow_unicode=True, sort_keys=False, default_flow_style=False, width=100000)
    secret_file.write_text(api_secret, encoding="utf-8")
    for path in (runtime, secret_file):
        try:
            path.chmod(0o600)
        except OSError:
            pass

    print(f"Wrote {runtime}")
    print(f"Wrote {secret_file}")
    print("Both files contain secrets. Do not add them to git or share them.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
