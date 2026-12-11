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

Os dumps vêm de dois lugares, com formatos diferentes:

| Origem | Pasta | Formato |
| --- | --- | --- |
| `scripts/dump-db.sh` | `NC_BACKUP_DIR/manual/` | `.sql.gz` (gzip), com `.sha256` ao lado |
| Container `db-backup` | `NC_BACKUP_DIR/db/` | Compressão do db-backup (`.sql.zst` ou `.sql.gz`, conforme a versão da imagem) |

A restauração **apaga e recria o banco** antes de importar. Restaurar por cima do banco existente deixaria tabelas
que não estão no dump (ex.: as criadas por um upgrade de major), e o próximo `occ upgrade` falharia com "table
exists".

```bash
# 1. Parar a escrita
docker compose exec -u www-data app php occ maintenance:mode --on   # se o app estiver no ar
docker compose stop app cron

# 2. Banco vazio
docker compose exec -T db sh -c 'exec mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "
  DROP DATABASE IF EXISTS \`$MARIADB_DATABASE\`;
  CREATE DATABASE \`$MARIADB_DATABASE\` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
  GRANT ALL PRIVILEGES ON \`$MARIADB_DATABASE\`.* TO \`$MARIADB_USER\`@\`%\`;"'

# 3a. Dump do dump-db.sh (.sql.gz). Confira antes: sha256sum -c arquivo.sql.gz.sha256
zcat <NC_BACKUP_DIR>/manual/nextcloud-AAAAMMDD-HHMMSS.sql.gz \
  | docker compose exec -T db sh -c 'exec mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" "$MARIADB_DATABASE"'

# 3b. Dump do db-backup: descomprime DENTRO do container dele (tem zstd e gzip), qualquer formato
docker compose exec -T db-backup sh -c 'f=/backup/<arquivo>; case "$f" in *.zst) zstd -dc "$f";; *.gz) gzip -dc "$f";; *) cat "$f";; esac' \
  | docker compose exec -T db sh -c 'exec mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" "$MARIADB_DATABASE"'

# 4. Volta ao ar
docker compose start app cron
docker compose exec -u www-data app php occ maintenance:mode --off
docker compose exec -u www-data app php occ files:scan --all
```

O nome do banco vai explícito no comando de importação, então funciona com ou sem `CREATE DATABASE`/`USE` no dump.
Liste os arquivos do db-backup com `docker compose exec db-backup ls -lh /backup`.

## Restaurar a instância inteira em outro servidor

1. Clonar o repositório na mesma versão (`git checkout` do commit em uso).
2. Copiar `.env`, `docker-compose.override.yml`, `local/`, `NC_HTML_DIR` e `NC_USERDATA_DIR` (ajuste os caminhos no
   `.env` se mudarem).
3. `./setup.sh --nao-subir` (cria as pastas que faltam; com o `.env` presente não gera senhas novas). Sem isso, o
   `up` falha, porque as pastas precisam existir (`create_host_path: false`).
4. `docker compose up -d db` e restaurar o dump como acima.
5. `./setup.sh`.
6. `occ maintenance:data-fingerprint` para os clientes de sincronização reconhecerem a restauração.
