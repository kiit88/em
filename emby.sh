#!/usr/bin/env bash
DIR=/root/emby-proxy
SELF=$(readlink -f "$0")
[ "$(id -u)" -eq 0 ] || { echo "请用 root 运行"; exit 1; }

init_files() {
  mkdir -p "$DIR/sites" && cd "$DIR" || return 1
  # 保留旧版脚本写入的配置
  if [ -f Caddyfile ] && ! grep -q '^import ' Caddyfile; then
    cp Caddyfile "sites/$(awk 'NF{print $1; exit}' Caddyfile).caddy"
  fi
  echo 'import /etc/caddy/sites/*.caddy' > Caddyfile
  cat > docker-compose.yml << 'EOF'
services:
  emby-proxy:
    image: caddy:alpine
    container_name: emby-proxy
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - ./sites:/etc/caddy/sites:ro
      - caddy_data:/data
      - caddy_config:/config

volumes:
  caddy_data:
  caddy_config:
EOF
}

install() {
  command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh
  docker compose version >/dev/null || { echo "缺少 docker compose 插件"; return 1; }
  if [ -z "$(docker ps -aq -f name='^emby-proxy$')" ] && ss -ltnp | grep -E ':(80|443)\s'; then
    echo "80/443 端口已被占用，先停掉上面的程序"; return 1
  fi
  init_files || return 1
  if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
    ufw allow 80/tcp; ufw allow 443/tcp
  fi
  docker compose up -d && echo "安装完成"
}

ready() {
  [ -f "$DIR/docker-compose.yml" ] && init_files && return 0
  echo "请先选 1 安装"; return 1
}

apply() {
  docker compose run --rm --no-deps emby-proxy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null || return 1
  docker compose up -d || return 1
  for _ in 1 2 3 4 5; do
    sleep 2
    docker exec emby-proxy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 && return 0
  done
  return 1
}

list_nodes() {
  local n=0 f
  for f in "$DIR"/sites/*.caddy; do
    [ -f "$f" ] || continue
    n=$((n+1))
    echo "$n. $(basename "$f" .caddy) -> $(awk '$1=="reverse_proxy"{print $2}' "$f")"
  done
  [ "$n" -gt 0 ] || echo "暂无反代"
}

pick_node() {
  local files=("$DIR"/sites/*.caddy) i
  list_nodes
  [ -f "${files[0]}" ] || return 1
  read -rp "输入序号（回车返回）: " i
  [ -z "$i" ] && return 1
  [[ "$i" =~ ^[1-9][0-9]*$ ]] && [ "$i" -le "${#files[@]}" ] || { echo "序号无效"; return 1; }
  SITE=${files[$((i-1))]}
  DOMAIN=$(basename "$SITE" .caddy)
}

ask_domain() {
  read -rp "你的域名: " DOMAIN
  DOMAIN=$(echo "$DOMAIN" | sed -E 's#^https?://##; s#/.*##; s/[[:space:]]//g')
  [[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || { echo "域名格式不对"; return 1; }
  SITE="$DIR/sites/$DOMAIN.caddy"
}

save_node() {
  read -rp "商家地址: " UP
  UP=$(echo "$UP" | sed 's/[[:space:]]//g')
  [[ "$UP" == http://* || "$UP" == https://* ]] || UP="https://$UP"
  UP=$(echo "$UP" | sed -E 's#^(https?://[^/]+).*#\1#')
  [[ "$UP" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || { echo "商家地址格式不对"; return 1; }
  local old=""
  [ -f "$SITE" ] && old=$(cat "$SITE")
  cat > "$SITE" << EOF
$DOMAIN {
    reverse_proxy $UP {
        header_up Host {upstream_hostport}
        flush_interval -1
    }
}
EOF
  if apply; then
    echo "完成：https://$DOMAIN -> $UP"
  else
    if [ -n "$old" ]; then echo "$old" > "$SITE"; else rm -f "$SITE"; fi
    apply
    echo "失败，已撤销本次修改"
  fi
}

remove_docker() {
  local c v pkgs
  if ! c=$(docker ps -a --format '{{.Names}}') || ! v=$(docker volume ls -q); then
    echo "无法检查 Docker，已保留"; return
  fi
  if [ -n "$c$v" ]; then
    echo "检测到其他容器或数据卷，Docker 已保留："; echo "$c"; echo "$v"; return
  fi
  command -v apt-get >/dev/null || { echo "非 Debian/Ubuntu 系统，Docker 已保留"; return; }
  pkgs=$(dpkg-query -W -f='${Package}\n' docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin docker-ce-rootless-extras docker.io docker-compose-v2 containerd 2>/dev/null)
  [ -n "$pkgs" ] || { echo "未识别 Docker 安装方式，已保留"; return; }
  apt-get purge -y $pkgs && rm -rf /var/lib/docker /var/lib/containerd && echo "Docker 已卸载"
}

while true; do
  cat << 'EOF'

========== Emby 反代面板 ==========
 1. 安装反代服务
 2. 更新 Caddy 核心
 3. 彻底卸载面板及服务
-----------------------------------
 4. 新建反代
 5. 查看反代
 6. 修改反代
 7. 删除反代
-----------------------------------
 0. 退出
EOF
  read -rp "请选择: " c || exit 0
  case "$c" in
    1) install ;;
    2) ready && docker compose pull && docker compose up -d && echo "更新完成" ;;
    3) read -rp "将删除所有反代、证书和 Docker，回车确认，输入 n 取消: " y
       if [[ ! "$y" =~ ^[nN] ]] && ready; then
         docker compose down -v --rmi all && cd /root && rm -rf "$DIR" &&
           rm -f "$SELF" /root/emby-install.sh && { echo "反代已卸载"; remove_docker; exit 0; }
       fi ;;
    4) ready && ask_domain && { [ -f "$SITE" ] && echo "反代已存在，请选 6 修改" || save_node; } ;;
    5) list_nodes ;;
    6) ready && pick_node && save_node ;;
    7) if ready && pick_node; then
         rm -f "$SITE"; apply && echo "已删除 $DOMAIN"
       fi ;;
    0) exit 0 ;;
    *) echo "无效选项" ;;
  esac
done
