#!/usr/bin/env bash
# pdf2wechat.sh — 一键安装：微信里的 PDF 工具箱（pdf2wechat 全家桶）
#   Stirling-PDF 容器（处理引擎）+ any2wechat 桥（iLink 文件收发）+ glue（数字菜单状态机）
#   + systemd 双服务 + 终端扫码绑定
# 目标读者：零基础 VPS 用户。全新机器一条命令装完，已部署机器幂等秒过。
# 前项目 (easy2Stirling-PDF) 引导件复用：Docker/daemon/网络/镜像/容器创建 + 双语 msg()。
# 免责声明与上游归属见仓库 README；本脚本遵循 MIT License。
set -u

# ---------------- 常量 ----------------
BASE="/opt/pdf2wechat"
STIRLING_BASE="$BASE/data/stirling"   # Stirling 卷与 cred
BRIDGE_DIR="$BASE/bridge"             # any2wechat clone
GLUE_DIR="$BASE/glue"                 # glue 两文件
GLUE_ENV="$BASE/glue.env"
CRED="$STIRLING_BASE/cred"
NAME="stirling-pdf"
NET="stirling-internal"
APP_PORT="127.0.0.1:8080"
IMAGE="docker.m.daocloud.io/stirlingtools/stirling-pdf:latest"
NODE_VERSION="v22.23.4"               # 钉死版本（≥22.13 才满足 any2wechat engines）
NODE_MIRROR_CN="https://registry.npmmirror.com/-/binary/node"
NODE_MIRROR_INTL="https://nodejs.org/dist"
A2W_REPO="https://github.com/geekkkk404/any2wechat.git"
GLUE_REPO="https://github.com/geekkkk404/pdf2wechat.git"
# git clone 镜像链（姊妹项目 trendradar2wechat 实测次序：直连→gh-proxy→ghfast；ghp.ci 已死不取）
GH_PROXY_FALLBACKS=("https://gh-proxy.com" "https://ghfast.top")
GLUE_PORT="8899"
BRIDGE_PORT="8788"
LANGF="$BASE/lang"

[ "$(id -u)" = "0" ] || { echo "ERROR: run as root (or sudo)"; exit 1; }

# ---------------- 语言：默认中文；PDF2W_LANG 环境变量 / $LANGF 可覆盖 ----------------
P2W_LANG_CODE="zh"
[ -f "$LANGF" ] && P2W_LANG_CODE=$(cat "$LANGF" 2>/dev/null)
[ "${PDF2W_LANG:-}" ] && P2W_LANG_CODE="$PDF2W_LANG"
case "$P2W_LANG_CODE" in en*) P2W_LANG_CODE=en ;; *) P2W_LANG_CODE=zh ;; esac

t() {
  local k="$1"; shift
  if [ "$P2W_LANG_CODE" = "zh" ]; then
    case "$k" in
      boot)          echo "[$(date '+%H:%M:%S')] 幂等引导（全新机器全执行，已部署机器秒过）…" ;;
      preflight_ok)  echo "[$(date '+%H:%M:%S')] 环境检查通过（$1）" ;;
      docker_ok)     echo "[$(date '+%H:%M:%S')] Docker 已安装，跳过" ;;
      docker_inst)   echo "[$(date '+%H:%M:%S')] 安装 Docker（探测源：腾讯内网 → 阿里云 → 官方）…" ;;
      docker_fail)   echo "❌ Docker 安装失败，请检查网络后重试" ;;
      net_ok)        echo "[$(date '+%H:%M:%S')] Docker 网络已存在，跳过" ;;
      net_new)       echo "[$(date '+%H:%M:%S')] 已创建内部网络" ;;
      image_ok)      echo "[$(date '+%H:%M:%S')] Stirling 镜像已存在，跳过" ;;
      image_pull)    echo "[$(date '+%H:%M:%S')] 拉取 Stirling 镜像（约 2GB，仅首次，视网络 2-8 分钟）…" ;;
      image_fail)    echo "❌ 镜像拉取失败，请检查网络后重试" ;;
      container_ok)  echo "[$(date '+%H:%M:%S')] Stirling 容器已存在，跳过" ;;
      container_new) echo "[$(date '+%H:%M:%S')] 创建 Stirling 容器（内存上限 ${1}MB，仅绑本机回环，预置随机管理员）…" ;;
      cred_ok)       echo "[$(date '+%H:%M:%S')] 管理员密码已写入 $CRED" ;;
      node_ok)       echo "[$(date '+%H:%M:%S')] Node $1 已存在，跳过" ;;
      node_inst)     echo "[$(date '+%H:%M:%S')] 安装 Node $1（npmmirror 大陆源优先）…" ;;
      node_fail)     echo "❌ Node 安装失败，请检查网络后重试" ;;
      clone_ok)      echo "[$(date '+%H:%M:%S')] $1 代码已就绪（$2）" ;;
      clone_fail)    echo "❌ $1 拉取失败（直连与镜像链均失败），请检查网络后重试" ;;
      glue_env)      echo "[$(date '+%H:%M:%S')] glue 配置已写入 $GLUE_ENV" ;;
      svc_ok)        echo "[$(date '+%H:%M:%S')] systemd 服务已安装：$1" ;;
      login_skip)    echo "[$(date '+%H:%M:%S')] 已有微信凭证，跳过扫码（重扫请删除 $BRIDGE_DIR/data/credentials.json）" ;;
      login_done)    echo "✅ 微信授权完成" ;;
      bind_wait)     echo "⏳ 等待你在微信里给 bot 发一句「绑定」…" ;;
      bind_timeout)  echo "⚠️ 120 秒内未检测到绑定消息。服务已就绪，绑定后即自动生效（可重跑本脚本检查）。" ;;
      done)          echo "🎉 安装完成！在微信里给 bot 发 PDF 试试（回复「帮助」看菜单）" ;;
      help_txt)      cat <<'EOT'
用法 / Usage:
  bash pdf2wechat.sh            安装/补装（幂等）/ Install (idempotent)
  bash pdf2wechat.sh --lang en  切换英文 / Switch to English
EOT
      ;;
      *) echo "$k" ;;
    esac
  else
    case "$k" in
      boot)          echo "[$(date '+%H:%M:%S')] Idempotent bootstrap (full on fresh machines, instant when already deployed)…" ;;
      preflight_ok)  echo "[$(date '+%H:%M:%S')] Preflight OK ($1)" ;;
      docker_ok)     echo "[$(date '+%H:%M:%S')] Docker already installed, skipped" ;;
      docker_inst)   echo "[$(date '+%H:%M:%S')] Installing Docker (probing: Tencent mirror → Aliyun → official)…" ;;
      docker_fail)   echo "❌ Docker installation failed. Check network and retry." ;;
      net_ok)        echo "[$(date '+%H:%M:%S')] Docker network exists, skipped" ;;
      net_new)       echo "[$(date '+%H:%M:%S')] Docker network created" ;;
      image_ok)      echo "[$(date '+%H:%M:%S')] Stirling image exists, skipped" ;;
      image_pull)    echo "[$(date '+%H:%M:%S')] Pulling Stirling image (~2GB, first time only, 2-8 min)…" ;;
      image_fail)    echo "❌ Image pull failed. Check network and retry." ;;
      container_ok)  echo "[$(date '+%H:%M:%S')] Stirling container exists, skipped" ;;
      container_new) echo "[$(date '+%H:%M:%S')] Creating Stirling container (mem limit ${1}MB, loopback-only, random admin preseeded)…" ;;
      cred_ok)       echo "[$(date '+%H:%M:%S')] Admin password written to $CRED" ;;
      node_ok)       echo "[$(date '+%H:%M:%S')] Node $1 already present, skipped" ;;
      node_inst)     echo "[$(date '+%H:%M:%S')] Installing Node $1 (npmmirror CN first)…" ;;
      node_fail)     echo "❌ Node installation failed. Check network and retry." ;;
      clone_ok)      echo "[$(date '+%H:%M:%S')] $1 code ready ($2)" ;;
      clone_fail)    echo "❌ Failed to fetch $1 (direct + proxy chain). Check network and retry." ;;
      glue_env)      echo "[$(date '+%H:%M:%S')] glue config written to $GLUE_ENV" ;;
      svc_ok)        echo "[$(date '+%H:%M:%S')] systemd service installed: $1" ;;
      login_skip)    echo "[$(date '+%H:%M:%S')] WeChat credentials exist, scan skipped (delete $BRIDGE_DIR/data/credentials.json to re-auth)" ;;
      login_done)    echo "✅ WeChat authorization complete" ;;
      bind_wait)     echo "⏳ Waiting for you to send '绑定' to the bot in WeChat…" ;;
      bind_timeout)  echo "⚠️ No binding message within 120s. Services are ready; binding takes effect automatically (rerun to check)." ;;
      done)          echo "🎉 Done! Send a PDF to the bot in WeChat (reply '帮助' for the menu)" ;;
      help_txt)      cat <<'EOT'
用法 / Usage:
  bash pdf2wechat.sh            Install (idempotent)
  bash pdf2wechat.sh --lang en  Switch to English
EOT
      ;;
      *) echo "$k" ;;
    esac
  fi
}

# ---------------- 预检 ----------------
preflight() {
  local os arch mem_mb
  # 子 shell 内取发行版信息（os-release 的 NAME 等字段会污染全局——v0.1.0 真源重验实锤：
  # 全局 $NAME 被覆盖成 "Ubuntu" → Stirling 容器被误命名、部署摘要显示错误）
  os="$(. /etc/os-release && echo "$ID $VERSION_ID")"
  arch=$(uname -m)
  case "$arch" in x86_64|arm64|aarch64) ;; *) echo "❌ unsupported arch: $arch"; exit 1 ;; esac
  mem_mb=$(awk '/MemTotal/{printf "%d",$2/1024}' /proc/meminfo)
  command -v curl >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq curl git ca-certificates >/dev/null; }
  t preflight_ok "$os, $arch, ${mem_mb}MB RAM"
  [ "$mem_mb" -lt 1800 ] && echo "⚠️ 内存 ${mem_mb}MB < 2GB：Stirling 将以低内存上限运行，OCR/大文件可能受限"
}

# ---------------- Docker + Stirling（复用前项目实测链） ----------------
b_docker() {
  command -v docker >/dev/null 2>&1 && { t docker_ok; return 0; }
  t docker_inst
  export DEBIAN_FRONTEND=noninteractive
  if curl -m 8 -sSI https://mirrors.cloud.tencent.com/ >/dev/null 2>&1; then
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://mirrors.cloud.tencent.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    echo "deb [signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.cloud.tencent.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
    apt-get update -qq && apt-get install -y -qq docker-ce docker-ce-cli containerd.io
  else
    curl -fsSL https://get.docker.com | sh -s -- --mirror Aliyun || curl -fsSL https://get.docker.com | sh
  fi
  command -v docker >/dev/null 2>&1 || { t docker_fail; exit 1; }
  if [ ! -f /etc/docker/daemon.json ]; then
    mkdir -p /etc/docker
    printf '{ "ip": "127.0.0.1", "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }\n' > /etc/docker/daemon.json
    systemctl restart docker 2>/dev/null
  fi
}

b_stirling() {
  docker network inspect "$NET" >/dev/null 2>&1 && t net_ok || { docker network create "$NET" >/dev/null && t net_new; }
  docker image inspect "$IMAGE" >/dev/null 2>&1 && t image_ok || { t image_pull; docker pull "$IMAGE" >/dev/null 2>&1 || { t image_fail; exit 1; }; }
  if docker inspect "$NAME" >/dev/null 2>&1; then
    t container_ok
    docker start "$NAME" >/dev/null 2>&1
  else
    local pw mem_mb lim
    pw=$(head -c 16 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)
    mem_mb=$(awk '/MemTotal/{printf "%d",$2/1024}' /proc/meminfo)
    lim=$(( mem_mb * 3 / 4 )); [ "$lim" -lt 1000 ] && lim=1000
    mkdir -p "$STIRLING_BASE"/{configs,logs,customFiles,pipeline,storage,tessdata}
    echo "$pw" > "$CRED" && chmod 600 "$CRED"
    t container_new "$lim"
    docker run -d --name "$NAME" --network "$NET" \
      -p "$APP_PORT:8080" \
      -v "$STIRLING_BASE/configs:/configs" -v "$STIRLING_BASE/logs:/logs" \
      -v "$STIRLING_BASE/customFiles:/customFiles" -v "$STIRLING_BASE/pipeline:/pipeline" \
      -v "$STIRLING_BASE/storage:/storage" -v "$STIRLING_BASE/tessdata:/usr/share/tessdata" \
      --memory "${lim}m" --restart unless-stopped \
      -e SECURITY_INITIALLOGIN_USERNAME=easyadmin \
      -e SECURITY_INITIALLOGIN_PASSWORD="$pw" \
      "$IMAGE" >/dev/null && t cred_ok
  fi
  # 容器存在但 cred 文件丢失（手工删除过）：从容器 env 恢复（前项目 b_cred 同款）
  if [ ! -s "$CRED" ] && docker inspect "$NAME" >/dev/null 2>&1; then
    local pw
    pw=$(docker inspect "$NAME" | python3 -c "import json,sys; [print(e.split('=',1)[1]) for e in json.load(sys.stdin)[0]['Config']['Env'] if e.startswith('SECURITY_INITIALLOGIN_PASSWORD=')]" 2>/dev/null | head -1)
    [ -n "$pw" ] && { echo "$pw" > "$CRED"; chmod 600 "$CRED"; }
  fi
}

# ---------------- Node（钉版；npmmirror 优先） ----------------
b_node() {
  if command -v node >/dev/null 2>&1; then
    local major
    major=$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)
    [ "$major" -ge 22 ] && { t node_ok "$(node --version)"; return 0; }
  fi
  t node_inst "$NODE_VERSION"
  local arch tar url
  case "$(uname -m)" in
    x86_64) arch=x64 ;;
    arm64|aarch64) arch=arm64 ;;
  esac
  tar="node-$NODE_VERSION-linux-$arch.tar.xz"
  for prefix in "$NODE_MIRROR_CN" "$NODE_MIRROR_INTL"; do
    url="$prefix/$NODE_VERSION/$tar"
    curl -fsSL --retry 2 --connect-timeout 10 -o /tmp/node.tar.xz "$url" && break
  done
  [ -s /tmp/node.tar.xz ] || { t node_fail; exit 1; }
  mkdir -p "$BASE"
  tar xf /tmp/node.tar.xz -C "$BASE" && rm -f /tmp/node.tar.xz
  ln -sf "$BASE/node-$NODE_VERSION-linux-$arch/bin/node" /usr/local/bin/node
  ln -sf "$BASE/node-$NODE_VERSION-linux-$arch/bin/npm" /usr/local/bin/npm
  command -v node >/dev/null 2>&1 || { t node_fail; exit 1; }
}

# ---------------- 代码拉取（git clone 镜像链，超时解耦） ----------------
clone_repo() { # $1=repo url  $2=dest  $3=名称
  local url dest="$2" name="$3" M TMO=60
  if git -C "$dest" rev-parse HEAD >/dev/null 2>&1; then
    # 已有本地副本即可用；更新尝试必须有超时（CN 机器 GitHub 直连常挂起，会卡死整个安装器）
    timeout 90 git -C "$dest" pull --depth 1 >/dev/null 2>&1 || true
    t clone_ok "$name" "$(git -C "$dest" rev-parse --short HEAD 2>/dev/null || echo local)"
    return 0
  fi
  for M in "" "${GH_PROXY_FALLBACKS[@]}"; do
    url="${M:+$M/}$1"
    if timeout "$TMO" git clone --depth 1 "$url" "$dest" >/dev/null 2>&1; then
      t clone_ok "$name" "$(git -C "$dest" rev-parse --short HEAD)"
      return 0
    fi
    rm -rf "$dest"
  done
  t clone_fail "$name"; exit 1
}

# ---------------- glue 配置 + systemd 服务 ----------------
b_glue() {
  mkdir -p "$GLUE_DIR"
  if [ -d "$GLUE_REPO_LOCAL" ] && [ -f "$GLUE_REPO_LOCAL/glue/main.mjs" ]; then
    cp "$GLUE_REPO_LOCAL/glue/"main.mjs "$GLUE_REPO_LOCAL/glue/"stirling.mjs "$GLUE_DIR/"   # 开发覆盖：本目录直接取
  else
    local tmp="$BASE/.pdf2wechat-src"
    rm -rf "$tmp"
    clone_repo "$GLUE_REPO" "$tmp" "pdf2wechat(glue)"
    cp "$tmp/glue/"main.mjs "$tmp/glue/"stirling.mjs "$GLUE_DIR/"
    rm -rf "$tmp"
  fi
  cat > "$GLUE_ENV" <<EOF
STIRLING_URL=http://127.0.0.1:8080
STIRLING_USER=easyadmin
STIRLING_PASS=$(cat "$CRED")
BRIDGE_WEBHOOK=http://127.0.0.1:$BRIDGE_PORT/webhook
EOF
  chmod 600 "$GLUE_ENV"
  t glue_env

  cat > /etc/systemd/system/pdf2wechat-glue.service <<EOF
[Unit]
Description=pdf2wechat glue (menu state machine + Stirling client)
After=network.target docker.service
[Service]
ExecStart=/usr/local/bin/node $GLUE_DIR/main.mjs
EnvironmentFile=$GLUE_ENV
Environment=GLUE_PORT=$GLUE_PORT
WorkingDirectory=$GLUE_DIR
Restart=always
RestartSec=3
User=root
[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/pdf2wechat-bridge.service <<EOF
[Unit]
Description=any2wechat bridge (WeChat iLink file push/pull)
After=network.target pdf2wechat-glue.service
[Service]
ExecStart=/usr/local/bin/node $BRIDGE_DIR/src/main.mjs
Environment=BRIDGE_PORT=$BRIDGE_PORT
Environment=BRIDGE_HOST=127.0.0.1
Environment=BRIDGE_RELAY_URL=http://127.0.0.1:$GLUE_PORT/
WorkingDirectory=$BRIDGE_DIR
Restart=always
RestartSec=3
User=root
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now pdf2wechat-glue.service >/dev/null 2>&1
  systemctl restart pdf2wechat-glue.service 2>/dev/null   # 幂等重跑时应用更新后的 glue 代码
  t svc_ok "pdf2wechat-glue"
  # 桥服务先 enable 不 start：凭证登录后才拉起（无凭证退出会被 systemd 反复重启）
  systemctl enable pdf2wechat-bridge.service >/dev/null 2>&1
  # 已授权的机器（重跑场景）：重启桥应用更新；未授权机器交给 login_flow 拉起
  [ -s "$BRIDGE_DIR/data/credentials.json" ] && systemctl restart pdf2wechat-bridge.service 2>/dev/null
  t svc_ok "pdf2wechat-bridge (待微信授权后启动)"
}

b_bridge_deps() {
  git -C "$BRIDGE_DIR" rev-parse HEAD >/dev/null 2>&1 || return 0
  command -v npm >/dev/null 2>&1 || return 0
  (cd "$BRIDGE_DIR" && npm ci --registry=https://registry.npmmirror.com --omit=dev --ignore-scripts >/dev/null 2>&1)
}

login_flow() {
  if [ -s "$BRIDGE_DIR/data/credentials.json" ]; then
    t login_skip
    systemctl start pdf2wechat-bridge.service 2>/dev/null
    return 0
  fi
  mkdir -p "$BRIDGE_DIR/data"
  echo "──────────────────────────────────────────────"
  echo "📱 微信授权：下方终端二维码/链接，手机微信扫码（或把链接发到手机微信打开）"
  echo "──────────────────────────────────────────────"
  (cd "$BRIDGE_DIR" && node bin/login.mjs) || { echo "❌ 登录未完成，可重跑本脚本继续"; exit 1; }
  t login_done
  systemctl start pdf2wechat-bridge.service
}

wait_binding() {
  t bind_wait
  local i
  for i in $(seq 1 60); do
    [ -s "$BRIDGE_DIR/data/session.json" ] && break
    sleep 2
  done
  if [ -s "$BRIDGE_DIR/data/session.json" ]; then
    t done
  else
    t bind_timeout
  fi
}

show_summary() {
  echo "──────────────────────────────────────────────"
  echo "  Stirling:  docker 容器 $NAME（$APP_PORT，仅本机）"
  echo "  桥:        systemd pdf2wechat-bridge（127.0.0.1:$BRIDGE_PORT）"
  echo "  glue:      systemd pdf2wechat-glue（127.0.0.1:$GLUE_PORT）"
  echo "  数据目录:  $BASE（含微信凭证与处理结果，勿泄露）"
  echo "  状态检查:  systemctl status pdf2wechat-bridge pdf2wechat-glue"
  echo "──────────────────────────────────────────────"
}

# ---------------- main ----------------
case "${1:-}" in
  --lang) P2W_LANG_CODE=en; [ "${2:-}" = "en" ] || P2W_LANG_CODE=zh; mkdir -p "$BASE"; echo "$P2W_LANG_CODE" > "$LANGF"; echo "语言已切换: $P2W_LANG_CODE / Language switched"; exit 0 ;;
  -h|--help) t help_txt; exit 0 ;;
esac
GLUE_REPO_LOCAL="${GLUE_LOCAL_DIR:-}"

t boot
preflight
b_docker
b_stirling
b_node
mkdir -p "$BASE"
clone_repo "$A2W_REPO" "$BRIDGE_DIR" "any2wechat"
b_bridge_deps
b_glue
login_flow
wait_binding
show_summary
