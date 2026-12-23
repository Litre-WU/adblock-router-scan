# 路由器广告域名自动发现与拦截

每 10 分钟扫描路由器 DNS 查询日志，自动识别广告域名并追加到 dnsmasq 拦截规则。
运行时段（按星期区分，夜间不跑，省电省日志）：

| 日期 | 时段 |
|---|---|
| 工作日（周一–周五） | **18:00–23:00** |
| 休息日（周六、周日） | **09:00–23:00** |

## 一、部署位置（网关 192.168.1.1）

| 文件 | 作用 |
|---|---|
| `/etc/adblock-auto/scan.sh` | 主脚本（采集 + 分析 + 生效） |
| `/etc/adblock-auto/whitelist.txt` | 业务白名单（永不拦截） |
| `/etc/adblock-auto/domains-seen.txt` | 累计见过的域名（自动维护） |
| `/etc/adblock-auto/auto-adblock.list` | 自动拦截清单（带时间戳分组） |
| `/etc/adblock-auto/log/YYYYMMDD.log` | 每次运行的报告 |
| `/etc/dnsmasq.conf` | 生成的 `==== AUTO adblock ====` 段 |

cron（`/etc/crontabs/root`）：

```
# 工作日 18:00-23:00
*/10 18-22 * * 1-5 /bin/sh /etc/adblock-auto/scan.sh >/dev/null 2>&1
0 23 * * 1-5       /bin/sh /etc/adblock-auto/scan.sh >/dev/null 2>&1

# 休息日 09:00-23:00
*/10 9-22 * * 0,6  /bin/sh /etc/adblock-auto/scan.sh >/dev/null 2>&1
0 23 * * 0,6       /bin/sh /etc/adblock-auto/scan.sh >/dev/null 2>&1
```

- 工作日：18:00–22:50 每 10 分钟 + 23:00 收尾
- 休息日：09:00–22:50 每 10 分钟 + 23:00 收尾

订阅源推送仍固定在每天 08:00（`0 8 * * *`），推送的是截至当时的全部规则。

## 二、工作流程

```
logread (dnsmasq query[A])
   ↓  提取域名，去重
domains-seen.txt（累计，上限 2 万条）
   ↓  排除白名单（整域名+子域）
   ↓  排除已拦（含 adblock-fast 16 万条 + 我们已有的 6 段规则）
   ↓  命中广告特征
auto-adblock.list
   ↓  重建 dnsmasq 段 + 重启
生效
```

## 三、识别规则（两档，都很保守）

### 1. 已知广告联盟 / 自研平台（精确词）

```
穿山甲      pglstatp-toutiao / pangolin-sdk-toutiao / gromore.pangolin
优量汇      gdt.qq.com / gdtimg.com / mqqad.
快手        kwad / adkwai / ad.kuaishou
百度        mobads / union.baidu / cpro.baidustatic
TopOn       anythink
其他联盟    sigmob / mbridge / mintegral / applovin / ironsource / vungle
            chartboost / inmobi / adcolony / doubleclick / googlesyndication
            adnxs / admaster / mmstat.com / tanx.com / alimama
自研平台    cmgadx（央视频）/ uczzd（萤石素材）/ ad-material.ys7
            statisticslinks / ubixioe / leadmoad / richmob / mentamob
            yunxish / iggrowth / 58iclick / vlion.cn / advlion
            ggadoffline / gginvasdk / ggstaticcache / ggx<数字>（咪咕）
```

### 2. 域名标签以广告词开头

```
(^|\.)ad. / ads. / ad1. / ads2.
(^|\.)adx-* / adn-*
(^|\.)adslot / adserver / advert / adservice / adpush / adcdn / adzone / adunit
```

**故意不匹配**（避免误伤）：
`adobe` / `adsl` / `admin` / `advance` / `adguard`，以及 `log.` `mon.` `analytics.`
`tracking.` `beacon.` 这类高频业务词——它们要么是业务，要么需要人工判断。

## 四、白名单（永不拦截）

`/etc/adblock-auto/whitelist.txt`，匹配规则为 `(^|\.)域名$`，即整域名和所有子域都跳过。

已收录 80+ 个业务域名，覆盖：萤石 `ys7.com`、咪咕 `miguvideo.com/migu.cn`、
酷安 `coolapk.com`、央视频 `yangshipin.cn/cctv.cn`、小米 `mi.com/xiaomi.com`、
高德 `amap.com`、京东 `jd.com`、字节 `amemv.com/snssdk.com/douyinvod.com/bytetos.com`、
腾讯 `qq.com/myqcloud.com`、阿里 `alicdn.com/alibaba.com/aliyun.com/alipay.com`、
以及 Apple / Google / 系统基础服务。

**新增业务域名**：直接往白名单文件追加一行域名即可，下次运行生效。

## 五、常用操作

```sh
# 手动跑一次
ssh root@192.168.1.1 'sh /etc/adblock-auto/scan.sh'

# 只看会拦什么，不实际生效
ssh root@192.168.1.1 'sh /etc/adblock-auto/scan.sh --dry-run'

# 看今天的报告
ssh root@192.168.1.1 'cat /etc/adblock-auto/log/$(date +%Y%m%d).log'

# 看自动拦了哪些
ssh root@192.168.1.1 'grep -v "^#" /etc/adblock-auto/auto-adblock.list'

# 撤销某一条（先删清单，再重建段）
ssh root@192.168.1.1 '
sed -i "/^bad-domain.com$/d" /etc/adblock-auto/auto-adblock.list
sh /etc/adblock-auto/scan.sh'

# 整体关闭自动拦截
ssh root@192.168.1.1 '
crontab -l | grep -v adblock-auto | crontab -
: > /etc/adblock-auto/auto-adblock.list
sed -i "/==== AUTO adblock/,/==== end AUTO adblock ====/d" /etc/dnsmasq.conf
/etc/init.d/dnsmasq restart'
```

## 六、安全设计

| 机制 | 说明 |
|---|---|
| 白名单优先 | 白名单先过滤，宁可漏拦不误伤 |
| 单次限流 | 每次最多新增 200 条（`MAX_ADD`） |
| 备份回滚 | 写入前 `cp $BLOCK $BLOCK.bak`；dnsmasq 启动失败自动回滚 |
| dry-run | `--dry-run` 全程只读 |
| 分组留痕 | 每条都带 `# ---- YYYYMMDD-HHMM auto N ----` 时间戳，可定位来源 |
| 不改基础列表 | 只写自己的 `AUTO` 段，不碰 adblock-fast 与之前 6 个手工段 |

## 七、已知限制

1. **HTTPDNS 绕过**：抖音、央视频、咪咕等 App 内置 HTTPDNS，本地 DNS 拦不到。
   这类 App 的广告需要单独分析（参见各 App 的报告）。
2. **域名轮换**：抖音短剧广告 CDN 域名服务端动态轮换，拦了会换新的。
3. **随机域名**：广告 CDN 常用无意义域名（`x.kzgrbpzgr.com`、`qrstuvwxyzab.com`），
   特征不明显，不在自动识别范围内——需要靠抓包人工发现。
4. **日志窗口**：`log_size` 已调到 2048 KB（约 50 分钟），10 分钟采集间隔足够；
   但如果路由器重启，`logread` 会清空，重启后第一轮采集的数据会偏少。
5. **IPv6**：手机只有 ULA 地址无全局 IPv6，实际全走 IPv4，无需处理。

## 八、运行示例

```
21:39:12 采集 窗口=52 新增=26 累计=57
21:39:12 分析 候选=29 命中=1
21:39:12 DRYRUN 未生效: adx9.tracker9.com
```

```
21:43:53 分析 候选=39 命中=2
21:43:59 生效 规则总数=92 新增=ads.tracker-x.com adx9.tracker9.com
```

单次运行约 14 秒（主要耗时在比对 adblock-fast 的 16 万条规则）。

## 九、与手工规则的关系

当前网关共 90 条手工规则，分布在 7 个段：

| 段 | App | 条数 |
|---|---|---|
| FQ | 番茄小说 | 6 |
| AMAP | 高德地图 | 6 |
| EZVIZ | 萤石云视频 | 58 |
| YSP | 央视频 | 2 |
| MIGU | 咪咕视频 | 9 |
| COOLAPK | 酷安 | 2 |
| DOUYIN | 抖音短剧 | 7 |

自动发现的域名写入第 8 个段 `AUTO`，与手工段互不干扰。

---

# 订阅源（每日 08:00 自动更新）

仓库同时提供四个格式的广告域名订阅文件，**每天 08:00 由路由器自动生成并推送**。

更新链路完全在路由器上完成（`/etc/adblock-auto/push-subscription.sh` + 路由器 cron），
不依赖任何外部机器：读 `/etc/dnsmasq.conf` 的 `local=/` 规则 → 生成 4 种格式 → 走 GitHub Contents API 推送。

| 文件 | 格式 | 适用 |
|---|---|---|
| `subscription/adblock.txt` | `\|\|domain^` | AdGuard Home / uBlock Origin / AdGuard |
| `subscription/hosts.txt` | `0.0.0.0 domain` | hosts 文件 / Pi-hole |
| `subscription/dnsmasq.conf` | `local=/domain/` | OpenWrt dnsmasq |
| `subscription/domains.txt` | 纯域名列表 | 自定义脚本处理 |

## 订阅地址

```
https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/adblock.txt
https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/hosts.txt
https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/dnsmasq.conf
https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/domains.txt
```

### 备用镜像（中国大陆 `raw.githubusercontent.com` 常被重置）

jsDelivr：

```
https://cdn.jsdelivr.net/gh/Litre-WU/adblock-router-scan@main/subscription/adblock.txt
https://cdn.jsdelivr.net/gh/Litre-WU/adblock-router-scan@main/subscription/dnsmasq.conf
```

其他常用加速前缀（自行替换）：`ghproxy.net/https://raw.githubusercontent.com/...`

> 实测本机网络对 `raw.githubusercontent.com` 和 `cdn.jsdelivr.net` 均返回
> `Connection reset by peer`，如果订阅不上，先确认这两个域名的连通性。

## 用法

### AdGuard Home
过滤器 → DNS 黑名单 → 添加 URL：
```
https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/adblock.txt
```

### OpenWrt dnsmasq
```sh
curl -sL https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/dnsmasq.conf \
  >> /etc/dnsmasq.conf
/etc/init.d/dnsmasq restart
```

### hosts
```sh
curl -sL https://raw.githubusercontent.com/Litre-WU/adblock-router-scan/main/subscription/hosts.txt \
  | grep -v '^#' >> /etc/hosts
```

## 覆盖范围

当前 90 条，来源是逐 App 逆向分析 + 路由器抓包定位：

| App | 条数 | 广告来源 |
|---|---|---|
| 萤石云视频 | 58 | 阿里妈妈 / UBIX / Limo / 美数 / 穿山甲 / 优量汇 / 自研 adbid |
| 咪咕视频 | 9 | 自研 `gg*` 系列 |
| 抖音短剧 | 7 | 动态轮换 CDN（**DNS 拦截效果有限**） |
| 番茄小说 | 6 | 穿山甲 + 字节监控 |
| 高德地图 | 6 | 阿里妈妈 AOS（仅开屏） |
| 央视频 | 2 | CMG ADX（**需注意 HTTPDNS 绕过**） |
| 酷安 | 2 | 京东联盟 + 穿山甲渠道 |

## 已知拦不住的场景

- **HTTPDNS 绕过**：抖音、央视频、咪咕内置 HTTPDNS，按 IP 直连，本地 DNS 拦不到
- **动态轮换域名**：抖音短剧广告 CDN 每次请求换域名
- **广告即内容**：小米商城的"广告"就是商品本身，与业务同源
