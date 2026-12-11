#!/usr/bin/env bash
# =============================================================================
#  npm-config.sh - mostra o que preencher no Nginx Proxy Manager PARA ESTA INSTÂNCIA
# =============================================================================
#
#  Lê o .env e a presença do docker-compose.override.yml e imprime, campo por campo,
#  os Proxy Hosts do Nextcloud e dos editores ativos (COMPOSE_PROFILES):
#    - com override (NPM em Docker neste host): destino = nome do container, porta interna
#    - sem override (NPM em outro host):        destino = WEB_BIND, porta publicada
#  e o bloco da aba Advanced (config/npm/*.advanced.conf).
#
#  Não mexe no NPM nem nos containers. Não imprime segredos.
#
#  Uso:
#    scripts/npm-config.sh            tudo
#    scripts/npm-config.sh --testar   também testa, de dentro do NPM (só NPM em Docker neste host)
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

TESTAR=0
case "${1:-}" in
  "") ;;
  --testar) TESTAR=1 ;;
  -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "parâmetro desconhecido: $1" >&2; exit 1 ;;
esac

[[ -f .env ]] || { echo "ERRO: sem .env: rode ./setup.sh primeiro" >&2; exit 1; }
envget() { sed -n "s/^$1=//p" .env | tail -1 | sed -E 's/^"(.*)"$/\1/'; }

PROJ="$(envget COMPOSE_PROJECT_NAME)"; PROJ="${PROJ:-nextcloud}"
DOM="$(envget NC_DOMAIN)"
PERFIS=",$(envget COMPOSE_PROFILES | tr -d ' '),"
WB="$(envget WEB_BIND)"; WB="${WB:-127.0.0.1}"
REDE="$(envget PROXY_NETWORK)"; REDE="${REDE:-proxy_network}"
PROXIES="$(envget NC_TRUSTED_PROXIES)"; PROXIES="${PROXIES:-172.16.0.0/12}"

if [[ -f docker-compose.override.yml ]]; then
  CENARIO="NPM em Docker NESTE host (override ativo, rede $REDE)"
  NC_DEST="$PROJ-web";        NC_PORTA=80
  OO_DEST="$PROJ-onlyoffice"; OO_PORTA=80
  CO_DEST="$PROJ-collabora";  CO_PORTA=9980
else
  CENARIO="NPM em OUTRO host (ou no host sem Docker): portas publicadas em $WB"
  NC_DEST="$WB"; NC_PORTA="$(envget NC_HTTP_PORT)"; NC_PORTA="${NC_PORTA:-8080}"
  OO_DEST="$WB"; OO_PORTA="$(envget ONLYOFFICE_HTTP_PORT)"; OO_PORTA="${OO_PORTA:-8081}"
  CO_DEST="$WB"; CO_PORTA="$(envget COLLABORA_HTTP_PORT)"; CO_PORTA="${CO_PORTA:-9980}"
fi

linha() { printf '  %-26s %s\n' "$1" "$2"; }

proxy_host() {
  local titulo="$1" dominio="$2" dest="$3" porta="$4" adv="$5"
  echo
  echo "=== Proxy Host: $titulo ==="
  echo "[Details]"
  linha "Domain Names" "$dominio"
  linha "Scheme" "http"
  linha "Forward Hostname / IP" "$dest"
  linha "Forward Port" "$porta"
  linha "Cache Assets" "DESLIGADO"
  linha "Block Common Exploits" "ligado"
  linha "Websockets Support" "LIGADO"
  echo "[Custom locations]"
  linha "(nenhuma)" ""
  echo "[SSL]"
  linha "SSL Certificate" "Request a new SSL Certificate (Let's Encrypt) ou o existente"
  linha "Force SSL" "ligado"
  linha "HTTP/2 Support" "ligado"
  linha "HSTS Enabled" "ligado (HSTS Subdomains só se todos os subdomínios forem HTTPS)"
  echo "[Advanced] colar o conteúdo de $adv:"
  echo "  ----------------------------------------------------------------"
  grep -v '^#' "$adv" | sed '/^$/d; s/^/  /'
  echo "  ----------------------------------------------------------------"
}

echo "Cenário: $CENARIO"
[[ "$WB" == "127.0.0.1" && ! -f docker-compose.override.yml ]] && \
  echo "AVISO: WEB_BIND=127.0.0.1 só serve para NPM rodando neste host FORA do Docker. NPM em Docker aqui: use o override; NPM em outro host: WEB_BIND = IP da LAN." >&2

proxy_host "Nextcloud" "$DOM" "$NC_DEST" "$NC_PORTA" config/npm/nextcloud.advanced.conf
if [[ "$PERFIS" == *",onlyoffice,"* ]]; then
  proxy_host "OnlyOffice" "<domínio do OnlyOffice, ex.: office.${DOM#*.}>" "$OO_DEST" "$OO_PORTA" config/npm/editor.advanced.conf
fi
if [[ "$PERFIS" == *",collabora,"* ]]; then
  proxy_host "Collabora" "$(envget CODE_DOMAIN)" "$CO_DEST" "$CO_PORTA" config/npm/editor.advanced.conf
fi

echo
echo "=== Do lado do Nextcloud ==="
linha "NC_TRUSTED_PROXIES" "$PROXIES"
if [[ ! -f docker-compose.override.yml ]]; then
  echo "  NPM em outro host: o IP dele PRECISA estar em NC_TRUSTED_PROXIES (ex.: \"172.16.0.0/12 192.168.10.5\")"
  echo "  e as portas $NC_PORTA (e editores) restritas a ele (docs/PROXY-NPM.md, 'Restringir as portas')."
fi

if [[ $TESTAR -eq 1 ]]; then
  echo
  echo "=== Teste de dentro do NPM ==="
  [[ -f docker-compose.override.yml ]] || { echo "  --testar só para NPM em Docker neste host."; exit 0; }
  NPM="$(docker network inspect "$REDE" -f '{{range .Containers}}{{.Name}} {{end}}' 2>/dev/null | tr ' ' '\n' | grep -iE 'npm|proxy' | grep -v "^$PROJ-" | head -1 || true)"
  [[ -n "$NPM" ]] || { echo "  Não achei o container do NPM na rede $REDE (ele está nessa rede?)."; exit 1; }
  echo "  NPM: $NPM"
  if docker exec "$NPM" curl -fsS -o /dev/null "http://$NC_DEST/robots.txt"; then
    echo "  OK    nginx do Nextcloud alcançável: http://$NC_DEST/"
  else
    echo "  FALHA $NPM não alcança http://$NC_DEST/ (rede $REDE, container $NC_DEST rodando?)"
  fi
  if docker exec "$NPM" curl -fsS -H "Host: $DOM" "http://$NC_DEST/status.php" | grep -q '"installed":true'; then
    echo "  OK    PHP respondendo (status.php com Host: $DOM)"
  else
    echo "  FALHA status.php não respondeu como instalado (app rodando? domínio em trusted_domains?)"
  fi
fi
