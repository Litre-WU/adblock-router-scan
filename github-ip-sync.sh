#!/bin/sh
# ============================================================
# GitHub DNS 优选：探测候选 IP，把可用的写进 dnsmasq address=
# 背景：github.com 的 DNS 被污染，且可用 IP 会抖动
# 用法: github-ip-sync.sh [--dry-run]
# ============================================================
BASE=/etc/adblock-auto
CONF=/etc/dnsmasq.conf
LOG=$BASE/log/github-ip-sync.log

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# 域名:候选IP(逗号分隔) —— 按域名分组，优先级从左到右
DOMAINS="
github.com:20.233.83.153,140.82.121.3,20.205.243.166,140.82.112.3,20.205.243.169,20.233.83.151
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

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

pick() {
  dom=$1; ips=$2
  for ip in $(echo "$ips" | tr ',' ' '); do
    # github.com 必须返回 HTML；text/plain 的 "OK" 是边缘健康检查端点，不是真首页
    # 其他子域根路径返回 404/302 属正常，只要求非 000
    out=$(curl -sS -o /dev/null -w "%{http_code} %{content_type}" --resolve "$dom:443:$ip" --max-time 6 "https://$dom" 2>/dev/null)
    code=${out%% *}
    case "$code" in
      ""|000) continue ;;
    esac
    if [ "$dom" = "github.com" ]; then
      case "$out" in
        *text/html*|*application/xhtml*) echo "$ip"; return 0 ;;
      esac
    else
      echo "$ip"; return 0
    fi
  done
  return 1
}

NEW=""
CHANGED=0
for entry in $DOMAINS; do
  dom=${entry%%:*}; ips=${entry#*:}
  cur=$(sed -n "s|^address=/$dom/\(.*\)|\1|p" "$CONF" | head -1)
  best=$(pick "$dom" "$ips")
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
    log "  更新 $dom: ${cur:-无} -> $best"
    NEW="${NEW}address=/$dom/$best
"
  fi
done

if [ "$CHANGED" = "0" ]; then
  log "无需变更"
  exit 0
fi

if [ "$DRY" = "1" ]; then
  log "DRY-RUN 未生效"
  echo "$NEW"
  exit 0
fi

cp "$CONF" "$CONF.bak-ghip-$(date +%Y%m%d-%H%M%S)" 2>/dev/null
sed -i "/==== GITHUB dns-fix/,/==== end GITHUB dns-fix ====/d" "$CONF"
{
  echo ""
  echo "# ==== GITHUB dns-fix (updated $(date +%F)) ===="
  printf '%s' "$NEW"
  echo "# ==== end GITHUB dns-fix ===="
} >> "$CONF"

/etc/init.d/dnsmasq restart >/dev/null 2>&1
sleep 3
if pgrep -f "dnsmasq -C" >/dev/null 2>&1; then
  log "已生效"
else
  log "dnsmasq 异常，回滚"
  BAK=$(ls -t "$CONF".bak-ghip-* 2>/dev/null | head -1)
  [ -n "$BAK" ] && cp "$BAK" "$CONF"
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
fi
