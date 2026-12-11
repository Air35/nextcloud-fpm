#!/usr/bin/env bash
# =============================================================================
#  atualizar-nextcloud.sh - sobe o Nextcloud até um major, UM MAJOR POR VEZ
# =============================================================================
#
#  O Nextcloud não pula versão major (30 -> 35 são cinco atualizações). Este script
#  faz a escada inteira. O primeiro degrau é a última versão de manutenção do major
#  instalado (ex.: 30.0.4 -> 30.0.17), como pede o procedimento oficial. Em cada degrau:
#    1. dump do banco com modo de manutenção (scripts/dump-db.sh --manutencao)
#    2. NC_IMAGE_TAG=<major>-fpm no .env, pull e ./setup.sh (que sobe o container;
#       o entrypoint da imagem roda o "occ upgrade")
#    3. espera o occ status mostrar o novo major instalado e sem upgrade pendente
#    4. atualiza os apps e roda a manutenção do banco (occ-config.sh --sem-apps)
#    5. pausa para você conferir a interface antes do próximo degrau
#  No fim, fixa a tag na versão exata instalada (ex.: 35.0.3-fpm).
#
#  Antes: snapshot da VM. O dump do banco não cobre os arquivos nem o /var/www/html.
#
#  Uso:
#    scripts/atualizar-nextcloud.sh --ate 35
#    scripts/atualizar-nextcloud.sh --ate 35 --sem-pausa     (não para entre os majors)
#    scripts/atualizar-nextcloud.sh --ate 35 --sem-dump      (só se já tem backup recente)
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

ATE=""
PAUSA=1
DUMP=1
VARIANTE="fpm"
ESPERA_MAX=3600   # segundos por degrau (upgrade de banco grande demora)

die()   { echo "ERRO: $*" >&2; exit 1; }
aviso() { echo "AVISO: $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ate)       ATE="${2:-}"; shift 2 ;;
    --sem-pausa) PAUSA=0; shift ;;
    --sem-dump)  DUMP=0; shift ;;
    -h|--help)   sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "parâmetro desconhecido: $1" ;;
  esac
done
[[ "$ATE" =~ ^[0-9]+$ ]] || die "informe o major de destino: --ate 35"
[[ -f .env ]] || die "sem .env: rode ./setup.sh primeiro"

occ() { docker compose exec -T -u www-data app php occ "$@"; }

envset() {
  local k="$1" v="$2" tmp
  tmp="$(mktemp .env.tmp.XXXXXX)"
  K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]} index($0, k"=")==1 {print k "=" ENVIRON["V"]; next} {print}' .env > "$tmp"
  cat "$tmp" > .env && rm -f "$tmp"
}
envget() { sed -n "s/^$1=//p" .env | tail -1 | tr -d '"'; }

# Campo do occ status --output=json, sem jq nem python no host. Booleanos: true/false.
status_campo() {
  occ status --output=json 2>/dev/null | grep -o "\"$1\":[^,}]*" | head -1 | cut -d: -f2- | tr -d '"' || true
}

# Versão que vem DENTRO da imagem (a que o entrypoint vai instalar)
versao_imagem() {
  docker compose exec -T app php -r 'include "/usr/src/nextcloud/version.php"; echo $OC_VersionString;' 2>/dev/null || true
}

# Espera o Nextcloud instalado ser exatamente a versão da imagem (major $1), fora de
# manutenção e sem upgrade pendente. Comparar com a imagem evita dar "pronto" antes de o
# entrypoint copiar o código novo (o version.php antigo ainda estaria em /var/www/html).
esperar_major() {
  local alvo="$1" inicio v img manut pend
  inicio=$(date +%s)
  echo "Aguardando o Nextcloud $alvo terminar de subir/atualizar (até $((ESPERA_MAX / 60)) min)..."
  while true; do
    v="$(status_campo versionstring)"
    img="$(versao_imagem)"
    manut="$(status_campo maintenance)"
    pend="$(status_campo needsDbUpgrade)"
    if [[ -n "$img" && "${img%%.*}" == "$alvo" && "$v" == "$img" && "$manut" == "false" && "$pend" == "false" ]]; then
      echo "Nextcloud $v pronto."
      return 0
    fi
    if (( $(date +%s) - inicio > ESPERA_MAX )); then
      docker compose logs --tail 50 app >&2 || true
      die "o Nextcloud não chegou ao $alvo em $((ESPERA_MAX / 60)) min (versão: ${v:-?}, manutenção: ${manut:-?}, upgrade pendente: ${pend:-?})"
    fi
    sleep 15
  done
}

# --- Situação atual -------------------------------------------------------------
docker compose ps --status running --services 2>/dev/null | grep -qx app \
  || die "o container app não está rodando: suba com ./setup.sh antes"
ATUAL_V="$(status_campo versionstring)"
[[ -n "$ATUAL_V" ]] || die "não consegui ler a versão pelo occ status"
ATUAL="${ATUAL_V%%.*}"
[[ "$(status_campo maintenance)" == "false" ]] || die "o Nextcloud está em modo de manutenção: resolva antes (docs/PROBLEMAS-COMUNS.md)"
[[ "$(status_campo needsDbUpgrade)" == "false" ]] || die "há um upgrade pendente: rode occ upgrade antes"

if (( ATUAL > ATE )); then
  echo "Instalado: $ATUAL_V. Nada a fazer para --ate $ATE."
  exit 0
fi

echo "Instalado: $ATUAL_V. Plano: última ${ATUAL}.x -> $(seq -s ' -> ' "$((ATUAL + 1))" "$ATE" 2>/dev/null)"
echo "Apps desabilitados antes de começar (para comparar no fim):"
occ app:list --disabled | sed 's/^/  /' || true
if [[ -t 0 ]]; then
  read -r -p "Snapshot da VM feito? Continuar? [s/N]: " r
  [[ "$r" =~ ^([sS]|sim|SIM)$ ]] || die "cancelado"
fi

# --- Escada ---------------------------------------------------------------------
# M == ATUAL: última versão de manutenção do major instalado; depois, um major por vez.
for (( M = ATUAL; M <= ATE; M++ )); do
  echo
  if (( M == ATUAL )); then
    echo "=================== Nextcloud $ATUAL_V -> última $M.x ==================="
  else
    echo "=================== Nextcloud $((M - 1)) -> $M ==================="
  fi
  TAG_ANTERIOR="$(envget NC_IMAGE_TAG)"

  [[ $DUMP -eq 1 ]] && scripts/dump-db.sh --manutencao

  envset NC_IMAGE_TAG "${M}-${VARIANTE}"
  if ! docker compose pull app cron; then
    envset NC_IMAGE_TAG "$TAG_ANTERIOR"
    die "não consegui baixar nextcloud:${M}-${VARIANTE}. NC_IMAGE_TAG voltou para $TAG_ANTERIOR."
  fi
  ./setup.sh
  esperar_major "$M"

  echo "Apps:"
  occ app:update --all || aviso "app:update falhou em algum app (veja acima)"
  scripts/occ-config.sh --sem-apps

  if [[ $PAUSA -eq 1 && $M -lt $ATE && -t 0 ]]; then
    echo
    echo "Confira agora: login, arquivos, Administração > Visão geral, apps desabilitados."
    read -r -p "Enter para seguir para o $((M + 1)), Ctrl+C para parar aqui: " _
  fi
done

# --- Fixa a versão exata ------------------------------------------------------------
FINAL="$(status_campo versionstring)"
if [[ "$FINAL" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  envset NC_IMAGE_TAG "${BASH_REMATCH[0]}-${VARIANTE}"
  echo "NC_IMAGE_TAG fixada em $(envget NC_IMAGE_TAG)."
  docker compose pull app cron && ./setup.sh >/dev/null
fi

echo
echo "Concluído: Nextcloud $FINAL."
echo "Apps desabilitados agora (os incompatíveis são desabilitados no upgrade; reabilite os que voltarem a ter versão):"
occ app:list --disabled | sed 's/^/  /' || true
echo "Revise Administração > Visão geral e docs/ATUALIZACAO.md (notas de versão)."
