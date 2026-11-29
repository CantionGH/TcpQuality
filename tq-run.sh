#!/usr/bin/env bash
# 分散测速包装：拉取上游核心 -> 应用 spread-speedtest.patch -> 运行
# 用法：
#   bash tq-run.sh check   仅做默认检测（路由、丢包），不测速
#   bash tq-run.sh speed   单线程测速（北京、上海、广东一次运行），探测之间固定 60 秒间隔
# 环境变量：
#   TQ_DIR                                工作目录，默认 /root/tq
#   TQ_PROBE_GAP_MIN / TQ_PROBE_GAP_MAX  探测之间的间隔秒数，默认 60 / 60（未选其他测试时固定等待 1 分钟）
#   TQ_UPLOAD=1                           按正常流程上传结果（默认 0，附加 --no-rank-upload）
#   TQ_GAP_HOOK                           探测间隔内执行的小流量钩子；默认 tq-light.sh（ICMP 小包），设为空字符串可关闭
#   TQ_NO_HOOK=1                          等同于 TQ_GAP_HOOK=""
#   TQ_START_DELAY                        测速开始前的等待秒数（用于四台错开启动，默认 0）
set -u
export TERM="${TERM:-xterm}"

TQ_DIR="${TQ_DIR:-/root/tq}"
UPSTREAM_RAW="${UPSTREAM_RAW:-https://raw.githubusercontent.com/ibsgss/TcpQuality/main}"
export TQ_PROBE_GAP_MIN="${TQ_PROBE_GAP_MIN:-60}"
export TQ_PROBE_GAP_MAX="${TQ_PROBE_GAP_MAX:-60}"
SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
if [ "${TQ_NO_HOOK:-0}" = 1 ]; then
  export TQ_GAP_HOOK=""
elif [ -z "${TQ_GAP_HOOK+x}" ]; then
  export TQ_GAP_HOOK="bash $SCRIPT_DIR/tq-light.sh"
fi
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
    if [ "${TQ_START_DELAY:-0}" -gt 0 ] 2>/dev/null; then
      echo "[*] 错开启动，等待 ${TQ_START_DELAY}s"
      sleep "$TQ_START_DELAY"
    fi
    echo "[*] 单线程测速（北京、上海、广东）开始 $(date '+%F %T')"
    bash "$CORE" --only-speedtest -bj -sh -gd "${upload_args[@]}"
    echo "[*] 完成 $(date '+%F %T')"
    ;;
  *)
    echo "用法：bash tq-run.sh check|speed" >&2
    exit 1
    ;;
esac
