#!/usr/bin/env bash
set -e
[ "$(id -u)" -eq 0 ] || { echo "请用 root 运行"; exit 1; }

read -rp "你的域名（如 kfc.059888.xyz）: " DOMAIN
read -rp "商家地址（如 rfc.uhdnow.com）: " UPSTREAM

DOMAIN=$(echo "$DOMAIN" | sed -E 's#^https?://##; s#/.*##; s/[[:space:]]//g')
UPSTREAM=$(echo "$UPSTREAM" | sed 's/[[:space:]]//g')
[[ "$UPSTREAM" == http://* || "$UPSTREAM" == https://* ]] || UPSTREAM="https://$UPSTREAM"
UPSTREAM=$(echo "$UPSTREAM" | sed -E 's#^(https?://[^/]+).*#\1#')

[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || { echo "你的域名格式不对"; exit 1; }
[[ "$UPSTREAM" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || { echo "商家地址格式不对"; exit 1; }

command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh
docker compose version >/dev/null || { echo "缺少 docker compose 插件"; exit 1; }

if [ -z "$(docker ps -aq -f name='^emby-proxy$')" ] && ss -ltnp | grep -E ':(80|443)\s'; then
  echo "80/443 端口已被占用，先停掉上面的程序"; exit 1
fi

mkdir -p /root/emby-proxy/sites && cd /root/emby-proxy

# 保留旧版脚本写入的配置
if [ -f Caddyfile ] && ! grep -q '^import ' Caddyfile; then
  OLD=$(awk 'NF{print $1; exit}' Caddyfile)
  cp Caddyfile "sites/$OLD.caddy"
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

SITE="sites/$DOMAIN.caddy"
rm -f "$SITE.bak"
[ -f "$SITE" ] && cp "$SITE" "$SITE.bak"

cat > "$SITE" << EOF
$DOMAIN {
    reverse_proxy $UPSTREAM {
        header_up Host {upstream_hostport}
        flush_interval -1
    }
}
EOF

if ! docker compose run --rm --no-deps emby-proxy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile; then
  if [ -f "$SITE.bak" ]; then mv "$SITE.bak" "$SITE"; else rm "$SITE"; fi
  echo "配置有误，已撤销本次修改"; exit 1
fi

if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow 80/tcp; ufw allow 443/tcp
fi

docker compose up -d --force-recreate
sleep 15
docker compose logs --tail 30
echo "完成：https://$DOMAIN -> $UPSTREAM"
