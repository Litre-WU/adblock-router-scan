#!/bin/sh
# ============================================================
# 路由器端：生成广告域名订阅源并推送到 GitHub
# 每天 08:00 由路由器 cron 触发
# 依赖：curl、awk（base64 用 awk 实现，无需 openssl）
# 凭据：/etc/adblock-auto/gh_token（chmod 600）
# ============================================================

BASE=/etc/adblock-auto
TOKEN_FILE=$BASE/gh_token
B64AWK=$BASE/b64.awk
REPO=Litre-WU/adblock-router-scan
BRANCH=main
LOG=$BASE/log/subscription.log
TMP=/tmp/sub-$$

mkdir -p "$BASE/log"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

[ -f "$TOKEN_FILE" ] || { log "缺少 token 文件"; exit 1; }
[ -f "$B64AWK" ] || { log "缺少 b64.awk"; exit 1; }
TOKEN=$(cat "$TOKEN_FILE")
[ -n "$TOKEN" ] || { log "token 为空"; exit 1; }

# ---------- 1. 取规则 ----------
DOM=$TMP.domains
grep '^local=/' /etc/dnsmasq.conf 2>/dev/null | sed 's|^local=/||;s|/$||' | sort -u > "$DOM"
CNT=$(wc -l < "$DOM")
if [ "$CNT" -lt 10 ]; then
  log "规则数异常 ($CNT)，放弃"
  rm -f "$DOM"; exit 1
fi

TS=$(date '+%Y-%m-%d %H:%M +08:00')
hdr() {
  echo "# 路由器广告域名订阅源"
  echo "# 条目数: $CNT"
  echo "# 更新: $TS"
  echo "# 来源: https://github.com/$REPO"
  echo "# 说明: 覆盖番茄小说/高德/萤石/央视频/咪咕/酷安/抖音短剧等 App 的广告域名"
}

# ---------- 2. 生成四种格式 ----------
hdr > "$TMP.domains.txt";  cat "$DOM" >> "$TMP.domains.txt"
hdr > "$TMP.adblock.txt";  sed 's/^/||/; s/$/^/' "$DOM" >> "$TMP.adblock.txt"
hdr > "$TMP.hosts.txt";    sed 's/^/0.0.0.0 /' "$DOM" >> "$TMP.hosts.txt"
{ hdr; echo "# 用法: 追加到 /etc/dnsmasq.conf 后重启 dnsmasq"; } > "$TMP.dnsmasq.conf"
sed 's|^|local=/|; s|$|/|' "$DOM" >> "$TMP.dnsmasq.conf"

# ---------- 3. 上传 ----------
upload() {
  path=$1; file=$2
  b64=$(LC_ALL=C awk -f "$B64AWK" "$file")
  [ -n "$b64" ] || { log "base64 失败: $path"; return 1; }

  sha=$(curl -sS --http1.1 --max-time 25 -H "Authorization: Bearer $TOKEN" \
        "https://api.github.com/repos/$REPO/contents/$path?ref=$BRANCH" 2>/dev/null \
        | sed -n 's/.*"sha": *"\([0-9a-f]\{40\}\)".*/\1/p' | head -1)

  # body 可能达数百 KB（规则多时），必须走文件，否则 -d "$body" 触发 ARG_MAX
  BODYF=$BASE/.gh-body.$$
  if [ -n "$sha" ]; then
    printf '{"message":"chore: 更新 %s (%s 条, %s)","content":"%s","sha":"%s","branch":"%s"}' \
           "$path" "$CNT" "$(date +%F)" "$b64" "$sha" "$BRANCH" > "$BODYF"
  else
    printf '{"message":"chore: 新增 %s (%s 条, %s)","content":"%s","branch":"%s"}' \
           "$path" "$CNT" "$(date +%F)" "$b64" "$BRANCH" > "$BODYF"
  fi

  resp=$(curl -sS --http1.1 --max-time 120 -X PUT \
         -H "Authorization: Bearer $TOKEN" \
         -H "Accept: application/vnd.github+json" \
         -H "Content-Type: application/json" \
         --data-binary "@$BODYF" \
         "https://api.github.com/repos/$REPO/contents/$path" 2>/dev/null)
  rm -f "$BODYF"

  case "$resp" in
    *'"content"'*) log "  OK $path"; return 0 ;;
    *) msg=$(echo "$resp" | tr -d '\n' | sed -n 's/.*"message": *"\([^"]*\)".*/\1/p'); log "  FAIL $path: $msg"; return 1 ;;
  esac
}

OK=0; FAIL=0
for pair in "domains.txt:$TMP.domains.txt" "adblock.txt:$TMP.adblock.txt" \
            "hosts.txt:$TMP.hosts.txt" "dnsmasq.conf:$TMP.dnsmasq.conf"; do
  p=${pair%%:*}; f=${pair#*:}
  if upload "subscription/$p" "$f"; then OK=$((OK+1)); else FAIL=$((FAIL+1)); fi
done

rm -f "$TMP".* "$TMP".domains

if [ "$FAIL" -eq 0 ]; then
  log "完成: $CNT 条, 4 个文件全部推送成功"
else
  log "部分失败: 成功 $OK, 失败 $FAIL"
  exit 1
fi
