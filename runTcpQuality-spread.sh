#!/usr/bin/env bash
# TcpQuality 分散测速入口（单文件）
# 交互选择：检测 / 单线程测速 / 先检测再测速；是否上传结果；是否启用间隔内小流量钩子；开始延迟；探测间隔
# 用法：
#   bash <(curl -fsSL https://raw.githubusercontent.com/CantionGH/TcpQuality/spread-speedtest/runTcpQuality-spread.sh)
# 无终端（如 nohup）或不想交互时，用环境变量指定，未设置的项取默认值：
#   MODE=check|speed|both  UPLOAD=1|0  HOOK=1|0  START_DELAY=秒  PROBE_GAP=秒
#   例：MODE=speed UPLOAD=1 HOOK=1 nohup bash runTcpQuality-spread.sh > run.log 2>&1 &
set -u
export TERM="${TERM:-xterm}"

TQ_DIR="${TQ_DIR:-/root/tq}"
UPSTREAM_RAW="${UPSTREAM_RAW:-https://raw.githubusercontent.com/ibsgss/TcpQuality/main}"
ORIG="$TQ_DIR/runTcpQuality-core.sh"
CORE="$TQ_DIR/runTcpQuality-core-spread.sh"
LIGHT="$TQ_DIR/tq-light.sh"

# 有终端则交互提问，否则取环境变量或默认值
ask() {
  local prompt="$1" default="$2" ans=""
  if [ -r /dev/tty ] && [ -z "${NONINTERACTIVE:-}" ]; then
    read -r -p "$prompt [$default]: " ans < /dev/tty || ans=""
    printf '\n' >&2
  fi
  printf '%s' "${ans:-$default}"
}

choose_options() {
  local m u h d g
  m="${MODE:-}"
  if [ -z "$m" ]; then
    echo "TcpQuality 分散测速"
    echo "  1) 检测（回程路由 + 丢包，不测速）"
    echo "  2) 单线程测速（北京/上海/广东，探测之间分散）"
    echo "  3) 先检测，再测速"
    case "$(ask '请选择' 2)" in
      1) m=check ;; 3) m=both ;; *) m=speed ;;
    esac
  fi
  u="${UPLOAD:-}"
  [ -n "$u" ] || { [ "$(ask '结果是否上传到在线报告链接？(1=是 0=否)' 1)" = 1 ] && u=1 || u=0; }
  h="${HOOK:-}"
  d="${START_DELAY:-}"
  g="${PROBE_GAP:-}"
  if [ "$m" != check ]; then
    [ -n "$h" ] || { [ "$(ask '探测间隔内启用小流量钩子（ICMP 小包采样）？(1=是 0=否)' 1)" = 1 ] && h=1 || h=0; }
    [ -n "$d" ] || d=$(ask '开始前等待秒数（多台错开启动用，0=立即）' 0)
    [ -n "$g" ] || g=$(ask '探测之间的间隔秒数' 60)
  fi
  MODE_SEL=$m; UPLOAD_SEL=$u; HOOK_SEL=${h:-0}; DELAY_SEL=${d:-0}; GAP_SEL=${g:-60}
  [[ "$DELAY_SEL" =~ ^[0-9]+$ ]] || DELAY_SEL=0
  [[ "$GAP_SEL" =~ ^[0-9]+$ ]] || GAP_SEL=60
}

write_embedded() {
  mkdir -p "$TQ_DIR"
  cat > "$TQ_DIR/spread-speedtest.patch" <<'PATCH_EOF'
--- a/runTcpQuality-core.sh
+++ b/runTcpQuality-core.sh
@@ -5561,8 +5561,36 @@
   } > "$debug_dir/${name}.meta.txt" 2>/dev/null || true
 }
 
+# 魔改：探测之间的间隔（默认 60 秒，首次探测前不等）。
+# TQ_GAP_HOOK 若设置，间隔内执行该命令（超时不超过间隔长度，输出走 stderr），剩余时间再 sleep。
+# 钩子可读取 TQ_PROBE_IP（下一次探测的目标 IP）。
+# TQ_PROBE_GAP_MIN / TQ_PROBE_GAP_MAX 单位秒，默认 60 / 60
+speedtest_probe_gap() {
+  local probe_ip="${1:-}" min="${TQ_PROBE_GAP_MIN:-60}" max="${TQ_PROBE_GAP_MAX:-60}" gap seq=0 started used
+  local state="${RESULT_DIR:-/tmp}/probe-gap-seq"
+  [[ "$min" =~ ^[0-9]+$ ]] || min=60
+  [[ "$max" =~ ^[0-9]+$ ]] || max=60
+  [ "$max" -ge "$min" ] || max="$min"
+  [ -f "$state" ] && seq=$(cat "$state")
+  printf '%s' $((seq + 1)) > "$state"
+  [ "$seq" -eq 0 ] && return 0
+  gap=$(( min + RANDOM % (max - min + 1) ))
+  if [ -n "${TQ_GAP_HOOK:-}" ]; then
+    started=$(date +%s)
+    printf '\r  \033[2m测速间隔 %ss（间隔内执行小流量钩子）…\033[0m   ' "$gap" >&2
+    TQ_PROBE_IP="$probe_ip" timeout "$gap" bash -c "$TQ_GAP_HOOK" >&2 2>/dev/null || true
+    used=$(( $(date +%s) - started ))
+    [ "$used" -lt "$gap" ] && sleep $(( gap - used ))
+  else
+    printf '\r  \033[2m测速间隔 %ss…\033[0m   ' "$gap" >&2
+    sleep "$gap"
+  fi
+  printf '\r\033[2K' >&2
+}
+
 speedtest_run_probe() {
   local probe_type="$1" output_file="$2" server_ip="$3"
+  speedtest_probe_gap "$server_ip"
   local before after nstat_retrans retrans start_bytes end_bytes start_packets end_packets packet_delta delta_bytes counter_enabled
   local host key size timeout meta raw_file exit_code result parsed transfer_bytes partial_timeout probe_pid
   local tcp_info_file tcp_info_available=0 tcp_info_retrans=0
PATCH_EOF
  cat > "$LIGHT" <<'LIGHT_EOF'
#!/usr/bin/env bash
# 探测间隔内的小流量钩子（由 tq-run.sh speed 默认启用）：
# 对下一次探测的目标 IP 发 5 个 ICMP 小包，记录延迟与丢包到 light-samples.log，不占用带宽。
ip="${TQ_PROBE_IP:-}"
[ -n "$ip" ] || exit 0
log="${TQ_LIGHT_LOG:-/root/tq/light-samples.log}"
out=$(ping -c 5 -i 0.5 -W 2 "$ip" 2>/dev/null | tail -2 | tr '\n' ' ')
printf '%s %s %s\n' "$(date '+%F %T')" "$ip" "${out:-no-reply}" >> "$log"
LIGHT_EOF
  chmod 0755 "$LIGHT"
}

prepare_core() {
  mkdir -p "$TQ_DIR"
  if ! curl -fsSL --retry 3 --connect-timeout 15 "$UPSTREAM_RAW/runTcpQuality-core.sh" -o "$ORIG"; then
    echo "[X] 下载上游核心失败" >&2
    exit 1
  fi
  if ! command -v patch >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq patch >/dev/null 2>&1 || {
      echo "[X] 缺少 patch 且安装失败" >&2
      exit 1
    }
  fi
  write_embedded
  if ! patch -s -o "$CORE" "$ORIG" < "$TQ_DIR/spread-speedtest.patch"; then
    echo "[X] 补丁应用失败（上游核心可能已变更，需要更新补丁）" >&2
    exit 1
  fi
  chmod 0755 "$CORE"
}

run_check() {
  local args=(--no-rank-upload)
  [ "$UPLOAD_SEL" = 1 ] && args=()
  echo "[*] 检测开始 $(date '+%F %T')"
  bash "$CORE" "${args[@]}"
  echo "[*] 检测结束 $(date '+%F %T')"
}

run_speed() {
  local args=(--no-rank-upload) hook=""
  [ "$UPLOAD_SEL" = 1 ] && args=()
  [ "$HOOK_SEL" = 1 ] && hook="bash $LIGHT"
  if [ "$DELAY_SEL" -gt 0 ]; then
    echo "[*] 错开启动，等待 ${DELAY_SEL}s"
    sleep "$DELAY_SEL"
  fi
  echo "[*] 单线程测速开始 $(date '+%F %T')（间隔 ${GAP_SEL}s，小流量钩子：$([ -n "$hook" ] && echo 开 || echo 关)）"
  TQ_PROBE_GAP_MIN="$GAP_SEL" TQ_PROBE_GAP_MAX="$GAP_SEL" TQ_GAP_HOOK="$hook" \
    bash "$CORE" --only-speedtest -bj -sh -gd "${args[@]}"
  echo "[*] 测速结束 $(date '+%F %T')"
}

main() {
  choose_options
  echo "[*] 选项：模式=$MODE_SEL 上传=$UPLOAD_SEL 钩子=$HOOK_SEL 开始延迟=${DELAY_SEL}s 间隔=${GAP_SEL}s"
  prepare_core
  if [ "${PREPARE_ONLY:-0}" = 1 ]; then
    echo "[*] 仅准备完成（PREPARE_ONLY=1）：$CORE"
    return 0
  fi
  case "$MODE_SEL" in
    check) run_check ;;
    speed) run_speed ;;
    both)  run_check; run_speed ;;
  esac
}

main "$@"
