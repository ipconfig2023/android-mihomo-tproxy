#!/bin/sh
# Host-test stand-in for the Android mihomo binary.
# -t: config syntax test succeeds (semantic checks are tested separately).
# normal: emit sensitive-looking log lines (to exercise redaction) and idle.
for arg in "$@"; do
  if [ "$arg" = "-t" ]; then
    if [ "${MOCK_TEST_OUTPUT_LEAK:-0}" = "1" ] && [ -r "${TPROXY_DATADIR:-}/secret" ]; then
      echo "config validation context: secret=$(cat "${TPROXY_DATADIR}/secret") password=TEST_PASSWORD_LEAK"
    fi
    if [ "${MOCK_TEST_FAIL:-0}" = "1" ]; then
      echo 'vless://11111111-2222-3333-4444-555555555555:P@ssw0rd-UUID@example.invalid:443?security=reality#demo'
      echo '{"client-id":"CUSTOM_CLIENT_ID_LEAK","client-secret":"CUSTOM_CLIENT_SECRET_LEAK","api-key":"CUSTOM_API_KEY_LEAK"}'
      exit 1
    fi
    exit 0
  fi
done
echo 'time="test" level=warning msg="[Provider] Get \"https://example.invalid/sub?token=VERY_SENSITIVE_QUERY_TOKEN\": proxyconnect tcp: dial tcp: i/o timeout"'
echo 'Authorization: Bearer VERY_SENSITIVE_BEARER_123456'
echo 'vless://11111111-2222-3333-4444-555555555555:P@ssw0rd-UUID@example.invalid:443?security=reality&pbk=PUBKEY#demo'
echo 'vmess://eyJ2IjoiMiIsInBzIjoiU0VDUkVUX1ZNRVNTX1VSTA'
echo 'ss://YWVzLTI1Ni1nY206cGFzc3dvcmQ@example.invalid:8388#node'
echo 'trojan://trojan-password@example.invalid:443'
echo 'socks5://socks-user:socks-pass@example.invalid:1080'
echo '{"client-id":"CUSTOM_CLIENT_ID_LEAK","client-secret":"CUSTOM_CLIENT_SECRET_LEAK","api-key":"CUSTOM_API_KEY_LEAK"}'
echo 'client-id: CUSTOM_CLIENT_ID_LEAK'
echo 'x-client-secret: CUSTOM_CLIENT_SECRET_LEAK'
if [ -r "${TPROXY_DATADIR:-}/secret" ]; then echo "literal $(cat "${TPROXY_DATADIR}/secret") end"; fi
trap 'exit 0' TERM INT HUP
while :; do sleep 0.2; done
