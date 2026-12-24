#!/bin/sh
# Host-test stand-in for the Android mihomo binary.
# -t: config syntax test succeeds (semantic checks are tested separately).
# normal: emit sensitive-looking log lines (to exercise redaction) and idle.
for arg in "$@"; do
  if [ "$arg" = "-t" ]; then
    if [ "${MOCK_TEST_OUTPUT_LEAK:-0}" = "1" ] && [ -r "${TPROXY_DATADIR:-}/secret" ]; then
      echo "config validation context: secret=$(cat "${TPROXY_DATADIR}/secret") password=TEST_PASSWORD_LEAK"
    fi
    exit 0
  fi
done
echo 'time="test" level=warning msg="[Provider] Get \"https://example.invalid/sub?token=VERY_SENSITIVE_QUERY_TOKEN\": proxyconnect tcp: dial tcp: i/o timeout"'
echo 'Authorization: Bearer VERY_SENSITIVE_BEARER_123456'
if [ -r "${TPROXY_DATADIR:-}/secret" ]; then echo "literal $(cat "${TPROXY_DATADIR}/secret") end"; fi
trap 'exit 0' TERM INT HUP
while :; do sleep 0.2; done
