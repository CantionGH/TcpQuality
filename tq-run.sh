#!/usr/bin/env bash
# 分散测速包装：拉取上游核心 -> 应用 spread-speedtest.patch -> 运行
# 用法：
#   bash tq-run.sh check   仅做默认检测（路由、丢包），不测速
#   bash tq-run.sh speed   分省单线程测速（北京 -> 上海 -> 广东），省与省之间长间隔
# 环境变量：
#   TQ_DIR                                工作目录，默认 /root/tq
#   TQ_PROBE_GAP_MIN / TQ_PROBE_GAP_MAX  每次 TOS 探测前的随机间隔秒数，默认 60~120
#   TQ_PROVINCE_GAP                       省与省之间的间隔秒数，默认 600
#   TQ_UPLOAD=1                           按正常流程上传结果（默认 0，附加 --no-rank-upload）
set -u
export TERM="${TERM:-xterm}"

TQ_DIR="${TQ_DIR:-/root/tq}"
UPSTREAM_RAW="${UPSTREAM_RAW:-https://raw.githubusercontent.com/ibsgss/TcpQuality/main}"
PROVINCE_GAP="${TQ_PROVINCE_GAP:-600}"
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
PATCH="${PATCH:-$SCRIPT_DIR/spread-speedtest.patch}"
ORIG="$TQ_DIR/runTcpQuality-core.sh"
CORE="$TQ_DIR/runTcpQuality-core-spread.sh"
mode="${1:-check}"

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
  if ! patch -s -o "$CORE" "$ORIG" < "$PATCH"; then
    echo "[X] 补丁应用失败（上游核心可能已变更，需要更新补丁）" >&2
    exit 1
  fi
  chmod 0755 "$CORE"
}

prepare_core

upload_args=(--no-rank-upload)
[ "${TQ_UPLOAD:-0}" = 1 ] && upload_args=()

case "$mode" in
  check)
    exec bash "$CORE" "${upload_args[@]}"
    ;;
  speed)
    provinces=(-bj -sh -gd)
    total=${#provinces[@]}
    i=0
    for p in "${provinces[@]}"; do
      i=$((i + 1))
      echo "[*] ($i/$total) 测速省份 $p  $(date '+%F %T')"
      bash "$CORE" --only-speedtest "$p" "${upload_args[@]}"
      if [ "$i" -lt "$total" ]; then
        echo "[*] 省间等待 ${PROVINCE_GAP}s"
        sleep "$PROVINCE_GAP"
      fi
    done
    echo "[*] 完成 $(date '+%F %T')"
    ;;
  *)
    echo "用法：bash tq-run.sh check|speed" >&2
    exit 1
    ;;
esac
