#!/usr/bin/env bash
# =============================================================================
#  occ-config.sh - ajustes de sistema do Nextcloud via occ (idempotente)
# =============================================================================
#
#  Roda depois da instalação (e pode ser repetido após cada atualização):
#    1. Configurações de sistema: idioma/região pt_BR, fuso, janela de manutenção,
#       proteção contra força bruta, sem pasta-modelo para usuários novos
#    2. Cron como modo de tarefas em segundo plano (o container "cron" executa)
#    3. Índices, colunas e chaves primárias faltantes no banco; mimetypes
#    4. Instala e habilita os apps listados em local/apps.txt (um por linha)
#
#  Uso (na pasta do projeto ou de qualquer lugar):
#    scripts/occ-config.sh             tudo
#    scripts/occ-config.sh --sem-apps  pula o passo 4
#    scripts/occ-config.sh --reparo    inclui maintenance:repair --include-expensive (lento)
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

APPS_FILE="local/apps.txt"
COM_APPS=1
REPARO=0

die() { echo "ERRO: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sem-apps) COM_APPS=0; shift ;;
    --reparo)   REPARO=1; shift ;;
    -h|--help)  sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "parâmetro desconhecido: $1" ;;
  esac
done

occ() { docker compose exec -T -u www-data app php occ "$@"; }

# Define um valor de sistema com tipo explícito (string, integer, boolean).
sysset() {
  local nome="$1" valor="$2" tipo="${3:-string}"
  echo "  $nome = $valor ($tipo)"
  occ config:system:set "$nome" --type="$tipo" --value="$valor" >/dev/null
}

# --- Espera a instalação terminar ------------------------------------------------
echo "Aguardando o Nextcloud ficar instalado..."
for _ in $(seq 1 60); do
  if occ status --output=json 2>/dev/null | grep -q '"installed":true'; then
    break
  fi
  sleep 10
done
occ status --output=json 2>/dev/null | grep -q '"installed":true' \
  || die "o Nextcloud não ficou instalado em 10 minutos (docker compose logs app)"
echo "Nextcloud pronto."

# --- 1. Sistema ------------------------------------------------------------------
echo "Configurações de sistema:"
# Hora em UTC do início da janela de 4 h para tarefas pesadas (5 UTC = 02:00 em Brasília)
sysset maintenance_window_start 5 integer
sysset default_phone_region BR
sysset default_language pt_BR
sysset force_language pt_BR
sysset default_locale pt_BR
sysset force_locale pt_BR
sysset default_timezone America/Sao_Paulo
sysset knowledgebaseenabled false boolean
sysset allow_user_to_change_display_name false boolean
sysset remember_login_cookie_lifetime 604800 integer
sysset auth.bruteforce.protection.enabled true boolean
# Usuários novos começam com a pasta vazia (sem os arquivos de exemplo)
sysset skeletondirectory "" string
sysset templatedirectory "" string

# --- 2. Cron -------------------------------------------------------------------
echo "Tarefas em segundo plano: cron"
occ background:cron

# --- 3. Banco e mimetypes --------------------------------------------------------
echo "Manutenção do banco:"
occ db:add-missing-indices
occ db:add-missing-columns
occ db:add-missing-primary-keys
occ maintenance:mimetype:update-db
occ maintenance:mimetype:update-js
if [[ $REPARO -eq 1 ]]; then
  echo "Reparo completo (pode demorar):"
  occ maintenance:repair --include-expensive
fi

# --- 4. Apps ---------------------------------------------------------------------
if [[ $COM_APPS -eq 1 ]]; then
  if [[ -f "$APPS_FILE" ]]; then
    echo "Apps de $APPS_FILE:"
    while IFS= read -r app || [[ -n "$app" ]]; do
      app="${app%%#*}"; app="$(echo "$app" | tr -d '[:space:]')"
      [[ -z "$app" ]] && continue
      if occ app:list --output=json | grep -q "\"$app\""; then
        echo "  $app: já instalado"
      else
        occ app:install "$app" || echo "  $app: falhou a instalação (confira o nome na loja de apps)"
      fi
      occ app:enable "$app" >/dev/null && echo "  $app: habilitado"
    done < "$APPS_FILE"
  else
    echo "Sem $APPS_FILE: nenhum app extra (modelo em scripts/apps.example.txt)."
  fi
fi

echo "Concluído. Confira em Configurações de administração > Visão geral."
