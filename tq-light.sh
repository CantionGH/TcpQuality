#!/usr/bin/env bash
# 探测间隔内的小流量钩子（由 tq-run.sh speed 默认启用）：
# 对下一次探测的目标 IP 发 5 个 ICMP 小包，记录延迟与丢包到 light-samples.log，不占用带宽。
ip="${TQ_PROBE_IP:-}"
[ -n "$ip" ] || exit 0
log="${TQ_LIGHT_LOG:-/root/tq/light-samples.log}"
out=$(ping -c 5 -i 0.5 -W 2 "$ip" 2>/dev/null | tail -2 | tr '\n' ' ')
printf '%s %s %s\n' "$(date '+%F %T')" "$ip" "${out:-no-reply}" >> "$log"
