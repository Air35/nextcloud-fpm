#!/usr/bin/env bash
# =============================================================================
#  dump-db.sh - dump manual do banco do Nextcloud (antes de atualizar ou migrar)
# =============================================================================
#
#  O dump diário automático é do container db-backup (em ${NC_BACKUP_DIR}/db).
#  Este script é para o dump pontual, na hora: antes de um upgrade de major, de
#  mexer no banco ou de migrar de servidor.
#
#  Gera ${NC_BACKUP_DIR}/manual/nextcloud-AAAAMMDD-HHMMSS.sql.gz e o .sha256.
#  Com --manutencao, liga o modo de manutenção durante o dump (consistência total
#  entre banco e arquivos) e desliga ao terminar, mesmo se falhar.
#
#  Uso:
#    scripts/dump-db.sh
#    scripts/dump-db.sh --manutencao
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
umask 077

MANUTENCAO=0
die() { echo "ERRO: $*" >&2; exit 1; }

case "${1:-}" in
  "") ;;
  --manutencao) MANUTENCAO=1 ;;
  -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) die "parâmetro desconhecido: $1" ;;
esac

[[ -f .env ]] || die "sem .env: rode ./setup.sh primeiro"
BACKUPS="$(sed -n 's/^NC_BACKUP_DIR=//p' .env | tail -1 | tr -d '"')"
BACKUPS="${BACKUPS:-./data/backups}"
DESTINO="${BACKUPS%/}/manual"
ARQ="$DESTINO/nextcloud-$(date +%Y%m%d-%H%M%S).sql.gz"
mkdir -p "$DESTINO"

occ() { docker compose exec -T -u www-data app php occ "$@"; }

if [[ $MANUTENCAO -eq 1 ]]; then
  occ maintenance:mode --on
  MANUT_TRAP='occ maintenance:mode --off'
else
  MANUT_TRAP=':'
fi

echo "Gerando $ARQ ..."
# Grava num .tmp e só renomeia depois de validar: falha não deixa dump parcial com nome de bom.
TMP="$ARQ.tmp"
trap 'rm -f "$TMP"; '"$MANUT_TRAP" EXIT
# As credenciais ficam dentro do container (variáveis MARIADB_*), não na linha de comando do host.
docker compose exec -T db sh -c \
  'exec mariadb-dump -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" --single-transaction --routines --triggers --databases "$MARIADB_DATABASE"' \
  | gzip > "$TMP"

gzip -t "$TMP" || die "arquivo gzip inválido"
zcat "$TMP" | tail -n1 | grep -q 'Dump completed' || die "dump incompleto"
mv "$TMP" "$ARQ"

sha256sum "$ARQ" > "$ARQ.sha256"
echo "OK: $ARQ ($(du -h "$ARQ" | cut -f1))"
