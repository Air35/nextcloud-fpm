# Plano de migração: salto de versão do MariaDB

Para quando o MariaDB precisar mudar de série (ex.: 11.4 → 11.8 → 12.3), seja porque a versão vai sair de
suporte, seja porque um major novo do Nextcloud deixou de aceitá-la.

## Quando é necessário

| Gatilho | O que olhar |
| --- | --- |
| Nextcloud novo deixa de suportar a série atual | "Upgrade to Nextcloud N" > System requirements. Ex.: a 35 removeu o MariaDB 10.6 (mínimo 10.11). |
| Série do MariaDB perto do fim de suporte | Calendário de LTS do MariaDB (10.11 até fev/2028; 11.4, 11.8 e 12.3 são LTS mais novas). |
| Recurso ou correção só na série nova | Release notes do MariaDB. |

Regra deste projeto: **só séries LTS** e **só as que a versão do Nextcloud em uso lista como suportadas**.

### Bancos suportados pelo Nextcloud 35

MariaDB 10.11, 11.4, 11.8 e 12.3. Qual delas é a "recomendada" muda com as revisões da página de requisitos:
confira lá antes de escolher o destino, e de novo a cada major do Nextcloud.

## Ordem das atualizações

Nextcloud e MariaDB **nunca no mesmo dia**. Se os dois precisam subir:

1. Se a versão atual do Nextcloud já suporta o MariaDB de destino: MariaDB primeiro, Nextcloud depois.
2. Se não suporta: Nextcloud primeiro (até um major que aceite os dois bancos), depois o MariaDB.

Exemplo da instância atual (NC 30 + MariaDB 11.4): o 11.4 serve do 30 ao 35, então o banco fica onde está durante
a escada do Nextcloud. Quando for para o 11.8 ou 12.3, já na 35, é este plano.

Um salto de série por vez (11.4 → 11.8, valida, depois 11.8 → 12.3). O MariaDB aceita pular séries, mas um degrau
por vez isola o que quebrou e segue as notas de upgrade de cada par de versões.

## Riscos e como o plano os cobre

| Risco | Cobertura |
| --- | --- |
| Datadir atualizado não volta para a versão antiga (não há downgrade) | Cópia fria da pasta do banco antes da troca (passo 4) |
| Corrupção ou falha no `mariadb-upgrade` | Cópia fria + dump lógico |
| Otimizador novo muda planos de consulta (desde a 11.0) e deixa consultas lentas | `ANALYZE` nas tabelas depois da troca (passo 6) |
| Opções removidas/renomeadas impedem o MariaDB de subir | Ler "Incompatible changes" do par de versões; este compose só passa opções estáveis (`command:` do `db`) |
| Gravação durante a troca | Modo de manutenção + app/cron/db-backup parados |

## Execução

### Antes (D-1)

- [ ] Ler a página "Upgrading from MariaDB X to Y" do par de versões, seção de mudanças incompatíveis.
- [ ] Conferir que a versão do Nextcloud em uso suporta a série de destino.
- [ ] Conferir espaço livre em `NC_BACKUP_DIR`: pelo menos o tamanho do banco + 10% (a cópia) + o dump.
- [ ] Testar o procedimento numa cópia (clone da VM no Proxmox, sem rede externa) se o banco for grande.
- [ ] Avisar os usuários da janela (o Nextcloud fica em manutenção durante a troca).

### Janela

Snapshot da VM e:

```bash
scripts/atualizar-mariadb.sh --para 11.8
```

O script, em ordem:

1. mostra a versão atual e a de destino, e recusa downgrade;
2. dump lógico com modo de manutenção (`scripts/dump-db.sh --manutencao`);
3. baixa a imagem nova antes de parar qualquer coisa (tag inválida não deixa o banco parado);
   liga a manutenção, para `app`, `cron` e `db-backup`, e desliga o MariaDB com `innodb_fast_shutdown=0` (desligamento
   completo, recomendado antes de upgrade de major), esperando até 15 min e conferindo "Shutdown complete" no log;
4. copia a pasta do banco inteira para `NC_BACKUP_DIR/mariadb-<série>-<data>/` (e grava a tag antiga ao lado);
5. troca `MARIADB_IMAGE_TAG` e sobe o banco; o `MARIADB_AUTO_UPGRADE=1` do compose roda o `mariadb-upgrade`;
6. roda `mariadb-check --analyze` no banco do Nextcloud;
7. sobe o resto, desliga a manutenção e roda `occ status` e `occ db:add-missing-indices`.

Duração típica: minutos para bancos de poucos GB; a cópia (passo 4) é o que mais pesa.

### Validação

- [ ] `docker compose exec db mariadb --version` mostra a série nova.
- [ ] `docker compose logs db` sem erros depois do upgrade.
- [ ] Login, navegação em pastas grandes, upload, compartilhamento, calendário.
- [ ] *Administração > Visão geral* sem alertas novos de banco.
- [ ] No dia seguinte: dump do `db-backup` gerado em `NC_BACKUP_DIR/db/`.
- [ ] Comparar o tempo de carregamento de uma pasta grande com o de antes. Lentidão nova = estatísticas; rode o
      passo 6 de novo e veja [DESEMPENHO.md](DESEMPENHO.md).

### Rollback

Dentro da janela, com o problema identificado. Se o script parou no meio, o Nextcloud já está em manutenção e o
`app` parado; senão, ligue a manutenção antes (`occ maintenance:mode --on`).

```bash
docker compose stop -t 900 app cron db-backup db
# devolver a pasta do banco (pelo container, os arquivos são do usuário mysql)
COPIA=<NC_BACKUP_DIR>/mariadb-11.4-AAAAMMDD-HHMMSS
docker compose run --rm --no-deps -v "$COPIA:/copia:ro" --entrypoint sh db \
  -c 'find /var/lib/mysql -mindepth 1 -delete && cp -a /copia/. /var/lib/mysql/'
sed -i "s/^MARIADB_IMAGE_TAG=.*/MARIADB_IMAGE_TAG=$(cat "$COPIA.tag")/" .env
./setup.sh
docker compose exec -u www-data app php occ maintenance:mode --off
```

Depois de o Nextcloud ter voltado a gravar no banco novo, o rollback pela cópia **perde** o que foi gravado desde
então. Passados alguns dias, prefira corrigir para frente. Sem a cópia: banco vazio na versão antiga e restauração
do dump ([BACKUP-RESTAURACAO.md](BACKUP-RESTAURACAO.md)).

### Depois

Com alguns dias sem problema, apague a cópia (`NC_BACKUP_DIR/mariadb-*`). Registre no CHANGELOG da instância (ou
nas suas anotações em `local/`) a data e as versões.

## Fontes

- [Upgrading between major MariaDB versions](https://mariadb.com/docs/server/server-management/install-and-upgrade-mariadb/upgrading/platform-specific-upgrade-guides/upgrading-on-linux/upgrading-between-major-mariadb-versions)
- [Upgrading from MariaDB 10.11 to 11.4](https://mariadb.com/docs/server/server-management/install-and-upgrade-mariadb/upgrading/upgrading-from-to-specific-versions/upgrading-from-mariadb-10-11-to-mariadb-11-4)
- [Upgrading from MariaDB 11.4 to 11.8](https://mariadb.com/docs/server/server-management/install-and-upgrade-mariadb/upgrading/upgrading-from-to-specific-versions/upgrading-from-mariadb-11-4-to-mariadb-11-8)
- [Upgrading from MariaDB 11.8 to 12.3](https://mariadb.com/docs/server/server-management/install-and-upgrade-mariadb/upgrading/upgrading-from-to-specific-versions/upgrading-from-mariadb-11-8-to-mariadb-12-3)
- [Nextcloud: System requirements](https://docs.nextcloud.com/server/stable/admin_manual/installation/system_requirements.html) e [Upgrade to Nextcloud 35](https://docs.nextcloud.com/server/stable/admin_manual/release_notes/upgrade_to_35.html)
