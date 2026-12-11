# Backup e restauração

## O que copiar

| Item | Onde | Como |
| --- | --- | --- |
| Banco | `NC_BACKUP_DIR/db/` | Dump diário do container `db-backup` (horário `DBBACKUP_BEGIN`, retenção `DBBACKUP_CLEANUP_MIN`) |
| Banco, pontual | `NC_BACKUP_DIR/manual/` | `scripts/dump-db.sh` (antes de atualizar) |
| Código, config e apps | `NC_HTML_DIR` | Cópia da pasta (PBS, rclone, snapshot de ZFS) |
| Arquivos dos usuários | `NC_USERDATA_DIR` | Idem; é o volume grande |
| Configuração da instância | `.env`, `docker-compose.override.yml`, `local/` | Cofre de senhas / cópia junto com os dados |

`NC_DB_DIR` (o banco vivo) entra no snapshot da VM, mas restaure o banco **pelo dump**: copiar os arquivos do
MariaDB rodando não garante consistência.

O backup da VM no PBS cobre tudo de uma vez. Para cópia fora do servidor, o mínimo é `NC_BACKUP_DIR`,
`NC_HTML_DIR`, `NC_USERDATA_DIR` e o `.env`. Se as pastas estão em unidades montadas (NFS/iSCSI), o backup da VM
**não** as inclui: copie-as no storage de origem.

## Restaurar o banco

```bash
docker compose exec -u www-data app php occ maintenance:mode --on   # se o app estiver no ar
docker compose stop app cron

# dump do db-backup ou do dump-db.sh (.sql.gz)
zcat <NC_BACKUP_DIR>/manual/nextcloud-AAAAMMDD-HHMMSS.sql.gz \
  | docker compose exec -T db sh -c 'exec mariadb -uroot -p"$MARIADB_ROOT_PASSWORD"'

docker compose start app cron
docker compose exec -u www-data app php occ maintenance:mode --off
docker compose exec -u www-data app php occ files:scan --all
```

O dump inclui `CREATE DATABASE`/`USE` (opção `--databases`), então vai para o banco certo. Antes de restaurar,
confira o `.sha256` ao lado do arquivo: `sha256sum -c arquivo.sql.gz.sha256`.

## Restaurar a instância inteira em outro servidor

1. Clonar o repositório na mesma versão (`git checkout` do commit em uso).
2. Copiar `.env`, `docker-compose.override.yml`, `local/`, `NC_HTML_DIR` e `NC_USERDATA_DIR` (ajuste os caminhos no
   `.env` se mudarem).
3. `docker compose up -d db` e restaurar o dump como acima.
4. `./setup.sh` (com o `.env` presente ele não gera senhas novas).
5. `occ maintenance:data-fingerprint` para os clientes de sincronização reconhecerem a restauração.
