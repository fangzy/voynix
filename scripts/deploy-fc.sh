#!/bin/sh
# Voynix Xray FC 部署脚本(本地调试)
#
# 用法:
#   ./scripts/deploy-fc.sh                  # 构建镜像 → 推送 → 部署全部节点(6 海外 + 6 国内)
#   ./scripts/deploy-fc.sh build hk         # 构建推送后仅部署香港
#   ./scripts/deploy-fc.sh deploy           # 跳过构建推送,仅部署(镜像已存在)
#   ./scripts/deploy-fc.sh deploy sg        # 仅部署新加坡
#   ./scripts/deploy-fc.sh deploy tokyo     # 仅部署东京
#   FC_NODES=sg,hk,tokyo ./scripts/deploy-fc.sh            # 按 FC_NODES 批量部署(逗号分隔,与 CI 语义一致)
#   FC_NODES=sg,hk,tokyo ./scripts/deploy-fc.sh deploy     # 跳过构建,仅部署 FC_NODES 指定节点
#
# 依赖:
#   - docker(Docker Desktop,Apple Silicon 亦可)、node/npm(首次自动装 Serverless Devs)
#   - .env(统一环境变量:common/deploy/client 三节,模板见 .env.example)
# 注意:
#   - Docker Hub 仓库必须是 Public,FC 拉取无需凭据
#   - 各节点均用 Docker Hub 公共镜像
set -e

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FC_DIR="${REPO_DIR}/fc"
IMAGE_NAME="${IMAGE_NAME:-voynix-xray}"   # Docker Hub 镜像名/FC 函数名前缀(公开 fork 可改,如 myproxy)

MODE="${1:-build}"    # build(默认) | deploy
TARGET="${2:-}"       # 可选:both(全部)| 节点键;未指定时用 FC_NODES 环境变量,仍无则部署全部

# ---------- 读取统一环境变量(根目录 .env:common/deploy/client 三节) ----------
ENV_FILE="${REPO_DIR}/.env"

[ -f "$ENV_FILE" ] || {
  echo "错误: 未找到 $ENV_FILE"
  echo "请先执行: cp .env.example .env 并填写"
  exit 1
}
# 保存调用方 FC_NODES(.env 的 FC_NODES 是默认值;显式环境变量应优先)
CALLER_FC_NODES="${FC_NODES:-}"
CALLER_RELAY_ENTRIES="${RELAY_ENTRIES:-}"
. "$ENV_FILE"
[ -z "$CALLER_FC_NODES" ] || FC_NODES="$CALLER_FC_NODES"
[ -z "$CALLER_RELAY_ENTRIES" ] || RELAY_ENTRIES="$CALLER_RELAY_ENTRIES"

UUID="${UUID:-}"
FC_BEARER_TOKEN="${FC_BEARER_TOKEN:-}"
WS_PATH="${WS_PATH:-ws}"

# ---------- 校验必需变量 ----------
fail() { echo "错误: $1"; exit 1; }
[ -n "$UUID" ] || fail "UUID 未设置($ENV_FILE)"
[ -n "$FC_BEARER_TOKEN" ] || fail "FC_BEARER_TOKEN 未设置($ENV_FILE,生产触发器已开启 Bearer 鉴权)"
[ -n "$ALIBABA_CLOUD_ACCOUNT_ID" ] || fail "ALIBABA_CLOUD_ACCOUNT_ID 未设置($ENV_FILE)"
[ -n "$ALIBABA_CLOUD_ACCESS_KEY_ID" ] || fail "ALIBABA_CLOUD_ACCESS_KEY_ID 未设置($ENV_FILE)"
[ -n "$ALIBABA_CLOUD_ACCESS_KEY_SECRET" ] || fail "ALIBABA_CLOUD_ACCESS_KEY_SECRET 未设置($ENV_FILE)"
[ -n "$DOCKERHUB_USERNAME" ] || fail "DOCKERHUB_USERNAME 未设置($ENV_FILE,各节点镜像仓库 owner)"

# s.yaml 中的 ${env(...)} 需要这些变量
export UUID IMAGE_NAME FC_BEARER_TOKEN WS_PATH
export DOCKERHUB_USERNAME
# aliyun CLI 凭据(GetTrigger 查询出口节点 fcapp.run 域名;与 Serverless Devs 的 s config 相互独立)
export ALIBABA_CLOUD_ACCESS_KEY_ID ALIBABA_CLOUD_ACCESS_KEY_SECRET
# 中转入口配置(单字段,格式:入口短码>出口短码,分号分隔多条;如 sh>hk = shanghai 入口链到 hk 出口)
# 入口/出口短码经 resolve_node_key 解析为真实节点 key;出口节点 fcapp.run 域名由下方自动查询(无需手填)
# 节点短码别名(新增别名在此扩展,与 gen-client-config.sh 保持一致)
resolve_node_key() {
  case "$1" in
    bj) echo "beijing" ;;
    hz) echo "hangzhou" ;;
    sh) echo "shanghai" ;;
    sz) echo "shenzhen" ;;
    *)  echo "$1" ;;
  esac
}
# 中转路由 → 承载函数资源键(fc/s.yaml vars.relay_routes)
# 一个 FC 函数的出口由 RELAY_EXIT_HOST 固定:sh>hk 复用 voynix-shanghai,sh>tokyo 必须用独立函数 voynix-sh-tokyo
resolve_relay_func() {
  python3 -c "
import yaml, sys
d = yaml.safe_load(open('$FC_DIR/s.yaml'))
print(((d.get('vars') or {}).get('relay_routes') or {}).get(sys.argv[1], ''))
" "$1" 2>/dev/null
}
# 全部中转承载函数键(用于拦截「按中转配置却未声明路由」的部署,避免注入 direct.invalid 占位)
list_relay_funcs() {
  python3 -c "
import yaml
d = yaml.safe_load(open('$FC_DIR/s.yaml'))
vals = list(((d.get('vars') or {}).get('relay_routes') or {}).values())
print(' '.join(dict.fromkeys(vals)))
" 2>/dev/null
}
export RELAY_ENTRIES="${RELAY_ENTRIES:-}"
if [ -n "$RELAY_ENTRIES" ]; then
  # 定位 aliyun CLI(GetTrigger 查询出口域名所需;RELAY_ENTRIES 为空则用不到)
  if command -v aliyun >/dev/null 2>&1; then
    ALIYUN="aliyun"
  else
    ALIYUN="/private/tmp/aliyun"
  fi
  "$ALIYUN" --version >/dev/null 2>&1 || fail "未找到 aliyun CLI(需 aliyun fc GetTrigger 查询出口节点域名;请安装或设置 ALIYUN 路径)"
fi
# 查询节点 fcapp.run 域名(机制同 gen-client-config.sh:解析 s.yaml region/functionName → GetTrigger → urlInternet;结果缓存)
EXIT_HOST_CACHE=""
fetch_exit_host() {
  local key="$1" host meta region fn url
  # 显式覆盖优先(格式: key=host;key2=host2):本地 FC API 不可达(如海外 endpoint 被
  # fake-ip/TLS 拦截)或离线部署时用,值取自客户端现有配置或 FC 控制台
  host=$(echo "${RELAY_EXIT_HOSTS:-}" | tr ';' ' ' | tr ' ' '\n' | grep "^$key=" | head -1 | cut -d= -f2-)
  [ -n "$host" ] && { echo "$host"; return 0; }
  host=$(echo "$EXIT_HOST_CACHE" | grep "^$key|" | head -1 | cut -d'|' -f2)
  [ -n "$host" ] && { echo "$host"; return 0; }
  meta=$(python3 -c "
import yaml, sys
d = yaml.safe_load(open('$FC_DIR/s.yaml'))
res = d['resources'].get('voynix-$key')
if not res: sys.exit(1)
p = res['props']
region_var = p['region'].replace('\${vars.','').replace('}','')
print(f\"{d['vars'][region_var]}|{p['functionName']}\")
" 2>/dev/null) || return 1
  region="${meta%%|*}"
  fn="$(echo "${meta#*|}" | sed "s|\${env(IMAGE_NAME)}|${IMAGE_NAME}|g")"
  url="$("$ALIYUN" fc GetTrigger --region "$region" --functionName "$fn" --triggerName httpTrigger 2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get('httpTrigger', {}).get('urlInternet', ''))
except Exception:
    pass
")"
  [ -n "$url" ] || return 1
  host="$(echo "$url" | sed 's|https://||; s|/$||')"
  EXIT_HOST_CACHE="$EXIT_HOST_CACHE
$key|$host"
  echo "$host"
}
# 解析 RELAY_ENTRIES → "承载函数键|出口域名|路由" 映射(出口域名自动查询)
# 承载函数由 fc/s.yaml vars.relay_routes 决定:同地域不同出口 = 不同函数,避免多条路由共用同一出口
RELAY_EXIT_MAP=""
ALL_RELAY_FUNCS="$(list_relay_funcs)"
if [ -n "$RELAY_ENTRIES" ]; then
  for entry in $(echo "$RELAY_ENTRIES" | tr ';' ' '); do
    entry_key=$(resolve_node_key "$(echo "$entry" | cut -d'>' -f1)")
    exit_key=$(resolve_node_key "$(echo "$entry" | cut -s -d'>' -f2)")
    [ -n "$entry_key" ] && [ -n "$exit_key" ] || fail "RELAY_ENTRIES 格式错误: '$entry'(应为 入口短码>出口短码,如 sh>hk)"
    func_key=$(resolve_relay_func "${entry_key}>${exit_key}")
    [ -n "$func_key" ] || fail "中转路由 ${entry_key}>${exit_key} 未在 fc/s.yaml vars.relay_routes 登记承载函数(同地域多出口须独立函数)"
    exit_host=$(fetch_exit_host "$exit_key") || exit_host=""
    [ -n "$exit_host" ] || fail "RELAY_ENTRIES 中 ${entry_key}>${exit_key} 的出口节点 $exit_key 未部署或无 URL(无法建立中转链路,先部署出口节点)"
    RELAY_EXIT_MAP="$RELAY_EXIT_MAP
$func_key|$exit_host|${entry_key}>${exit_key}"
  done
fi
# s.yaml 的 ${env(RELAY_EXIT_HOST)} 需要此变量(每个入口节点部署前会覆写为对应出口)
# ⚠️ s 会对 s.yaml 全文件做 ${env()} 解析且空值报错("not found"):直连节点部署也须非空,用占位符(仅替换进 relay 块 YAML,不会被注入)
export RELAY_EXIT_HOST="${RELAY_EXIT_HOST:-direct.invalid}"
export RELAY_EXIT_PORT="${RELAY_EXIT_PORT:-443}"
export RELAY_EXIT_TLS="${RELAY_EXIT_TLS:-true}"
# CN 地域镜像:docker.io 直连不可达,走加速镜像 + digest 固定
# digest 由脚本查询 Docker Hub 自动构造(无需 .env 配置 RELAY_IMAGE;镜像站前缀可 RELAY_IMAGE_MIRROR 覆盖)
RELAY_IMAGE_MIRROR="${RELAY_IMAGE_MIRROR:-dockerproxy.net}"
RELAY_IMAGE=""
# 历史中转函数(shanghai/shenzhen)保持部署时的 1panel:latest 引用不变:引用不变时 FC 更新直接用内部缓存,
# 换引用会触发真实拉取(1panel 已不能提供 manifest → 部署失败)。新函数用 RELAY_IMAGE。
RELAY_IMAGE_LEGACY="${RELAY_IMAGE_LEGACY:-docker.1panel.live/${DOCKERHUB_USERNAME}/${IMAGE_NAME}:latest}"
export RELAY_IMAGE_LEGACY
# 查询 Docker Hub 上 <user>/<image>:latest 的最新 digest,构造 CN 加速镜像地址(惰性调用,仅部署 CN 中转入口时执行)
query_relay_image() {
  [ -n "$RELAY_IMAGE" ] && return 0
  local repo="${DOCKERHUB_USERNAME}/${IMAGE_NAME}"
  local digest
  digest=$(curl -s --max-time 30 "https://hub.docker.com/v2/repositories/${repo}/tags/latest" \
    | python3 -c "import json,sys; print(json.load(sys.stdin).get('digest',''))" 2>/dev/null)
  if [ -z "$digest" ]; then
    fail "查询 Docker Hub digest 失败($repo:latest)——请检查网络或镜像是否已推送"
  fi
  RELAY_IMAGE="${RELAY_IMAGE_MIRROR}/${repo}@${digest}"
  export RELAY_IMAGE
  echo "[deploy-fc] CN 加速镜像(自动查询 digest): ${RELAY_IMAGE}"
}

# ---------- 安装/检查 Serverless Devs ----------
if ! command -v s >/dev/null 2>&1; then
  echo "[deploy-fc] 未检测到 Serverless Devs,开始安装..."
  if command -v npm >/dev/null 2>&1; then
    npm install -g @serverless-devs/s
  else
    curl -o- https://cli.serverless-devs.com | bash
  fi
fi
command -v s >/dev/null 2>&1 || fail "Serverless Devs(s) 安装失败,请手动安装后重试"

# ---------- 配置阿里云凭证(access=default,与 s.yaml 对应) ----------
echo "[deploy-fc] 配置阿里云凭证 (access=default)"
s config add -a default \
  --AccountID "${ALIBABA_CLOUD_ACCOUNT_ID}" \
  --AccessKeyID "${ALIBABA_CLOUD_ACCESS_KEY_ID}" \
  --AccessKeySecret "${ALIBABA_CLOUD_ACCESS_KEY_SECRET}" \
  -f

# ---------- 构建 + 推送镜像 ----------
if [ "$MODE" != "deploy" ]; then
  [ -n "$DOCKERHUB_TOKEN" ] || fail "DOCKERHUB_TOKEN 未设置(构建模式需要)"

  echo "[deploy-fc] 构建镜像 (linux/amd64)..."
  docker build --platform linux/amd64 -t "${IMAGE_NAME}:latest" "$REPO_DIR/docker-image"

  echo "[deploy-fc] 推送 Docker Hub (双节点共用镜像)..."
  echo "$DOCKERHUB_TOKEN" | docker login -u "$DOCKERHUB_USERNAME" --password-stdin >/dev/null
  docker tag "${IMAGE_NAME}:latest" "docker.io/${DOCKERHUB_USERNAME}/${IMAGE_NAME}:latest"
  docker push "docker.io/${DOCKERHUB_USERNAME}/${IMAGE_NAME}:latest"
fi

# ---------- 确定部署节点 ----------
# 优先级:命令行参数 > FC_NODES 环境变量 > 全部节点(both)
# FC_NODES 与 CI/gen-client-config.sh 语义一致:逗号分隔节点键;空/纯空白 → 显式报错
VALID_KEYS="sg hk tokyo frankfurt va sv hangzhou shanghai beijing zhangjiakou huhehaote shenzhen sh-tokyo"

if [ -n "$TARGET" ]; then
  NODES="$TARGET"
elif [ -n "${FC_NODES:-}" ]; then
  [ -n "${FC_NODES//[[:space:]]/}" ] || fail "FC_NODES 为空或纯空白,未指定任何节点(示例: FC_NODES=sg,hk,tokyo)"
  NODES=$(echo "$FC_NODES" | tr ',' ' ')
else
  NODES="both"
fi

# 部署集合 = FC_NODES ∪ RELAY_ENTRIES 声明的中转承载函数(声明即部署;显式单节点 TARGET 除外,保持精确部署)
if [ "$NODES" != "both" ] && [ -z "$TARGET" ] && [ -n "$RELAY_EXIT_MAP" ]; then
  for line in $RELAY_EXIT_MAP; do
    func_key=$(echo "$line" | cut -d'|' -f1)
    case " $NODES " in
      *" $func_key "*) ;;
      *) NODES="$NODES $func_key"; echo "[deploy-fc] 中转承载函数 $func_key 自动加入部署范围(RELAY_ENTRIES 声明)";;
    esac
  done
fi

if [ "$NODES" != "both" ]; then
  for key in $NODES; do
    case " $VALID_KEYS " in
      *" $key "*) ;;
      *) fail "未知节点键 '$key'(可选: $VALID_KEYS,或 both 全部部署)" ;;
    esac
  done
fi

# 校验:RELAY_ENTRIES 声明的路由必须在部署范围内且已提供出口/加速镜像
# (CN 地域 FC 无法直连 docker.io,镜像走加速镜像 + digest 固定,见 .env deploy 节)
if [ -n "$RELAY_EXIT_MAP" ]; then
  for line in $RELAY_EXIT_MAP; do
    func_key=$(echo "$line" | cut -d'|' -f1)
    exit_host=$(echo "$line" | cut -d'|' -f2)
    case " $NODES " in
      *" $func_key "*|*" both "*)
        [ -n "$exit_host" ] || fail "RELAY_ENTRIES 中 $func_key 缺少出口域名(检查路由声明)"
        query_relay_image   # 自动查询 Docker Hub digest 构造 CN 加速镜像(无需 .env 配置 RELAY_IMAGE)
        ;;
    esac
  done
fi

# s 对 s.yaml 全文件做 ${env(RELAY_IMAGE)} 解析且空值报错("not found"):纯直连部署也须非空,给非 digest 占位
# (仅替换进 relay 块 YAML,不会被部署;中转入口已在上面校验块用自动查询的 digest 覆写)
RELAY_IMAGE="${RELAY_IMAGE:-${RELAY_IMAGE_MIRROR}/${DOCKERHUB_USERNAME}/${IMAGE_NAME}:latest}"
export RELAY_IMAGE

# ---------- 部署 FC ----------
cd "$FC_DIR"
if [ "$NODES" = "both" ]; then
  echo "[deploy-fc] 部署 全部节点(6 海外 + 6 国内 + 中转专用函数)..."
  # 逐个部署而非 s deploy -y:每个中转承载函数需在部署前注入自己的 RELAY_EXIT_HOST(RELAY_ENTRIES 解析)
  for key in $VALID_KEYS; do
    relay_exit=$(echo "$RELAY_EXIT_MAP" | grep "^$key|" | head -1 | cut -d'|' -f2)
    if [ -z "$relay_exit" ] && echo " $ALL_RELAY_FUNCS " | grep -q " $key "; then
      # 中转配置 + direct.invalid 占位会生成指向无效出口的 relay,故跳过(保持线上旧版本)
      echo "[deploy-fc]   $key: 跳过(中转承载函数,但 RELAY_ENTRIES 未声明其路由)"
      continue
    fi
    if [ -n "$relay_exit" ]; then
      export RELAY_EXIT_HOST="$relay_exit"
      # fcapp.run 域名含随机实例 id,日志不打印(尤其 CI),防暴露节点被定向攻击
      echo "[deploy-fc]   $key: 中转入口(出口 fcapp.run 域名已注入,不在日志显示)"
    fi
    echo "[deploy-fc] 部署 $key..."
    s voynix-${key} deploy -y
  done
else
  for key in $NODES; do
    relay_exit=$(echo "$RELAY_EXIT_MAP" | grep "^$key|" | head -1 | cut -d'|' -f2)
    if [ -z "$relay_exit" ] && echo " $ALL_RELAY_FUNCS " | grep -q " $key "; then
      fail "$key 是中转承载函数,但 RELAY_ENTRIES 未声明其路由(否则会注入 direct.invalid 占位;请在 RELAY_ENTRIES 声明 入口>出口)"
    fi
    if [ -n "$relay_exit" ]; then
      export RELAY_EXIT_HOST="$relay_exit"
      # fcapp.run 域名含随机实例 id,日志不打印(尤其 CI),防暴露节点被定向攻击
      echo "[deploy-fc]   $key: 中转入口(出口 fcapp.run 域名已注入,不在日志显示)"
    fi
    echo "[deploy-fc] 部署 $key..."
    s voynix-${key} deploy -y
  done
fi

echo "[deploy-fc] 完成 ✔ 请到 FC 控制台确认函数状态"
