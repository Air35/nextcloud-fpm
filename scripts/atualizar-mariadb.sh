#!/usr/bin/env bash
# =============================================================================
#  atualizar-mariadb.sh - troca a versão do MariaDB (inclusive major) com rollback
# =============================================================================
#
#  Plano completo e quando usar: docs/MARIADB-ATUALIZACAO.md. Resumo do que faz:
#    1. Confere a versão atual e mostra o salto pedido
#    2. Dump lógico com modo de manutenção (scripts/dump-db.sh --manutencao)
#    3. Liga a manutenção, para app/cron/db-backup e desliga o MariaDB de forma limpa
#       (innodb_fast_shutdown=0, recomendado antes de upgrade de major)
#    4. Copia a pasta do banco INTEIRA (NC_DB_DIR) para NC_BACKUP_DIR/mariadb-<versão>-<data>:
#       é o rollback, porque um datadir atualizado não volta para a versão antiga
#    5. Troca MARIADB_IMAGE_TAG, sobe o db (MARIADB_AUTO_UPGRADE roda o mariadb-upgrade)
#    6. ANALYZE das tabelas do Nextcloud (planos de consulta mudam entre majors)
#    7. Sobe o resto, desliga a manutenção e confere com o occ
#
#  Uso:
#    scripts/atualizar-mariadb.sh --para 11.8
#    scripts/atualizar-mariadb.sh --para 11.8 --sem-copia   (pula o passo 4; NÃO recomendado)
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
umask 077

PARA=""
COPIA=1
die()   { echo "ERRO: $*" >&2; exit 1; }
aviso() { echo "AVISO: $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --para)      PARA="${2:-}"; shift 2 ;;
    --sem-copia) COPIA=0; shift ;;
    -h|--help)   sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "parâmetro desconhecido: $1" ;;
  esac
done
[[ -n "$PARA" ]] || die "informe a tag de destino: --para 11.8"
[[ "$PARA" =~ ^[0-9]+\.[0-9]+ ]] || die "use uma tag com versão (ex.: 11.8 ou 11.8.5), não latest/lts"
[[ -f .env ]] || die "sem .env: rode ./setup.sh primeiro"

envget() { sed -n "s/^$1=//p" .env | tail -1 | tr -d '"'; }
envset() {
  local k="$1" v="$2" tmp
  tmp="$(mktemp .env.tmp.XXXXXX)"
  K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]} index($0, k"=")==1 {print k "=" ENVIRON["V"]; next} {print}' .env > "$tmp"
  cat "$tmp" > .env && rm -f "$tmp"
}
occ()   { docker compose exec -T -u www-data app php occ "$@"; }
sql()   { docker compose exec -T db sh -c 'exec mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -N -e "$0"' "$1"; }
caminho() { local d; d="$(envget "$1")"; d="${d:-$2}"; [[ "$d" == /* ]] || d="$PWD/${d#./}"; printf '%s' "${d%/}"; }

# "11.4.5-MariaDB-..." -> 11.4
serie() { if [[ "$1" =~ ^([0-9]+)\.([0-9]+) ]]; then printf '%s.%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; fi; }
# compara séries: 0 se $1 < $2
menor() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$1" && "$1" != "$2" ]]; }

# --- 1. Situação --------------------------------------------------------------
docker compose ps --status running --services 2>/dev/null | grep -qx db || die "o container db não está rodando"
ATUAL_V="$(sql 'SELECT VERSION()')"
ATUAL="$(serie "$ATUAL_V")"
ALVO="$(serie "$PARA")"
TAG_ANTERIOR="$(envget MARIADB_IMAGE_TAG)"
NC_V="$(occ status --output=json 2>/dev/null | grep -o '"versionstring":"[^"]*"' | cut -d'"' -f4 || true)"; NC_V="${NC_V:-?}"

echo "MariaDB atual: $ATUAL_V (série $ATUAL). Destino: $PARA (série $ALVO). Nextcloud: $NC_V"
[[ "$ATUAL" == "$ALVO" ]] && echo "Mesma série: atualização de manutenção (o procedimento é o mesmo, só mais rápido)."
menor "$ALVO" "$ATUAL" && die "downgrade ($ATUAL -> $ALVO) não é suportado pelo MariaDB. Rollback é pela cópia da pasta (docs/MARIADB-ATUALIZACAO.md)."
cat <<EOF

Antes de seguir, confirme em docs/MARIADB-ATUALIZACAO.md:
  - que o Nextcloud $NC_V suporta o MariaDB $ALVO (tabela "Bancos suportados")
  - as notas de "Upgrading from MariaDB $ATUAL to ..." do mariadb.com
EOF
if [[ -t 0 ]]; then
  read -r -p "Continuar? [s/N]: " r
  [[ "$r" =~ ^([sS]|sim|SIM)$ ]] || die "cancelado"
fi

BKP_DIR="$(caminho NC_BACKUP_DIR ./data/backups)"
COPIA_DIR="$BKP_DIR/mariadb-$ATUAL-$(date +%Y%m%d-%H%M%S)"

# --- 1b. Imagem nova baixada ANTES de parar qualquer coisa ----------------------------
envset MARIADB_IMAGE_TAG "$PARA"
if ! docker compose pull db; then
  envset MARIADB_IMAGE_TAG "$TAG_ANTERIOR"
  die "não consegui baixar mariadb:$PARA (tag existe?). Nada foi parado; MARIADB_IMAGE_TAG voltou para $TAG_ANTERIOR."
fi
envset MARIADB_IMAGE_TAG "$TAG_ANTERIOR"

# --- 2. Dump --------------------------------------------------------------------
scripts/dump-db.sh --manutencao

# --- 3. Manutenção e parada limpa ---------------------------------------------------
occ maintenance:mode --on
trap 'echo "ATENÇÃO: o Nextcloud ficou em modo de manutenção. Depois de resolver: docker compose exec -u www-data app php occ maintenance:mode --off" >&2' ERR
docker compose stop cron db-backup app
sql 'SET GLOBAL innodb_fast_shutdown = 0'
# Desligamento completo pode levar minutos: sem o -t, o Docker mata em 10 s (banco "sujo")
docker compose stop -t 900 db
docker compose logs --tail 30 db 2>&1 | grep -q 'Shutdown complete' \
  || die "o MariaDB não registrou 'Shutdown complete' (desligamento não foi limpo). Não vou copiar nem
       atualizar sobre um banco nesse estado. Suba com ./setup.sh, confira os logs e tente de novo."

# --- 4. Cópia da pasta do banco ---------------------------------------------------
if [[ $COPIA -eq 1 ]]; then
  # Tamanho e cópia pelo próprio container (os arquivos são do usuário mysql, não do seu)
  TAM=$(docker compose run --rm --no-deps -T --entrypoint du db -sb /var/lib/mysql | awk '{print $1}')
  LIVRE=$(df -PB1 "$BKP_DIR" | awk 'NR==2{print $4}')
  (( LIVRE > TAM * 11 / 10 )) || die "espaço insuficiente em $BKP_DIR para a cópia ($((TAM / 1048576)) MB). O banco está PARADO e em manutenção: libere espaço e rode de novo, ou suba com ./setup.sh."
  mkdir -p "$COPIA_DIR"
  echo "Copiando a pasta do banco ($((TAM / 1048576)) MB) para $COPIA_DIR ..."
  docker compose run --rm --no-deps -T -v "$COPIA_DIR:/copia" --entrypoint sh db -c 'cp -a /var/lib/mysql/. /copia/'
  echo "$TAG_ANTERIOR" > "$COPIA_DIR.tag"
else
  aviso "sem cópia da pasta do banco: se der errado, o rollback é só pelo dump."
fi

# --- 5. Troca de versão ---------------------------------------------------------
envset MARIADB_IMAGE_TAG "$PARA"
docker compose up -d db
echo "Aguardando o MariaDB $PARA (MARIADB_AUTO_UPGRADE roda o mariadb-upgrade)..."
for _ in $(seq 1 120); do
  [[ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q db)" 2>/dev/null)" == "healthy" ]] && break
  sleep 5
done
[[ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q db)")" == "healthy" ]] \
  || { docker compose logs --tail 60 db >&2; die "o MariaDB $PARA não ficou saudável. Rollback: docs/MARIADB-ATUALIZACAO.md (cópia em $COPIA_DIR)"; }
echo "MariaDB agora: $(sql 'SELECT VERSION()')"
docker compose logs db 2>&1 | grep -iE 'upgrade|mariadb-upgrade' | tail -5 || true

# --- 6. Estatísticas ------------------------------------------------------------------
echo "ANALYZE nas tabelas do Nextcloud..."
docker compose exec -T db sh -c 'exec mariadb-check -uroot -p"$MARIADB_ROOT_PASSWORD" --analyze --databases "$MARIADB_DATABASE"' >/dev/null

# --- 7. Volta ao ar -------------------------------------------------------------
./setup.sh >/dev/null
occ maintenance:mode --off
trap - ERR
occ status
occ db:add-missing-indices

cat <<EOF

MariaDB atualizado: $ATUAL_V -> $(sql 'SELECT VERSION()').
Confira a interface e Administração > Visão geral. Com tudo ok por alguns dias, apague a cópia:
  $COPIA_DIR
EOF
