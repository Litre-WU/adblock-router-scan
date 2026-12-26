#!/bin/sh
# ============================================================
# GitHub DNS 优选：探测候选 IP，把可用的写进 dnsmasq address=
# 背景：github.com 的 DNS 被污染，且可用 IP 会抖动
#
# 稳定性设计（避免频繁切换导致解析中断）：
#   1. 当前 IP 优先 —— 连续 3 次探测都失败才认为它挂了
#   2. 候选 IP 也要 2 次探测成功才采用（过滤瞬时抖动）
#   3. 只有真的变了才重启 dnsmasq（重启有数秒解析窗口）
#   4. 新配置写入前先确认 dnsmasq 能正常起来，失败自动回滚
#
# 用法: github-ip-sync.sh [--dry-run] [--force]
#   --dry-run  只打印结果，不落盘
#   --force    忽略"当前 IP 可用"的粘滞逻辑，强制重选
# ============================================================
BASE=/etc/adblock-auto
CONF=/etc/dnsmasq.conf
LOG=$BASE/log/github-ip-sync.log

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# 域名:候选IP(逗号分隔) —— 顺序按历史稳定性排，越靠前越稳
DOMAINS="
github.com:140.82.121.3,20.205.243.166,140.82.112.3,20.233.83.153,20.205.243.169,20.233.83.151
api.github.com:20.205.243.168,20.205.243.167
codeload.github.com:20.205.243.165,20.247.166.65
objects.githubusercontent.com:185.199.108.133,185.199.109.133,185.199.110.133,185.199.111.133
github.githubassets.com:185.199.108.215,185.199.109.215,185.199.110.215,185.199.111.215
avatars.githubusercontent.com:185.199.108.133,185.199.109.133,185.199.110.133,185.199.111.133
camo.githubusercontent.com:185.199.109.133,185.199.108.133
user-images.githubusercontent.com:185.199.109.133,185.199.108.133
gist.githubusercontent.com:185.199.108.133,185.199.109.133
media.githubusercontent.com:185.199.110.133,185.199.109.133
github.io:185.199.109.153,185.199.108.153
uploads.github.com:20.205.243.161
"

DRY=0; FORCE=0
for a in "$@"; do
  [ "$a" = "--dry-run" ] && DRY=1
  [ "$a" = "--force" ] && FORCE=1
done

# 单次探测：成功返回 0
works() {
  dom=$1; ip=$2
  out=$(curl -sS -o /dev/null -w "%{http_code} %{content_type}" \
        --resolve "$dom:443:$ip" --max-time 6 "https://$dom" 2>/dev/null)
  code=${out%% *}
  case "$code" in ""|000) return 1 ;; esac
  if [ "$dom" = "github.com" ]; then
    # 必须返回 HTML：text/plain 的 "OK" 是边缘健康检查端点，不是真首页
    case "$out" in
      *text/html*|*application/xhtml*) return 0 ;;
      *) return 1 ;;
    esac
  fi
  # 其他子域根路径返回 404/302 属正常，只要求连得上
  return 0
}

# 重试探测：连续 n 次成功才算数（失败后短暂等待，过滤瞬时抖动）
works_retry() {
  dom=$1; ip=$2; n=$3
  i=0
  while [ $i -lt "$n" ]; do
    works "$dom" "$ip" && return 0
    i=$((i+1))
    [ $i -lt "$n" ] && sleep 2
  done
  return 1
}

NEW=""
CHANGED=0
for entry in $DOMAINS; do
  dom=${entry%%:*}; ips=${entry#*:}
  cur=$(sed -n "s|^address=/$dom/\(.*\)|\1|p" "$CONF" | head -1)

  best=""
  # 1) 粘滞：当前 IP 连续 3 次都能用就不动它
  if [ -n "$cur" ] && [ "$FORCE" = "0" ]; then
    if works_retry "$dom" "$cur" 3; then
      best=$cur
    fi
  fi

  # 2) 当前 IP 确实挂了（或强制重选），才从候选里找
  if [ -z "$best" ]; then
    for ip in $(echo "$ips" | tr ',' ' '); do
      [ "$ip" = "$cur" ] && continue
      if works_retry "$dom" "$ip" 2; then
        best=$ip
        break
      fi
    done
  fi

  if [ -z "$best" ]; then
    log "  跳过 $dom（无可用 IP，保留当前 ${cur:-无}）"
    [ -n "$cur" ] && NEW="${NEW}address=/$dom/$cur
"
    continue
  fi

  if [ "$best" = "$cur" ]; then
    NEW="${NEW}address=/$dom/$best
"
  else
    CHANGED=1
    log "  切换 $dom: ${cur:-无} -> $best"
    NEW="${NEW}address=/$dom/$best
"
  fi
done

if [ "$CHANGED" = "0" ]; then
  log "无需变更（全部粘滞在当前 IP）"
  exit 0
fi

if [ "$DRY" = "1" ]; then
  log "DRY-RUN 未生效"
  echo "$NEW"
  exit 0
fi

BAK="$CONF.bak-ghip-$(date +%Y%m%d-%H%M%S)"
cp "$CONF" "$BAK" 2>/dev/null
sed -i "/==== GITHUB dns-fix/,/==== end GITHUB dns-fix ====/d" "$CONF"
{
  echo ""
  echo "# ==== GITHUB dns-fix (updated $(date +%F)) ===="
  printf '%s' "$NEW"
  echo "# ==== end GITHUB dns-fix ===="
} >> "$CONF"

# 语法自检，失败直接回滚（避免重启后才炸）
if ! dnsmasq --test >/dev/null 2>&1; then
  log "语法错误，回滚"
  cp "$BAK" "$CONF"
  exit 1
fi

/etc/init.d/dnsmasq restart >/dev/null 2>&1
sleep 3
if pgrep -f "dnsmasq -C" >/dev/null 2>&1 && nslookup github.com 127.0.0.1 >/dev/null 2>&1; then
  log "已生效"
else
  log "dnsmasq 异常，回滚"
  cp "$BAK" "$CONF"
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
  sleep 3
  pgrep -f "dnsmasq -C" >/dev/null 2>&1 && log "  回滚后已恢复" || log "  ✗ 回滚后仍未恢复"
fi

# 只保留最近 5 个备份，避免占满 overlay
ls -t "$CONF".bak-ghip-* 2>/dev/null | tail -n +6 | xargs -r rm -f 2>/dev/null
