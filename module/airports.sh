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
  [ "$(printf '%s' "$_an" | tr -d '\000-\037\177')" = "$_an" ]
}

valid_airport_url() {
  _au="$1"
  [ "${#_au}" -ge 12 ] && [ "${#_au}" -le 2048 ] || return 1
  case "$_au" in https://*) ;; *) return 1 ;; esac
  case "$_au" in *[[:space:]]*|*\"*|*\\*) return 1 ;; esac
  return 0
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
  _ar_secret=$(cat "$SECRET_FILE" 2>/dev/null)
  api_secret_valid "$_ar_secret" || return 1
  [ -r "$AIRPORTS_LAYOUT" ] || return 1
  "$BUSYBOX" awk -v secret="$_ar_secret" -f "$MODDIR/runtime.awk" "$_ar_registry" "$AIRPORTS_LAYOUT" > "$_ar_output" || return 1
  chmod 600 "$_ar_output" 2>/dev/null || return 1
  return 0
}

# Caller holds op.lock. Validates generated runtime and restarts mihomo before
# atomically installing registry+runtime. On failure original files stay intact.
airports_commit_registry() {
  _ac_newreg="$1"
  _ac_profile="${ACTIVE_PROFILE:-main}"
  _ac_runtime="$PROFILES_DIR/$_ac_profile/runtime.yaml"
  valid_id "$_ac_profile" || return 1
  ensure_profile_workdir "$_ac_profile" || return 1
  _ac_tmp="$PROFILES_DIR/$_ac_profile/runtime.airports.tmp.$$"
  airports_render_runtime "$_ac_newreg" "$_ac_tmp" || { rm -f "$_ac_tmp"; return 1; }
  validate_runtime_semantics "$_ac_tmp" || { rm -f "$_ac_tmp"; return 1; }
  if ! "$BIN" -t -d "$PROFILES_DIR/$_ac_profile/workdir" -f "$_ac_tmp" >/dev/null 2>&1; then
    rm -f "$_ac_tmp"
    return 1
  fi
  if [ ! -f "$DATADIR/runtime.pre-airports.bak" ]; then
    cp "$_ac_runtime" "$DATADIR/runtime.pre-airports.bak" 2>/dev/null && chmod 600 "$DATADIR/runtime.pre-airports.bak" 2>/dev/null || true
  fi
  chmod 600 "$_ac_newreg" || { rm -f "$_ac_tmp"; return 1; }
  _ac_regbak="$DATADIR/airports.rollback.$$"
  _ac_runbak="$DATADIR/runtime.rollback.$$"
  cp "$AIRPORTS_FILE" "$_ac_regbak" 2>/dev/null || { rm -f "$_ac_tmp"; return 1; }
  cp "$_ac_runtime" "$_ac_runbak" 2>/dev/null || { rm -f "$_ac_tmp" "$_ac_regbak"; return 1; }
  mv "$_ac_newreg" "$AIRPORTS_FILE" || { rm -f "$_ac_tmp" "$_ac_regbak" "$_ac_runbak"; return 1; }
  mv "$_ac_tmp" "$_ac_runtime" || { mv "$_ac_regbak" "$AIRPORTS_FILE"; rm -f "$_ac_runbak"; return 1; }
  reconcile 1
  _ac_rc=$?
  if [ "$_ac_rc" != 0 ]; then
    mv "$_ac_regbak" "$AIRPORTS_FILE"
    mv "$_ac_runbak" "$_ac_runtime"
    reconcile 1 >/dev/null 2>&1 || true
    return "$_ac_rc"
  fi
  rm -f "$_ac_regbak" "$_ac_runbak"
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
  _url=$(printf '%s' "$_url" | tr -d '\r')
  valid_airport_name "$_name" || { airport_error_json "机场名称无效（1-40 字符，不能包含控制字符）"; return 1; }
  valid_airport_url "$_url" || { airport_error_json "订阅链接必须是合法 https:// 地址且不含空白、引号或反斜杠"; return 1; }
  airports_ensure_registry || { airport_error_json "无法初始化机场订阅表"; return 1; }
  _id=$(airports_next_id) || { airport_error_json "已达到最大机场数量"; return 1; }
  _tmp="$AIRPORTS_FILE.tmp.$$"
  cp "$AIRPORTS_FILE" "$_tmp" || return 1
  printf '%s\t%s\t%s\n' "$_id" "$_name" "$_url" >> "$_tmp"
  chmod 600 "$_tmp"
  if ! airports_commit_registry "$_tmp"; then
    rm -f "$_tmp"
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
  "$BUSYBOX" awk -F '\t' -v id="$_del" '$1 != id' "$AIRPORTS_FILE" > "$_tmp" || { rm -f "$_tmp"; return 1; }
  chmod 600 "$_tmp"
  if ! airports_commit_registry "$_tmp"; then
    rm -f "$_tmp"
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
  _ok_orig=0; _done=0
  for _suffix in "" "_stable" "_ai"; do
    _provider="${_rid}${_suffix}"
    _attempt=1; _provider_ok=0
    while [ "$_attempt" -le 3 ]; do
      if API_TIMEOUT=20 mihomo_api_request PUT "/providers/proxies/$_provider"; then
        _provider_ok=1
        break
      fi
      [ "$_attempt" -lt 3 ] && sleep 1
      _attempt=$((_attempt + 1))
    done
    if [ "$_provider_ok" = 1 ]; then
      _done=$((_done + 1))
      [ -n "$_suffix" ] || _ok_orig=1
    fi
    sleep 1
  done
  if [ "$_ok_orig" = 1 ]; then
    printf '{"ok":true,"id":"%s","refreshed":%d,"total":3,"full":%s}\n' "$_rid" "$_done" "$([ "$_done" = 3 ] && echo true || echo false)"
    return 0
  fi
  printf '{"ok":false,"id":"%s","refreshed":%d,"total":3,"error":"订阅更新失败或机场不可用"}\n' "$_rid" "$_done"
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
