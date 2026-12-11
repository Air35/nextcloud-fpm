# Atualização

## Nextcloud

O Nextcloud **não pula major**: de 30 para 35 são cinco atualizações (30 → 31 → 32 → 33 → 34 → 35), cada uma
com o container subindo e o `occ upgrade` rodando. O `setup.sh` recusa um `NC_IMAGE_TAG` que pule versão ou que
seja mais antigo que o instalado. Cada major tem suporte de cerca de um ano; rodar uma versão fora de suporte é
rodar sem correções de segurança.

### Caminho recomendado: o script

```bash
scripts/atualizar-nextcloud.sh --ate 35
```

Para cada major entre o instalado e o destino, ele:

0. sobe antes para a **última versão de manutenção do major instalado** (ex.: 30.0.4 → 30.0.x mais nova), como
   pede o procedimento oficial;
1. faz o dump do banco com modo de manutenção (`scripts/dump-db.sh --manutencao`);
2. troca `NC_IMAGE_TAG` para `<major>-fpm` (a última versão daquele major), baixa a imagem e roda `./setup.sh`;
3. espera o `occ status` mostrar o novo major, fora de manutenção e sem upgrade pendente (até 1 h por degrau);
4. roda `occ app:update --all` e `scripts/occ-config.sh --sem-apps` (índices, colunas, mimetypes);
5. pausa para você conferir a interface antes do próximo degrau (`--sem-pausa` desliga).

No fim, fixa `NC_IMAGE_TAG` na versão exata instalada (ex.: `35.0.3-fpm`) e lista os apps desabilitados: o
upgrade desabilita apps sem versão compatível, e você reabilita os que já tiverem.

**Antes:** snapshot da VM (o dump cobre só o banco). Se as pastas de dados estão em unidades de rede, snapshot
também no storage. Separe uma janela: em instância média, cada degrau leva de 5 a 20 minutos.

**Se um degrau falhar:** o script para naquele major com o log do app. Veja
[PROBLEMAS-COMUNS.md](PROBLEMAS-COMUNS.md) (seção "Manutenção e atualização") antes de tentar de novo. Voltar para o major anterior **não**
funciona só trocando a tag (o banco já foi migrado): o caminho é restaurar o snapshot, ou o dump daquele degrau
(`NC_BACKUP_DIR/manual/`) **num banco recriado do zero** ([BACKUP-RESTAURACAO.md](BACKUP-RESTAURACAO.md)) junto com
uma cópia do `NC_HTML_DIR` e a tag anterior no `.env`.

### Manual (um degrau)

```bash
scripts/dump-db.sh --manutencao
vi .env                          # NC_IMAGE_TAG=31-fpm  (próximo major)
docker compose pull app cron && ./setup.sh
docker compose logs -f app       # espere "Nextcloud was successfully updated"
docker compose exec -u www-data app php occ status
docker compose exec -u www-data app php occ app:update --all
scripts/occ-config.sh --sem-apps
```

Dentro do mesmo major (ex.: 35.0.1 → 35.0.3) é só trocar a tag e rodar `./setup.sh`.

### Notas de versão

Leia "Upgrade to Nextcloud N" no manual de administração de cada major antes de subir. Para este stack:

- **Banco:** a 35 exige MariaDB 10.11 ou mais novo; o 11.4 daqui atende. Troca de versão do banco:
  [MARIADB-ATUALIZACAO.md](MARIADB-ATUALIZACAO.md).
- **PHP:** vem na imagem; a 35 deixou de suportar PHP 8.2, o que não afeta a imagem oficial.
- **Apps de terceiros:** são a causa mais comum de upgrade travado. Desabilite os que não usa antes de começar.

## Outras imagens

| Imagem | Como atualizar |
| --- | --- |
| MariaDB (`MARIADB_IMAGE_TAG`) | Dentro da mesma série (11.4.x): trocar a tag e `./setup.sh`. Entre séries: `scripts/atualizar-mariadb.sh` ([plano](MARIADB-ATUALIZACAO.md)). |
| Redis (`REDIS_IMAGE_TAG`) | Sem persistência: troque a tag livremente. |
| db-backup (`DBBACKUP_IMAGE_TAG`) | Leia o changelog do nfrastack/db-backup: variáveis às vezes mudam de nome. |
| OnlyOffice / Collabora | Vêm como `latest`. Depois de validar uma versão, fixe a tag no `.env`. |

Em todos os casos: `docker compose pull` baixa as imagens antes, e `./setup.sh` recria só o que mudou.

## Fontes

- [Maintenance and release schedule](https://docs.nextcloud.com/server/stable/admin_manual/release_schedule.html)
- [Upgrade to Nextcloud 35](https://docs.nextcloud.com/server/stable/admin_manual/release_notes/upgrade_to_35.html)
- [Changelog](https://nextcloud.com/changelog/)
