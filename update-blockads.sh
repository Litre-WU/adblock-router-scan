#!/bin/sh
# ============================================================
# BLOCKADS 订阅源更新：拉上游 → 提取域名 → 去重 → 内联替换 BLOCKADS 段
# 上游：AdGuard Base + EasyList（filters.adtidy.org / easylist.to）
# 安全：备份 + 条数下限保护 + 语法检查 + 失败回滚（绝不用 conf-file，ujail 读不到）
# 用法: update-blockads.sh [--dry-run]
# ============================================================
set -u
BASE=/etc/adblock-auto
CONF=/etc/dnsmasq.conf
LIST=$BASE/blockads.list
WHITE=$BASE/whitelist.txt
LOG=$BASE/log/blockads-update.log
AG_URL=https://filters.adtidy.org/extension/ublock/filters/2.txt
EL_URL=https://easylist.to/easylist/easylist.txt
MIN_NEW=1000          # 净新增低于此数视为异常，拒绝更新

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

T1=$BASE/.ag.$$; T2=$BASE/.el.$$
NEWALL=$BASE/.newall.$$; ALREADY=$BASE/.already.$$
CAND=$BASE/.cand.$$; PATW=$BASE/.patw.$$
cleanup() { rm -f "$T1" "$T2" "$NEWALL" "$ALREADY" "$CAND" "$PATW" "$BASE/.c3.$$" "$BASE/.c4.$$"; }
trap cleanup EXIT

dl() { # dl <url> <out>
  i=1
  while [ $i -le 3 ]; do
    curl -sS --http1.1 -L --max-time 200 -o "$2" "$1" 2>/dev/null && [ -s "$2" ] && return 0
    i=$((i+1)); sleep 5
  done
  return 1
}

# ---------- 1. 下载上游 ----------
dl "$AG_URL" "$T1" || { log "错误: AdGuard Base 下载失败"; exit 1; }
dl "$EL_URL" "$T2" || { log "错误: EasyList 下载失败"; exit 1; }

# ---------- 2. 提取纯域名规则（逐字符扫描，遇 ^/$ 截断，遇 / * : 跳过） ----------
awk -f "$BASE/extract.awk" "$T1" "$T2" | sort -u > "$NEWALL"

NRAW=$(wc -l < "$NEWALL")
log "提取: 上游域名 $NRAW 条"

# ---------- 3. 构建已拦集合 ----------
{
  [ -f /var/run/adblock-fast/dnsmasq.servers ] && sed -n 's|^server=/\([^/]*\)/$|\1|p' /var/run/adblock-fast/dnsmasq.servers
  sed "/==== BLOCKADS adblock/,/==== end BLOCKADS adblock/d" "$CONF" | sed -n 's|^local=/\([^/]*\)/$|\1|p'
} | sort -u > "$ALREADY"

# ---------- 4. 去重（busybox 无 comm，用 awk 差集） ----------
awk 'NR==FNR{b[$0]=1; next} !($0 in b)' "$ALREADY" "$NEWALL" > "$CAND"

# ---------- 5. 白名单过滤（父域匹配） ----------
sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$WHITE" | awk '{print "(^|\\.)" $1 "$"}' > "$PATW"
grep -vE -f "$PATW" "$CAND" > "$BASE/.c3.$$" 2>/dev/null || cp "$CAND" "$BASE/.c3.$$"
sort -u "$BASE/.c3.$$" > "$BASE/.c4.$$"
mv "$BASE/.c4.$$" "$BASE/.c3.$$"

NNEW=$(wc -l < "$BASE/.c3.$$")
log "去重后净新增: $NNEW 条"

if [ "$NNEW" -lt "$MIN_NEW" ]; then
  log "拒绝更新: 净新增 $NNEW < $MIN_NEW（疑似上游异常或已全覆盖）"
  exit 1
fi

if [ "$DRY" = "1" ]; then
  log "DRY-RUN 未生效，前 5 条: $(head -5 "$BASE/.c3.$$" | tr '\n' ' ')"
  exit 0
fi

# ---------- 6. 备份 + 替换 BLOCKADS 段 ----------
BK=$CONF.bak-blockads-$(date +%Y%m%d-%H%M%S)
cp "$CONF" "$BK" || { log "错误: 备份失败"; exit 1; }

sed -i "/==== BLOCKADS adblock/,/==== end BLOCKADS adblock ====/d" "$CONF"
{
  echo ""
  echo "# ==== BLOCKADS adblock (updated $(date +%Y-%m-%d)) ===="
  sed 's|^|local=/|; s|$|/|' "$BASE/.c3.$$"
  echo "# ==== end BLOCKADS adblock ===="
} >> "$CONF"

# 更新持久清单
mv "$BASE/.c3.$$" "$LIST"

# ---------- 7. 重启验证，失败回滚 ----------
/etc/init.d/dnsmasq restart >/dev/null 2>&1
sleep 4
if pgrep -f "dnsmasq -C" >/dev/null 2>&1 && nslookup www.baidu.com 127.0.0.1 >/dev/null 2>&1; then
  log "生效: BLOCKADS 段 $NNEW 条, 备份 $BK"
else
  log "错误: dnsmasq 异常，回滚到 $BK"
  cp "$BK" "$CONF"
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
  exit 1
fi
