# PROJECT KNOWLEDGE BASE

**Generated:** 2026-05-27
**Updated:** 2026-09-04
**Branch:** main

## OVERVIEW

Xray-core Docker proxy service using VLESS + WebSocket + TLS,HTTP 触发器 Bearer 鉴权. Single container deployment; local Docker for dev, Alibaba Cloud FC 3.0 (custom-container) for production across 12 regions (6 overseas + 6 CN). Images built via GitHub Actions and pushed to Docker Hub (public, shared by all nodes). 同一镜像支持直连出口(默认)与中转入口(`RELAY_*` env 激活,如 shanghai→tokyo)。

## STRUCTURE

```
.
├── docker-image/          # Docker deployment
│   ├── Dockerfile
│   ├── config.template.json    # WS 直连出口模板(默认)
│   ├── config.relay.template.json # WS 中转入口模板(outbound=VLESS→出口节点)
│   ├── entrypoint.sh
│   ├── healthcheck.sh
├── client-config/         # Clash client templates
│   ├── clash-verge.yaml.template   # Dual-node (HK+SG) + url-test auto-switch
│   ├── custom-reject.txt   # 自定义覆盖层-REJECT 域名(payload YAML 列表,jsdelivr http provider 拉取)
│   ├── custom-direct.txt   # 自定义覆盖层-DIRECT 域名(payload YAML 列表,含 apple.com 宽直连;装配顺序 proxy 组先于本组)
│   ├── custom-download.txt # 自定义覆盖层-下载域名(payload YAML 列表,装配行绑定 Proxy-Download)
│   └── custom-proxy.txt    # 自定义覆盖层-Proxy 域名(仅 developer.apple.com;余域由 Loyalsoldier proxy/gfw/tld-not-cn 兜底)
├── fc/
│   └── s.yaml             # Serverless Devs multi-region FC config
├── scripts/
│   ├── gen-client-config.sh   # Generate client config (auto-fetch FC node domains)
│   └── deploy-fc.sh           # Local FC deploy script (build/push/deploy)
├── docker-compose.yml     # Local dev compose(根目录 .env 插值;--profile relay 附带中转链联调)
├── docs/
│   └── memory.md          # 内部运维笔记(实测经验/踩坑记录,非公开;README 只留用户内容)
├── .env.example           # 统一环境变量模板(common/deploy/client 三节)
├── .github/workflows/
│   └── deploy.yml         # Build+push images, then Serverless Devs deploy FC
└── .gitignore
```

## WHERE TO LOOK

| Task | Location | Notes |
|------|----------|-------|
| Modify proxy config | `docker-image/config.template.json` | 直连出口模板(envsubst 需 export 变量,见 Config Templating) |
| Modify relay config | `docker-image/config.relay.template.json` | 中转入口模板(outbound=VLESS→`RELAY_EXIT_HOST`;本地联调 `RELAY_EXIT_TLS=false`) |
| Update Docker build | `docker-image/Dockerfile` | Multi-stage Alpine 3.20 build |
| Update CI/CD | `.github/workflows/deploy.yml` | GitHub Actions (build+push+FC deploy) |
| Client configuration | `client-config/clash-verge.yaml.template` | mihomo/Clash template (dual-node, url-test;rules 用 Loyalsoldier 13 规则集,MATCH,DIRECT) |
| Edit client custom rules | `client-config/custom-{reject,direct,download,proxy}.txt` | 自定义覆盖层规则文件(payload: YAML 列表,不含策略名;与 Loyalsoldier 同构);策略绑定与顺序在模板 rules 装配块(`RULE-SET,custom-*`),jsdelivr 拉取,push 即生效 |
| FC deployment config | `fc/s.yaml` | Serverless Devs, regions + images per node;`vars.relay_routes` 定义中转路由→承载函数映射;shanghai/shenzhen/hangzhou/sh-tokyo=中转入口(RELAY_ENTRIES 声明,镜像 digest 自动查询) |
| Generate client config | `scripts/gen-client-config.sh` | Auto-fetch FC node domains (aliyun fc GetTrigger;`NODE_HOSTS` 显式覆盖,海外 API 不可达时用); filter via args or `FC_NODES`; `RELAY_ENTRIES` 生成中继节点(无显式参数时承载函数自动并入生成范围,承载函数不生成直连节点);生成后自动 purge jsdelivr 规则文件缓存(`GEN_SKIP_PURGE=1` 跳过) |
| Local FC deploy | `scripts/deploy-fc.sh` | Reads 根目录 .env;`RELAY_ENTRIES`(入口短码>出口短码,单字段)经 `vars.relay_routes` 解析承载函数,自动查出口域名并逐个注入(`RELAY_EXIT_HOSTS` 可显式覆盖出口域名) |
| Runtime entrypoint | `docker-image/entrypoint.sh` | envsubst + Xray start;`RELAY_EXIT_HOST` 非空→relay 模板,否则直连模板 |
| Health check | `docker-image/healthcheck.sh` | Docker HEALTHCHECK script (pidof xray) |
| Compose config | `docker-compose.yml` | 根目录,Local dev(`--profile relay` 附带中转链联调容器) |

## ENTRY POINTS

- **Container**: `docker-image/entrypoint.sh` runs envsubst on config template, then starts Xray (config validation skipped for cold-start)
- **Xray binary**: `/usr/local/bin/xray` at `/etc/xray/config.json`

## CONVENTIONS

### Environment Variables

单文件 `.env`(gitignored,模板 `.env.example`),按注释分三节:common(部署+客户端共享)/ deploy(凭据+参数)/ client(客户端生成参数)。deploy-fc.sh、gen-client-config.sh、docker-compose.yml 均读取它。

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `UUID` | Yes | (none) | VLESS client authentication UUID (shared by all nodes) |
| `WS_PATH` | No | `ws` | WS path(客户端 ws-opts.path 需一致,如 /ws) |
| `FC_BEARER_TOKEN` | Yes | (none) | HTTP 触发器 Bearer 鉴权 token(32-128 字符 Base64 字符集;存 .env common 节,gitignored;客户端 ws-opts.headers 带 `Authorization: Bearer`) |
| `TFO` | No | `true` | inbound sockopt tcpFastOpen(生产 true;本地 Docker qemu 下需 `false`,见 docs/memory.md) |

Deploy 节变量(镜像到 GitHub Secret 供 CI):
`DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`, `ALIBABA_CLOUD_ACCOUNT_ID`, `ALIBABA_CLOUD_ACCESS_KEY_ID`, `ALIBABA_CLOUD_ACCESS_KEY_SECRET`, `FC_NODES`, `IMAGE_NAME`, `RELAY_ENTRIES`(中转路由,格式 `入口短码>出口短码`(如 sh>hk;hz>tokyo),出口 fcapp.run 域名部署时自动查询;一个 .env 同时部署多条中转链路), `RELAY_EXIT_PORT`(443), `RELAY_EXIT_TLS`(true);RELAY_IMAGE 无需配置(deploy-fc.sh 自动查询 Docker Hub digest 构造,镜像站前缀可 `RELAY_IMAGE_MIRROR` 覆盖,默认 dockerproxy.net;历史函数 shanghai/shenzhen 用 `RELAY_IMAGE_LEGACY` 保持原 1panel:latest 引用不变)。Client 节:`SCENE_NODES`(场景组);中继节点由 deploy 节 `RELAY_ENTRIES` 同源驱动。本地临时覆盖(不入 .env 示例):`NODE_HOSTS`(客户端生成)、`RELAY_EXIT_HOSTS`(部署)均格式 `key=host;key2=host2`,用于海外 FC API 被 fake-ip/TLS 拦截时跳过 GetTrigger。

### Relay Mode(中转模式)

- 同一镜像两种角色:`RELAY_EXIT_HOST` 非空 → 入口中转(outbound=VLESS+WS+TLS 指向出口,带 `Authorization: Bearer` 头过出口 FC 网关鉴权);未设 → 直连出口(freedom)
- 出口节点(tokyo/hk/sg)**零改动**:同一 inbound 同时服务直连客户端与中转连接
- ⚠️ **一个 FC 函数只有一个固定出口**(`RELAY_EXIT_HOST` 写死):同地域多条路由必须各自独立函数。映射表在 `fc/s.yaml` 的 `vars.relay_routes`(路由 `shanghai>hk`→函数 `shanghai`、`hangzhou>tokyo`→`hangzhou`、`shanghai>tokyo`→独立函数 `sh-tokyo`);RELAY_ENTRIES 中未登记的路由,部署/生成脚本直接报错/跳过(防多条路由误共用一个函数导致出口错链)
- 中转承载函数(shanghai/shenzhen/hangzhou/sh-tokyo)整块覆盖 `environmentVariables`(YAML 锚点浅合并)+ `customContainerConfig.image`(CN 加速镜像,digest 由 deploy-fc.sh 自动查询);部署脚本拒绝在未声明路由时部署承载函数(避免注入 `direct.invalid` 占位)
- 客户端:承载函数不生成直连节点,只生成中继节点(`Voynix-<入口>-<出口>`,如 Voynix-hz-tokyo / Voynix-sh-tokyo,与 Voynix-sh-hk 并存于 Voynix-Relay)
- ⚠️ FC 平台保留 `FC_` 前缀环境变量名——容器内 token 变量须叫 `RELAY_BEARER_TOKEN`(entrypoint 回退取值)

### Xray-core Version

Pinned to **v26.2.6**. Update the `XRAY_VERSION` arg in `Dockerfile` to change.

### Base Image

Alpine 3.20 for both build and runtime stages. Final image is approximately 27-35MB.

### Port

Xray listens on **port 8089** (plain WS;TLS terminated by FC gateway). No reverse proxy in front of it. **客户端必须走 443 端口(WSS)**。

### Config Templating

- `config.template.json` uses `${UUID}` / `${WS_PATH}` / `${TFO}`;`config.relay.template.json` 另用 `${RELAY_EXIT_HOST}` / `${RELAY_EXIT_PORT}` / `${RELAY_EXIT_SECURITY}` / `${FC_BEARER_TOKEN}`
- `entrypoint.sh` runs `envsubst` at container start to produce `/etc/xray/config.json`(`RELAY_EXIT_HOST` 非空选 relay 模板;`RELAY_EXIT_TLS` true/false → security tls/none)
- ⚠️ **envsubst 只替换环境变量,不替换 shell 变量**——entrypoint 必须 `export UUID/WS_PATH`,否则未显式传入的变量会被替换成空串(WS_PATH 未 export 时 path 会变成 `/`,WS 握手 404)
- Never hardcode UUIDs in the template
- ⚠️ Xray v26.2.6 已移除 tlsSettings `allowInsecure`(迁移 pinnedPeerCertSha256)——outbound TLS 用 `serverName` 正常校验即可(fcapp.run 公共证书有效,实测 101)

### Certificates

- No container-side certs: FC gateway terminates TLS (inbound is plain WS, no `security:tls`)
- Client must set `skip-cert-verify: true` (trusts FC gateway's public cert)

### Security

- Non-root `xray` user (UID 1000) runs the Xray process
- Sniffing disabled on inbound (VLESS carries domain in header; routing is IP-only `geoip:private`)
- `geoip:private` blocked in routing

## COMMANDS

```bash
# Build and run locally
cp .env.example .env
# Edit .env to fill values (common/deploy/client 三节)
docker compose up -d

# Build image manually
docker build -t voynix-xray:latest docker-image/

# Run with env var
docker run -d -p 8089:8089 -e UUID=$(uuidgen) voynix-xray:latest

# Generate client config (auto-fetch domains of deployed FC nodes; VLESS+WS 443 + Bearer 鉴权)
./scripts/gen-client-config.sh            # all deployed nodes (skips undeployed)
./scripts/gen-client-config.sh sg hk      # only sg + hk (args take priority)
FC_NODES=sg,hk,tokyo ./scripts/gen-client-config.sh   # same filter via env (blank → error)
# 场景组(可选):生成 Company(SG+Tokyo)/Home(HK+Tokyo) 各一个 url-test 组(15 分钟测速)+ Voynix-Scene 切换
# 组结构:Company/Home(url-test 900s)→ Relay(select,有中继时)→ Scene(select,可选中继)/ Proxy-Download(select,下载专用)+ Proxy(无 Streaming 组,流媒体规则并入 Proxy)
SCENE_NODES="company=sg,tokyo;home=hk,tokyo" ./scripts/gen-client-config.sh
# 中继节点(可选,RELAY_ENTRIES 驱动,deploy 节):生成 Voynix-sh-hk / Voynix-hz-tokyo 等(连接参数=承载函数,进 Voynix-Relay 手动选择)
RELAY_ENTRIES="sh>hk;sz>sg;hz>tokyo;sh>tokyo" ./scripts/gen-client-config.sh sg hk tokyo
# 海外 FC API 不可达(本地 fake-ip/TLS 拦截)时,用 NODE_HOSTS 显式给域名,跳过 GetTrigger:
NODE_HOSTS="sg=<host>;hk=<host>;tokyo=<host>" ./scripts/gen-client-config.sh
# (每次 gen 自动 purge jsdelivr 4 个规则文件缓存,防止边缘节点拉回旧内容;GEN_SKIP_PURGE=1 跳过)

# Verify with mihomo(需 geodata:macOS 本机用 -d 指向 Clash Verge 数据目录,否则尝试联网下载 geodata 会卡住)
mihomo -t -d "$HOME/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev" -f client-config/clash-verge.yaml

# Local FC deploy (build+push+deploy; or deploy-only / single region)
# 需先 cp .env.example .env 并填写 deploy 节凭据;`RELAY_ENTRIES` 声明的中转承载函数部署时自动注入各自出口
./scripts/deploy-fc.sh               # all nodes
./scripts/deploy-fc.sh build hk      # HK only
./scripts/deploy-fc.sh deploy tokyo    # deploy-only Tokyo
./scripts/deploy-fc.sh deploy hangzhou # deploy-only Hangzhou(承载 hz>tokyo,需 RELAY_ENTRIES 含 hz>tokyo)
./scripts/deploy-fc.sh deploy sh-tokyo # deploy-only 独立上海→东京函数(需 RELAY_ENTRIES 含 sh>tokyo)
# 海外 FC API 不可达时显式给出口域名(格式 key=host;key2=host2):
RELAY_EXIT_HOSTS="tokyo=<host>" ./scripts/deploy-fc.sh deploy hangzhou

# Local relay chain debug(compose relay profile:exit 8089 + relay 8090,均明文 WS + TFO=false)
docker compose --profile relay up -d --build

# Push to Docker Hub from CN network (Docker Desktop proxy blocks docker push):
docker save voynix-xray:latest -o /tmp/voynix.tar
crane push /tmp/voynix.tar docker.io/<user>/voynix-xray:latest
# 推送后直接部署:deploy-fc.sh 自动查询 Docker Hub 最新 digest(无需手动更新镜像地址)

# Check container health
docker compose ps
```

**GitHub Actions:**
- Workflow: `.github/workflows/deploy.yml`
- Trigger: Push to `docker-image/**`, `fc/**`, `.github/workflows/deploy.yml` paths
- Job 1 `build-and-push`: Builds Xray image, pushes to Docker Hub (public, shared by all nodes)
- Job 2 `deploy-fc`: Serverless Devs `s deploy -y` from `fc/` (loops over nodes in FC_NODES)
- Docker Hub secrets: `DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`
- FC deploy secrets: `ALIBABA_CLOUD_ACCOUNT_ID`, `ALIBABA_CLOUD_ACCESS_KEY_ID`, `ALIBABA_CLOUD_ACCESS_KEY_SECRET`, `UUID`, `FC_BEARER_TOKEN`

## ARCHITECTURE

```
Client (mihomo/Clash, Voynix-Scene 场景切换 + Voynix-Relay 中转下载)
    |
    | VLESS + WS + TLS (fcapp.run:443 WSS, Bearer 鉴权, skip-cert-verify)
    ├──────────────────────┬──────────────────────┬───────────────────┐
    ↓                      ↓                      ↓                   ↓
HK FC (cn-hongkong)    SG FC (ap-southeast-1)  Tokyo FC          Shanghai FC (中转入口)
voynix-xray-hk         voynix-xray-sg          voynix-xray-tokyo  voynix-xray-shanghai
Docker Hub public img   Docker Hub public img   RELAY_IMAGE 镜像
    │                      │                      │                │ VLESS+WS+TLS(Bearer)
    | Direct               | Direct               | Direct  ←──────┘(经 FC 网关 443)
    ↓                      ↓                      ↓
Internet               Internet               Internet
                          ▲
中转模式(RELAY_ENTRIES 声明;每条路由一个承载函数,同地域多出口用独立函数):
  Client ─→ Shanghai FC(voynix-shanghai)  ─→ HK FC     ─→ Internet   [Voynix-sh-hk]
  Client ─→ Shenzhen FC(voynix-shenzhen)  ─→ SG FC     ─→ Internet   [Voynix-sz-sg]
  Client ─→ Hangzhou FC(voynix-hangzhou)  ─→ Tokyo FC  ─→ Internet   [Voynix-hz-tokyo]
  Client ─→ Shanghai FC(voynix-sh-tokyo)  ─→ Tokyo FC  ─→ Internet   [Voynix-sh-tokyo]
  RELAY_ENTRIES("sh>hk;sz>sg;hz>tokyo;sh>tokyo") → vars.relay_routes 解析承载函数,deploy-fc.sh 自动查询出口域名,
  容器 outbound VLESS+WS+TLS 经 FC 网关 443 链到出口;客户端中继节点进 Voynix-Relay(手动选择),
  外网下载域名走 Proxy-Download(规则见模板)
```

默认单跳直连;中转路由(shanghai→hk、shenzhen→sg、hangzhou→tokyo、shanghai→tokyo)由 RELAY_ENTRIES 声明,deploy-fc.sh 逐个注入出口;出口节点(HK/SG/Tokyo)零改动,同一 inbound 同时服务直连客户端与中转连接。

## NODES

All nodes use Docker Hub public image `docker.io/<user>/voynix-xray`; deployment scope is controlled by the `FC_NODES` repo variable (comma-separated, e.g. `sg,hk,tokyo`). **RELAY_ENTRIES 声明的中转承载函数自动并入部署集合(FC_NODES ∪ 承载函数,CI、deploy-fc.sh 与 gen-client-config.sh 无显式参数时均一致),无需再手动把入口加进 FC_NODES**(显式单节点部署参数除外,保持精确)。Empty/空白/未设置 → CI 显式报错; unknown keys also fail fast(中转函数键同样校验,CI 查 s.yaml、本地查 VALID_KEYS)。`fc/s.yaml` defines 13 functions (6 overseas + 6 CN region nodes + `sh-tokyo` 独立中转函数,YAML anchor `&node-base` for shared props). Only FC 3.0 regions supporting custom-container images are listed (Seoul/KL/Jakarta/Bangkok/London/Qingdao/Wulanchabu/Chengdu excluded). **已部署:sg / hk / tokyo(直连出口)/ shanghai(sh>hk)/ shenzhen(sz>sg)/ hangzhou(hz>tokyo)/ sh-tokyo(sh>tokyo,独立上海函数)**;CI repo 变量 FC_NODES 为 sg,hk,tokyo(中转承载函数由 RELAY_ENTRIES 声明自动并入,本地 .env 同)。

| Key | Region | Function | Client host (fcapp.run:443 WSS) |
|-----|--------|----------|------------------------------|
| `sg` | ap-southeast-1 | `voynix-xray-sg` | `voynix-xray-sg-*.ap-southeast-1.fcapp.run` |
| `hk` | cn-hongkong | `voynix-xray-hk` | `voynix-xray-hk-*.cn-hongkong.fcapp.run` |
| `tokyo` | ap-northeast-1 | `voynix-xray-tokyo` | `voynix-ay-tokyo-*.ap-northeast-1.fcapp.run`(实际前缀 voynix-ay) |
| `frankfurt` | eu-central-1 | `voynix-xray-frankfurt` | `voynix-xray-frankfurt-*.eu-central-1.fcapp.run` |
| `va` | us-east-1 | `voynix-xray-va` | `voynix-xray-va-*.us-east-1.fcapp.run` |
| `sv` | us-west-1 | `voynix-xray-sv` | `voynix-xray-sv-*.us-west-1.fcapp.run` |
| `hangzhou` | cn-hangzhou | `voynix-xray-hangzhou` | `voynix-xray-hangzhou-*.cn-hangzhou.fcapp.run`(**中转入口** hz>tokyo,RELAY_* env) |
| `shanghai` | cn-shanghai | `voynix-xray-shanghai` | `voynix-shanghai-*.cn-shanghai.fcapp.run`(**中转入口** sh>hk,RELAY_* env) |
| `beijing` | cn-beijing | `voynix-xray-beijing` | `voynix-xray-beijing-*.cn-beijing.fcapp.run` |
| `zhangjiakou` | cn-zhangjiakou | `voynix-xray-zhangjiakou` | `voynix-xray-zhangjiakou-*.cn-zhangjiakou.fcapp.run` |
| `huhehaote` | cn-huhehaote | `voynix-xray-huhehaote` | `voynix-xray-huhehaote-*.cn-huhehaote.fcapp.run` |
| `shenzhen` | cn-shenzhen | `voynix-xray-shenzhen` | `voynix-xray-shenzhen-*.cn-shenzhen.fcapp.run`(**中转入口** sz>sg) |
| `sh-tokyo` | cn-shanghai | `voynix-xray-sh-tokyo` | `voynix-sh-tokyo-*.cn-shanghai.fcapp.run`(**中转独立函数** sh>tokyo,与 shanghai 的 sh>hk 并存) |

Note: CN nodes (cn-*) are deployed per user request; proxy on CN regions carries compliance risk — user's decision.

## NOTES

- FC gateway terminates TLS; no container-side certs (inbound plain WS,生产默认)
- Client must set `skip-cert-verify: true`
- FC client port is **443 (WSS)**
- FC function spec: 0.05 vCPU / 128MB / `instanceConcurrency` 30 / `minInstances` 0 / `reservedConcurrency` 15.
- Never verify FC nodes with plain `curl` without token (Bearer 鉴权下无 token → 403);裸 WS 握手带 token 验证:对 token + Upgrade 头 → 101(路径不匹配/旧实例 → 404)
- 镜像内不含机密(UUID/token 运行时 env 注入,Docker Hub 公共镜像共享);ACR 已弃用、地域支持排除史与 CI 部署细节见 `docs/memory.md`(2026-08/09-01 节),FC_NODES/部署语义见上 NODES 段
- CN 地域 FC 拉不到 docker.io,中转承载函数镜像走公共加速站 + Docker Hub digest 固定:新函数默认 `RELAY_IMAGE_MIRROR=dockerproxy.net`(1panel 已失效、xuanyuan 免费额度用尽转收费);**历史函数 shanghai/shenzhen 固定用 `RELAY_IMAGE_LEGACY`(1panel:latest)保持引用不变**,引用不变时 FC 用内部缓存、不会触发失效镜像拉取;新函数首次创建可能报 "registry is not reachable"(瞬时),重试即可
- 海外 FC API endpoint(fcv3.*.aliyuncs.com)在本机易被 fake-ip/TLS 拦截:本地部署/生成可用 `RELAY_EXIT_HOSTS` / `NODE_HOSTS` 显式给域名(格式 `key=host;key2=host2`),CI 不受影响
- No nginx. FC gateway terminates TLS; Xray inbound is plain WS (生产默认,无 TLS)
- No test suite. Infrastructure project
- Runtime envsubst means config changes only need a container restart, not a rebuild
- Client config 场景组(Voynix-Company/Home)url-test 每 15 分钟(900s)测速 `https://github.com/manifest.json`(tolerance 50ms);Voynix-Scene 切换场景,Voynix-Relay+Proxy-Download 供外网下载走中转
- Xray v26.2.6 启动告警:WebSocket transport 已标记弃用,官方建议迁移 XHTTP(stream-up H2/H3);现网仍可用
- SG WS 节点:Bearer 鉴权、Cookie/HeaderField 会话亲和均已实测,细节见 docs/memory.md
- 客户端模板 rules 采用 Loyalsoldier/clash-rules 全量 13 个 rule-providers(jsdelivr CDN 每日 6:30 自动构建;reject REJECT、apple/icloud/direct/private/lancidr/cncidr DIRECT、google/proxy/gfw/tld-not-cn/telegramcidr Proxy,结尾 MATCH,DIRECT 黑名单兜底);7 条国外遥测 REJECT 与 MSN/Bing/系统打点/Apple 证书 CA 直连等保留为顶部覆盖层(国内遥测走 `GEOSITE,cn,DIRECT` 不加规则),外网下载域名(release-assets/objects/codeload.github.com、raw.githubusercontent.com、dl.google.com、download.jetbrains.com)走 Proxy-Download——细节见 `docs/memory.md`
- 试验/踩坑细节(WS 实验、全量 WS 切换、Bearer/会话亲和实验、tcpFastOpen、遥测 REJECT 依据)归档于 `docs/memory.md`,本文件仅保留现状事实与约定
- 客户端自定义覆盖层规则与模板解耦:内容为 4 个规则文件 `client-config/custom-{reject,direct,download,proxy}.txt`(**payload: YAML 列表**,行为 domain,与 Loyalsoldier 同构;纯数据,**不含策略名**,任意配置按自己策略绑定;**条目语义:`+.域名`=后缀匹配(含子域,对应 DOMAIN-SUFFIX),裸域名=仅精确——本组条目统一 `+.` 前缀**);策略绑定与顺序在模板 rules 顶部「自定义覆盖层装配」块(顺序契约:AND-REJECT > `custom-reject`(REJECT)> `custom-proxy`(Proxy)> `custom-direct`(DIRECT)> `custom-download`(Proxy-Download)> GEOSITE cn),各列表经 `rule-providers.custom-*`(type http,url=jsdelivr `https://cdn.jsdelivr.net/gh/fangzy/voynix@main/client-config/custom-*.txt`,behavior domain,interval 86400,format 默认 yaml)拉取;改规则 = 编辑对应 txt → git push → 重跑 gen(自动 purge jsdelivr 缓存,`GEN_SKIP_PURGE=1` 可跳过)→ 客户端 reload/周期刷新生效。⚠️ 依赖仓库公开(jsdelivr 只服务 public);provider 拉取失败时对应组规则**静默缺失**(本地校验可用 file provider 兜底验证,详见 docs/memory.md 2026-09-03 节)。要点:同列表内顺序无意义,跨列表顺序靠装配行——新增域名守「窄先于宽」(`custom-download` 的 codeload.github.com 先于 github.com 宽规则;google 子域在 `custom-direct`,google.com 宽走 Loyalsoldier google 兜底);`custom-proxy` 仅 developer.apple.com、`custom-direct` 含 apple.com 宽直连,装配 proxy 先于 direct 即保证该代理特例先命中;AND 复合与 GEOSITE cn 无法列表化,留在装配行;⚠️ 规则文件必须 payload: 包装(纯文本逐行会按默认 yaml 解析成 0 条规则),条目须 `+.` 前缀表达后缀(裸=精确,踩坑详见 docs/memory.md)
- 客户端 Verge 本机使用细节(混合端口 7897 由 Verge 自身设置覆盖、unix socket API、更新流程)见 `docs/memory.md` 2026-09-01 节
- 更多踩坑(FC 保留 FC_ 前缀 env、Xray 移除 allowInsecure、/bin/sh 多字节变量名、ACR 个人版未开通)见 `docs/memory.md` 2026-09-01 节

## 维护规则

本文件是项目事实基准,供 AI 代理与协作者使用。**只记录现状与结论,不写更新日志/变更过程与日期**(试验、踩坑与变更细节统一归档 `docs/memory.md`)。当以下任一发生变化时,**必须在同一次改动中同步更新本文件**:
- 项目结构(顶层目录/关键文件增删移)
- 构建、测试、校验命令(如 `mihomo -t`、`gen-client-config.sh`、`deploy-fc.sh` 用法)
- 架构边界(传输协议、端口、鉴权方式、节点清单)
- 开发约定(环境变量、配置模板、CI/CD 行为)
- 本文件记录的其他事实(Xray 版本、函数规格、踩坑结论)

同步更新须与改动同批完成:修正过期描述、补齐新事实、保持 COMMANDS 与 WHERE TO LOOK 与实际一致,禁止只改代码不同步本文件。
