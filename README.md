# nextcloud-fpm

Nextcloud com **PHP-FPM** (imagem oficial `nextcloud:*-fpm`) e **nginx** na frente, em Docker Compose: MariaDB, Redis
com senha, cron em container próprio, dump diário do banco (db-backup) e, opcionais por perfil, OnlyOffice e
Collabora. HTTPS fica no Nginx Proxy Manager.

Mesmo padrão e **mesmas variáveis** do [nextcloud-apache](https://github.com/Air35/nextcloud-apache): a migração de
lá para cá é importar o `.env` e apontar para as mesmas pastas de dados
([docs/MIGRACAO-APACHE.md](docs/MIGRACAO-APACHE.md)).

Por que FPM: o nginx serve os estáticos sem ocupar processos PHP, o pool do PHP-FPM tem dimensionamento explícito e
previsível, e é a combinação que o manual do Nextcloud trata como referência de desempenho. Compensa a partir de
algumas dezenas de usuários simultâneos.

```text
NPM ──http──► web (nginx:80) ──fastcgi──► app (php-fpm:9000) ──► db (MariaDB), cache (Redis)
                 └─ estáticos direto do NC_HTML_DIR (somente leitura)
```

## Estrutura × instância

O projeto é **autocontido**: nada é instalado em `/etc`, `/opt`, `/usr` ou no systemd. A pasta do clone tem duas
partes, separadas pelo `.gitignore`:

```text
nextcloud-fpm/
│  ── ESTRUTURA (versionada) ─────────────────────────────────────────────
├── docker-compose.yml                    stack oficial (não editar)
├── docker-compose.override.yml.example   modelo: web/editores na rede do NPM
├── .env.example                          modelo de configuração
├── setup.sh                              prepara, valida e sobe a instância
├── config/                               nginx, pool do PHP-FPM, PHP (OPcache/JIT) e blocos do NPM (config/npm)
├── scripts/
│   ├── occ-config.sh                     ajustes de sistema via occ (idempotente)
│   ├── npm-config.sh                     o que preencher no NPM para esta instância (e --testar)
│   ├── dump-db.sh                        dump manual do banco (antes de atualizar)
│   ├── atualizar-nextcloud.sh            sobe o Nextcloud um major por vez (ex.: 30 -> 35)
│   ├── atualizar-mariadb.sh              troca a versão do MariaDB com cópia para rollback
│   └── apps.example.txt                  modelo da lista de apps
├── docs/                                 servidor, migração, atualização, backup, desempenho, NPM
│
│  ── INSTÂNCIA (local, ignorada pelo Git) ───────────────────────────────
├── .env                                  senhas, domínio, versões, perfis
├── docker-compose.override.yml           personalização local (opcional)
├── local/                                fontes, apps.txt, anotações
│   ├── fonts/                            fontes extras do OnlyOffice/Collabora
│   └── apps.txt                          apps instalados pelo occ-config.sh
└── data/                                 dados (padrão; cada pasta pode ir para outra unidade)
    ├── nextcloud/                        /var/www/html: código, config, apps   (NC_HTML_DIR)
    │   └── data/                         arquivos dos usuários                 (NC_USERDATA_DIR)
    ├── db/                               MariaDB                               (NC_DB_DIR)
    ├── backups/db/                       dumps diários do db-backup            (NC_BACKUP_DIR)
    ├── backups/manual/                   dumps do scripts/dump-db.sh
    └── onlyoffice/                       dados e logs do OnlyOffice            (NC_ONLYOFFICE_DIR)
```

`git pull` atualiza só a estrutura; `.env`, override, `local/` e dados nunca são tocados nem enviados.

## Uso rápido

```bash
git clone https://github.com/Air35/nextcloud-fpm.git nextcloud && cd nextcloud
./setup.sh      # 1a vez: cria o .env com senhas geradas
vi .env         # NC_DOMAIN, COMPOSE_PROFILES, WEB_BIND, pastas NC_*_DIR
cp docker-compose.override.yml.example docker-compose.override.yml   # se o NPM roda em Docker aqui
./setup.sh      # valida, cria as pastas e sobe
scripts/occ-config.sh
```

Atualizar a estrutura: `git pull && ./setup.sh` (o setup acrescenta ao `.env` as variáveis novas, sem mexer nas
existentes). Atualizar o Nextcloud: `scripts/atualizar-nextcloud.sh --ate 35` ([docs/ATUALIZACAO.md](docs/ATUALIZACAO.md)).

Guarde o `.env` num cofre de senhas: sem ele não há restore. Este repositório é **público**: o `.env` nunca vai
para o Git.

## Documentação

| Documento | Quando usar |
| --- | --- |
| [docs/REQUISITOS-HARDWARE.md](docs/REQUISITOS-HARDWARE.md) | Antes de criar a VM: CPU, RAM e disco por número de usuários |
| [docs/SERVIDOR.md](docs/SERVIDOR.md) | Instalação nova, passo a passo, e as fontes extras |
| [docs/ARMAZENAMENTO.md](docs/ARMAZENAMENTO.md) | Pastas de dados em unidades montadas (NFS, iSCSI, disco extra), permissões e travas |
| [docs/MIGRACAO-APACHE.md](docs/MIGRACAO-APACHE.md) | Migrar uma instância do nextcloud-apache para cá (NPM no mesmo host ou em outro) |
| [docs/PROXY-NPM.md](docs/PROXY-NPM.md) | Configurar o NPM para apontar para o FPM, campo por campo (mesmo host ou outro; vindo do apache) |
| [docs/ATUALIZACAO.md](docs/ATUALIZACAO.md) | Trocar a versão do Nextcloud (um major por vez) e das outras imagens |
| [docs/MARIADB-ATUALIZACAO.md](docs/MARIADB-ATUALIZACAO.md) | Plano de salto de versão (major) do MariaDB, com rollback |
| [docs/BACKUP-RESTAURACAO.md](docs/BACKUP-RESTAURACAO.md) | O que é copiado, onde fica e como restaurar |
| [docs/DESEMPENHO.md](docs/DESEMPENHO.md) | Otimização: o que medir, o que ajustar e em que ordem |
| [docs/PROBLEMAS-COMUNS.md](docs/PROBLEMAS-COMUNS.md) | Erros frequentes (oficiais e da comunidade): sintoma, causa, correção |

Talk com vídeo para grupos: High Performance Backend em [Air35/nextcloud-hpb](https://github.com/Air35/nextcloud-hpb).
Versão com Apache (mod_php): [Air35/nextcloud-apache](https://github.com/Air35/nextcloud-apache).

Histórico de mudanças: [CHANGELOG.md](CHANGELOG.md).
