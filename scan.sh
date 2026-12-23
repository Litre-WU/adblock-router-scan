#!/bin/sh
# ============================================================
# 路由器广告域名自动发现与拦截
# 每 10 分钟运行（06:00-22:00）：采集 DNS 查询 → 识别广告域名 → 追加拦截
# 环境：OpenWrt / busybox ash
# 用法: scan.sh [--dry-run]
# ============================================================

BASE=/etc/adblock-auto
SEEN=$BASE/domains-seen.txt
BLOCK=$BASE/auto-adblock.list
WHITE=$BASE/whitelist.txt
LOGDIR=$BASE/log
CONF=/etc/dnsmasq.conf
SECTION=AUTO
MAX_ADD=200
MAX_SEEN=20000

DRY=0
[ "$1" = "--dry-run" ] && DRY=1

mkdir -p "$BASE" "$LOGDIR"
TS=$(date +%Y%m%d-%H%M)
REPORT=$LOGDIR/$(date +%Y%m%d).log
log() { echo "$(date '+%H:%M:%S') $*" >> "$REPORT"; }

# ---------- 白名单 ----------
if [ ! -f "$WHITE" ]; then
cat > "$WHITE" <<'EOF'
# 业务域名（子域一并跳过）
ys7.com
ezvizlife.com
hikvision.com
miguvideo.com
migu.cn
cmvideo.cn
coolapk.com
yangshipin.cn
cctv.cn
cctv.com
mi.com
miui.com
xiaomi.com
mipay.com
mi-img.com
amap.com
autonavi.com
jd.com
taobao.com
tmall.com
alicdn.com
alibaba.com
aliyun.com
alipay.com
amemv.com
snssdk.com
douyinvod.com
douyinpic.com
douyinstatic.com
bytetos.com
byteimg.com
bytegecko.com
bytescm.com
zijieapi.com
fqnovel.com
fqnovelpic.com
qq.com
tencent.com
myqcloud.com
weixin.qq.com
wechat.com
baidu.com
bdurl.net
bdstatic.com
sogou.com
weibo.com
weibo.cn
163.com
126.net
netease.com
bilibili.com
hdslb.com
zhihu.com
toutiao.com
ixigua.com
kuaishou.com
gifshow.com
10086.cn
cmpassport.com
apple.com
icloud.com
mzstatic.com
aaplimg.com
akadns.net
gstatic.com
googleapis.com
google.com
gvt1.com
microsoft.com
windowsupdate.com
cloudflare.com
jsdelivr.net
github.com
ntp.org
adguard.com
adobe.com
w3.org
xml.org
schemas.android.com
android.com
kotlinlang.org
EOF
fi

# ---------- 广告特征 ----------
PAT_KNOWN='pglstatp-toutiao|pangolin-sdk-toutiao|gromore\.pangolin|gdt\.qq\.com|gdtimg\.com|mqqad\.|kwad|adkwai|ad\.kuaishou|mobads|union\.baidu|cpro\.baidustatic|anythink|sigmob|mbridge|mintegral|applovin|ironsource|vungle|chartboost|inmobi|adcolony|doubleclick|googlesyndication|adnxs|admaster|mmstat\.com|tanx\.com|alimama|cmgadx|statisticslinks|ubixioe|leadmoad|richmob|mentamob|yunxish|iggrowth|58iclick|vlion\.cn|advlion|uczzd|ggadoffline|gginvasdk|ggstaticcache|ggx[0-9]|ad-material\.ys7|adsdk[0-9]*\.'
PAT_LABEL='(^|\.)ads?[0-9]?\.|(^|\.)ads?-|(^|\.)adx[-0-9]*\.|(^|\.)adn[-0-9]*\.|(^|\.)adslot|(^|\.)adserver|(^|\.)advert|(^|\.)adservice|(^|\.)adpush|(^|\.)adcdn|(^|\.)adzone|(^|\.)adunit'

# ---------- 1. 采集 ----------
RAW=$BASE/.raw.$$
logread 2>/dev/null | grep 'query\[A\]' \
  | sed -n 's/.*query\[A\][[:space:]]\{1,\}\([^ ]*\) from.*/\1/p' \
  | tr 'A-Z' 'a-z' | grep -v '\.lan$' \
  | grep -E '^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$' | sort -u > "$RAW"

NEW=$(wc -l < "$RAW")
[ -f "$SEEN" ] || : > "$SEEN"
BEFORE=$(wc -l < "$SEEN")
[ "$NEW" -gt 0 ] && { cat "$RAW" >> "$SEEN"; sort -u "$SEEN" -o "$SEEN"; }
rm -f "$RAW"

TOTAL=$(wc -l < "$SEEN")
if [ "$TOTAL" -gt "$MAX_SEEN" ]; then
  KEEP=$((MAX_SEEN * 3 / 4))
  tail -n "$KEEP" "$SEEN" > "$SEEN.tmp" && mv "$SEEN.tmp" "$SEEN"
  log "seen 超限截断至 $KEEP"
fi
AFTER=$(wc -l < "$SEEN")
log "采集 窗口=$NEW 新增=$((AFTER-BEFORE)) 累计=$AFTER"

# ---------- 2. 白名单过滤 ----------
PATW=$BASE/.white.$$
sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$WHITE" \
  | awk '{print "(^|\\.)" $1 "$"}' > "$PATW"
grep -vE -f "$PATW" "$SEEN" > "$BASE/.c1" 2>/dev/null || cp "$SEEN" "$BASE/.c1"
rm -f "$PATW"

# ---------- 3. 排除已拦（awk 哈希，避免 16 万条循环） ----------
ALREADY=$BASE/.already.$$
{
  [ -f /var/run/adblock-fast/dnsmasq.servers ] && sed -n 's|^server=/\([^/]*\)/$|\1|p' /var/run/adblock-fast/dnsmasq.servers
  grep -v '^#' "$BLOCK" 2>/dev/null | grep .
  grep '^local=/' "$CONF" 2>/dev/null | sed -n 's|^local=/\([^/]*\)/$|\1|p'
} | sort -u > "$ALREADY"

awk 'NR==FNR{blk[$0]=1; next}
     { d=$0; if (d in blk) next;
       s=d;
       while ((k=index(s,"."))>0) { s=substr(s,k+1); if (s in blk) next }
       print d }' "$ALREADY" "$BASE/.c1" > "$BASE/.c2"
NCAND=$(wc -l < "$BASE/.c2")
rm -f "$BASE/.c1" "$ALREADY"

# ---------- 4. 命中广告特征 ----------
{ grep -E "$PAT_KNOWN" "$BASE/.c2" 2>/dev/null; grep -E "$PAT_LABEL" "$BASE/.c2" 2>/dev/null; } \
  | sort -u > "$BASE/.hit"
HIT=$(wc -l < "$BASE/.hit")
log "分析 候选=$NCAND 命中=$HIT"

if [ "$HIT" -eq 0 ]; then
  log "结果 无新增"
  rm -f "$BASE/.c2" "$BASE/.hit"
  # 一致性检查：清单有内容但 dnsmasq 无对应段时补建
  NB=$(grep -v '^#' "$BLOCK" 2>/dev/null | wc -l)
  if [ "$NB" -gt 0 ] && ! grep -q "==== $SECTION adblock" "$CONF"; then
    log "修复 清单 $NB 条但规则段缺失，重建"
    sed -i "/==== $SECTION adblock/,/==== end $SECTION adblock ====/d" "$CONF"
    {
      echo ""
      echo "# ==== $SECTION adblock (auto $(date +%Y-%m-%d)) ===="
      grep -v '^#' "$BLOCK" | grep -v '^$' | sort -u | while read -r d; do echo "local=/$d/"; done
      echo "# ==== end $SECTION adblock ===="
    } >> "$CONF"
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
  fi
  exit 0
fi

[ "$HIT" -gt "$MAX_ADD" ] && { head -n "$MAX_ADD" "$BASE/.hit" > "$BASE/.cut"; mv "$BASE/.cut" "$BASE/.hit"; log "限流取前 $MAX_ADD"; }

# ---------- 5. 写入 ----------
[ -f "$BLOCK" ] || : > "$BLOCK"
cp "$BLOCK" "$BLOCK.bak" 2>/dev/null || : > "$BLOCK.bak"
{ echo "# ---- $TS auto $HIT ----"; cat "$BASE/.hit"; } >> "$BLOCK"

if [ "$DRY" = "1" ]; then
  log "DRYRUN 未生效: $(tr '\n' ' ' < "$BASE/.hit")"
  [ -f "$BLOCK.bak" ] && cp "$BLOCK.bak" "$BLOCK"
  rm -f "$BASE/.c2" "$BASE/.hit"
  exit 0
fi

# ---------- 6. 重建 dnsmasq 段 ----------
sed -i "/==== $SECTION adblock/,/==== end $SECTION adblock ====/d" "$CONF"
{
  echo ""
  echo "# ==== $SECTION adblock (auto $(date +%Y-%m-%d)) ===="
  grep -v '^#' "$BLOCK" | grep -v '^$' | sort -u | while read -r d; do echo "local=/$d/"; done
  echo "# ==== end $SECTION adblock ===="
} >> "$CONF"

/etc/init.d/dnsmasq restart >/dev/null 2>&1
sleep 2
if pgrep -f "dnsmasq -C" >/dev/null 2>&1; then
  log "生效 规则总数=$(grep -c '^local=/' "$CONF") 新增=$(tr '\n' ' ' < "$BASE/.hit")"
else
  log "错误 dnsmasq 未运行，回滚"
  [ -f "$BLOCK.bak" ] && cp "$BLOCK.bak" "$BLOCK"
  sed -i "/==== $SECTION adblock/,/==== end $SECTION adblock ====/d" "$CONF"
  /etc/init.d/dnsmasq restart >/dev/null 2>&1
fi
rm -f "$BASE/.c2" "$BASE/.hit"
