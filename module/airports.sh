# On-device airport subscription registry and runtime generator.
# Registry format (mode 600): id<TAB>display-name<TAB>https-URL
# URLs never leave this root-only file through ctl outputs.
AIRPORTS_FILE="$DATADIR/airports.tsv"
AIRPORTS_LAYOUT="$MODDIR/runtime.static.yaml"
AIRPORTS_TAB=$(printf '\t')

airport_error_json() {
  printf '{"ok":false,"error":"%s"}\n' "$(json_escape "$1")"
}

valid_airport_name() {
  _an="$1"
  [ -n "$_an" ] || return 1
  [ "${#_an}" -le 40 ] || return 1
  case "$_an" in *"$AIRPORTS_TAB"*|*'
'*|*'
'*) return 1 ;; esac
  # Reject C0/DEL controls; printable Unicode names are allowed.
  # Use AWK, not toybox tr octal ranges, which can mis-handle '-'/'_' on device.
  printf '%s' "$_an" | LC_ALL=C "$BUSYBOX" awk '
    BEGIN { bad = 0 }
    {
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        for (k = 1; k < 32; k++) if (c == sprintf("%c", k)) { bad = 1; exit }
        if (c == sprintf("%c", 127)) { bad = 1; exit }
      }
    }
    END { exit bad ? 1 : 0 }'
}

valid_airport_url() {
  _au="$1"
  [ "${#_au}" -ge 12 ] && [ "${#_au}" -le 2048 ] || return 1
  case "$_au" in https://*) ;; *) return 1 ;; esac
  # Fail closed on any raw byte outside printable ASCII (CR/LF/TAB, controls,
  # BOM and Unicode format characters) before the AWK process sees it.
  [ -z "$(printf '%s' "$_au" | LC_ALL=C tr -d '!-~')" ] || return 1
  # Feed via stdin, never argv. The AWK validator enforces the same strict
  # ASCII/hostname/IPv4/IPv6/port/userinfo/control/format-char/backslash/
  # placeholder rules as scripts/render-config.py validate_url().
  printf '%s' "$_au" | "$BUSYBOX" awk -f "$MODDIR/urlvalidate.awk"
}

valid_airport_id() {
  case "$1" in ''|*[!a-z0-9_]*) return 1;; esac
  [ "${#1}" -le 24 ]
}

airport_exists() {
  _aid="$1"
  [ -s "$AIRPORTS_FILE" ] && "$BUSYBOX" awk -F '\t' -v id="$_aid" '$1 == id {found=1} END{exit !found}' "$AIRPORTS_FILE"
}

airport_count() {
  [ -s "$AIRPORTS_FILE" ] && "$BUSYBOX" awk 'NF {n++} END{print n+0}' "$AIRPORTS_FILE" || echo 0
}

# One-time migration from ovo/mj runtime providers. Never prints URLs.
airports_ensure_registry() {
  [ -s "$AIRPORTS_FILE" ] && return 0
  _ar_runtime="$PROFILES_DIR/${ACTIVE_PROFILE:-main}/runtime.yaml"
  [ -r "$_ar_runtime" ] || return 1
  _atmp="$AIRPORTS_FILE.tmp.$$"
  "$BUSYBOX" awk '
    /^proxy-providers:[[:space:]]*$/ { inp=1; next }
    /^proxy-groups:/ { exit }
    inp && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
      name=$1; sub(/:$/,"",name); cur=name; next
    }
    inp && cur != "" && cur !~ /_(stable|ai)$/ && /^    url:[[:space:]]*/ {
      u=$0; sub(/^    url:[[:space:]]*/,"",u)
      gsub(/^["\047]|["\047]$/,"",u)
      if (u ~ /^https:\/\// && !(cur in seen)) {
        seen[cur]=1; print cur "\t" cur "\t" u
      }
    }
  ' "$_ar_runtime" > "$_atmp" || { rm -f "$_atmp"; return 1; }
  [ -s "$_atmp" ] || { rm -f "$_atmp"; return 1; }
  chmod 600 "$_atmp" || { rm -f "$_atmp"; return 1; }
  mv "$_atmp" "$AIRPORTS_FILE"
}

airports_render_runtime() {
  _ar_registry="$1"
  _ar_output="$2"
  [ -r "$AIRPORTS_LAYOUT" ] || return 1
  # runtime.awk reads the mode-600 Secret file directly. Only its path is
  # passed to awk; the API Secret is never a -v value, env var or argv byte.
  [ -f "$SECRET_FILE" ] && [ ! -L "$SECRET_FILE" ] || return 1
  [ "$(stat -c %a "$SECRET_FILE" 2>/dev/null)" = "600" ] || return 1
  "$BUSYBOX" awk -v secret_file="$SECRET_FILE" -f "$MODDIR/runtime.awk" "$_ar_registry" "$AIRPORTS_LAYOUT" > "$_ar_output" || return 1
  chmod 600 "$_ar_output" 2>/dev/null || return 1
  return 0
}

# Caller holds op.lock. Validates generated runtime and restarts mihomo before
# atomically installing registry+runtime. On failure original files stay intact.
airports_commit_registry() {
  _ac_newreg="$1"
  _ac_profile="${ACTIVE_PROFILE:-main}"
  _ac_runtime="$PROFILES_DIR/$_ac_profile/runtime.yaml"
  _ac_tmp=""
  _ac_regbak=""
  _ac_runbak=""
  tproxy_temp_register "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak"
  if ! valid_id "$_ac_profile" || ! ensure_profile_workdir "$_ac_profile"; then
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  _ac_tmp="$PROFILES_DIR/$_ac_profile/runtime.airports.tmp.$$"
  tproxy_temp_register "$_ac_tmp"
  if ! airports_render_runtime "$_ac_newreg" "$_ac_tmp" || ! validate_runtime_semantics "$_ac_tmp"; then
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  if ! "$BIN" -t -d "$PROFILES_DIR/$_ac_profile/workdir" -f "$_ac_tmp" >/dev/null 2>&1; then
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  # This persistent backup is intentionally separate from the transient
  # cleanup registry so signals/failures never delete the pre-airport baseline.
  # Only module uninstall removes it (see uninstall.sh).
  if [ ! -f "$DATADIR/runtime.pre-airports.bak" ]; then
    cp "$_ac_runtime" "$DATADIR/runtime.pre-airports.bak" 2>/dev/null && chmod 600 "$DATADIR/runtime.pre-airports.bak" 2>/dev/null || true
  fi
  _ac_regbak="$DATADIR/airports.rollback.$$"
  _ac_runbak="$DATADIR/runtime.rollback.$$"
  tproxy_temp_register "$_ac_regbak" "$_ac_runbak"
  if ! chmod 600 "$_ac_newreg" || ! cp "$AIRPORTS_FILE" "$_ac_regbak" 2>/dev/null || ! cp "$_ac_runtime" "$_ac_runbak" 2>/dev/null; then
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  if ! mv "$_ac_newreg" "$AIRPORTS_FILE"; then
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  if ! mv "$_ac_tmp" "$_ac_runtime"; then
    mv "$_ac_regbak" "$AIRPORTS_FILE" 2>/dev/null || true
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return 1
  fi
  reconcile 1
  _ac_rc=$?
  if [ "$_ac_rc" != 0 ]; then
    mv "$_ac_regbak" "$AIRPORTS_FILE" 2>/dev/null || true
    mv "$_ac_runbak" "$_ac_runtime" 2>/dev/null || true
    reconcile 1 >/dev/null 2>&1 || true
    tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
    return "$_ac_rc"
  fi
  tproxy_temp_cleanup "$_ac_newreg" "$_ac_tmp" "$_ac_regbak" "$_ac_runbak" || true
  return 0
}

airports_next_id() {
  _n=1
  while [ "$_n" -lt 100 ]; do
    if ! airport_exists "air$_n"; then printf 'air%s' "$_n"; return 0; fi
    _n=$((_n + 1))
  done
  return 1
}

# Add reads exactly two lines from stdin: display name, subscription URL.
# Output is status JSON only; URL is never echoed.
airport_add_from_stdin() {
  IFS= read -r _name || return 1
  IFS= read -r _url || return 1
  _name=$(printf '%s' "$_name" | tr -d '\r')
  valid_airport_name "$_name" || { airport_error_json "机场名称无效（1-40 字符，不能包含控制字符）"; return 1; }
  valid_airport_url "$_url" || { airport_error_json "订阅链接必须是严格合法的 https:// 地址（合法主机/IP与端口、无凭据、控制/Unicode格式字符、空白、反斜杠或占位符）"; return 1; }
  airports_ensure_registry || { airport_error_json "无法初始化机场订阅表"; return 1; }
  _id=$(airports_next_id) || { airport_error_json "已达到最大机场数量"; return 1; }
  _tmp="$AIRPORTS_FILE.tmp.$$"
  tproxy_temp_register "$_tmp"
  if ! cp "$AIRPORTS_FILE" "$_tmp" || ! printf '%s\t%s\t%s\n' "$_id" "$_name" "$_url" >> "$_tmp" || ! chmod 600 "$_tmp"; then
    tproxy_temp_cleanup "$_tmp" || true
    airport_error_json "无法写入机场订阅临时文件"
    return 1
  fi
  if ! airports_commit_registry "$_tmp"; then
    tproxy_temp_cleanup "$_tmp" || true
    airport_error_json "新订阅配置校验或启动失败，已保留原配置"
    return 1
  fi
  printf '{"ok":true,"id":"%s","name":"%s","count":%d}\n' "$_id" "$(json_escape "$_name")" "$(airport_count)"
}

airport_delete() {
  _del="$1"
  valid_airport_id "$_del" && airport_exists "$_del" || { airport_error_json "机场不存在"; return 1; }
  [ "$(airport_count)" -gt 1 ] || { airport_error_json "至少保留一个机场订阅"; return 1; }
  _tmp="$AIRPORTS_FILE.tmp.$$"
  tproxy_temp_register "$_tmp"
  if ! "$BUSYBOX" awk -F '\t' -v id="$_del" '$1 != id' "$AIRPORTS_FILE" > "$_tmp" || ! chmod 600 "$_tmp"; then
    tproxy_temp_cleanup "$_tmp" || true
    airport_error_json "无法写入删除后的机场订阅临时文件"
    return 1
  fi
  if ! airports_commit_registry "$_tmp"; then
    tproxy_temp_cleanup "$_tmp" || true
    airport_error_json "删除后配置校验或启动失败，已保留原配置"
    return 1
  fi
  _wdir="$PROFILES_DIR/${ACTIVE_PROFILE:-main}/workdir"
  rm -f "$_wdir/${_del}_provider.yaml" "$_wdir/${_del}_stable_provider.yaml" "$_wdir/${_del}_ai_provider.yaml"
  printf '{"ok":true,"id":"%s","count":%d}\n' "$_del" "$(airport_count)"
}

# Refresh/check one airport through mihomo's authenticated provider API.
# Original provider success means the subscription is usable; clones are also
# refreshed so stable/AI pools update immediately. No URL/secret is output.
airport_refresh() {
  _rid="$1"
  valid_airport_id "$_rid" && airport_exists "$_rid" || { airport_error_json "机场不存在"; return 1; }
  if ! is_mihomo_running; then airport_error_json "代理内核未运行，请先启动代理"; return 1; fi
  _ok_orig=0; _ok_stable=0; _ok_ai=0; _done=0
  _attempts_orig=0; _attempts_stable=0; _attempts_ai=0
  for _kind in original stable ai; do
    case "$_kind" in
      original) _suffix="" ;;
      stable) _suffix="_stable" ;;
      ai) _suffix="_ai" ;;
    esac
    _provider="${_rid}${_suffix}"
    _attempt=0; _provider_ok=0
    while [ "$_attempt" -lt 3 ]; do
      _attempt=$((_attempt + 1))
      if API_TIMEOUT=20 mihomo_api_request PUT "/providers/proxies/$_provider"; then
        _provider_ok=1
        break
      fi
      [ "$_attempt" -lt 3 ] && sleep 1
    done
    case "$_kind" in
      original) _attempts_orig=$_attempt; _ok_orig=$_provider_ok ;;
      stable) _attempts_stable=$_attempt; _ok_stable=$_provider_ok ;;
      ai) _attempts_ai=$_attempt; _ok_ai=$_provider_ok ;;
    esac
    if [ "$_provider_ok" = 1 ]; then
      _done=$((_done + 1))
    fi
    sleep 1
  done
  _j_orig=false; [ "$_ok_orig" = 1 ] && _j_orig=true
  _j_stable=false; [ "$_ok_stable" = 1 ] && _j_stable=true
  _j_ai=false; [ "$_ok_ai" = 1 ] && _j_ai=true
  _j_full=false; [ "$_done" = 3 ] && _j_full=true
  _j_error=""
  [ "$_ok_orig" = 1 ] || _j_error=',"error":"订阅更新失败或机场不可用"'
  printf '{"ok":%s,"id":"%s","original":{"ok":%s,"attempts":%d},"stable":{"ok":%s,"attempts":%d},"ai":{"ok":%s,"attempts":%d},"refreshed":%d,"total":3,"full":%s%s}\n' \
    "$_j_orig" "$_rid" "$_j_orig" "$_attempts_orig" "$_j_stable" "$_attempts_stable" "$_j_ai" "$_attempts_ai" "$_done" "$_j_full" "$_j_error"
  if [ "$_ok_orig" = 1 ]; then return 0; fi
  return 1
}

airports_list_json() {
  airports_ensure_registry || { printf '{"airports":[]}\n'; return 1; }
  printf '{"airports":['
  _first=1
  while IFS="$AIRPORTS_TAB" read -r _id _name _url; do
    [ -n "$_id" ] || continue
    valid_airport_id "$_id" || continue
    if [ "$_first" = 1 ]; then _first=0; else printf ','; fi
    printf '{"id":"%s","name":"%s"}' "$_id" "$(json_escape "$_name")"
  done < "$AIRPORTS_FILE"
  printf ']}\n'
}

# Uninstall policy: runtime.pre-airports.bak is retained for the whole module
# lifetime (never registered as a transient), and removed by this hook together
# with the airport registry and any leftover auth/API/runtime/rollback files.
cleanup_uninstall_airport_state() {
  rm -f -- "$DATADIR/runtime.pre-airports.bak" "$AIRPORTS_FILE" \
    "$DATADIR"/airports.tsv.tmp.* "$DATADIR"/airports.rollback.* \
    "$DATADIR"/runtime.rollback.* "$RUNDIR"/api.out \
    "$RUNDIR"/api-auth.*.cfg "$RUNDIR"/api-response.*.out \
    "$RUNDIR"/nodes-auth.*.cfg "$RUNDIR"/nodes-groups.*.json \
    "$RUNDIR"/nodes-providers.*.json "$RUNDIR"/refresh-auth.*.cfg 2>/dev/null || true
  for _cu_dir in "$PROFILES_DIR"/*; do
    [ -d "$_cu_dir" ] || continue
    rm -f -- "$_cu_dir"/runtime.airports.tmp.* 2>/dev/null || true
  done
  return 0
}
