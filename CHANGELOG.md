# Changelog

## [1.0.0] — 2026-12-11

Primeira versão, no padrão dos projetos atuais e com as mesmas variáveis do nextcloud-apache 2.0.

### Adicionado
- Compose com `nextcloud:*-fpm`, nginx (`web`) servindo estáticos e repassando o PHP, MariaDB, Redis com senha,
  cron, db-backup; OnlyOffice e Collabora por perfil
- `config/nginx/nginx.conf.template` adaptado da configuração oficial do manual (Nextcloud 35) para trás do NPM:
  redirecionamentos relativos, sem limite de corpo, sem buffer em disco
- `config/php-fpm/zz-nextcloud.conf`: pool dinâmico parametrizado pelo `.env` (`FPM_*`), `clear_env = no`, slowlog
- Pastas de dados por variável (`NC_*_DIR`) com as travas de unidade montada
- `setup.sh --importar-apache`: cria o `.env` a partir de uma instância do nextcloud-apache (mesma versão em -fpm,
  mesmas senhas) e recusa subir com os containers do apache ainda criados. Dados nunca copiados: aponta as pastas
  (padrão) ou, com `--mover-dados`, faz rename da `data/` no mesmo sistema de arquivos (recusa entre sistemas de
  arquivos diferentes e com montagens dentro de `data/`)
- Scripts: `occ-config.sh`, `dump-db.sh`, `atualizar-nextcloud.sh`, `atualizar-mariadb.sh`
- Docs: servidor, migração do apache, armazenamento, NPM (mesmo host ou outro), atualização, plano do MariaDB,
  backup, desempenho, problemas comuns, requisitos de hardware
- `config/npm/` (blocos da aba Advanced do NPM para Nextcloud e editores) e `scripts/npm-config.sh`, que mostra
  campo por campo o Proxy Host desta instância e testa a conexão de dentro do NPM; `docs/PROXY-NPM.md` reescrito
  para o FPM (mesmo host, outro host, vindo do apache)

### Correções da auditoria independente
- nginx: config virou template (`config/nginx/nginx.conf.template`); o upstream é o nome único do container
  (`<projeto>-app`), não o alias `app`, que podia colidir com outro stack na rede do NPM; `web` reinicia junto
  quando o `app` é recriado
- Pastas com modo explícito (instalação nova saía com `NC_HTML_DIR` 700 e o nginx não lia)
- Demais correções iguais às do nextcloud-apache (MariaDB, atualização, dump, segredos, docs); aviso de que os dois
  projetos compartilham `COMPOSE_PROJECT_NAME` depois da migração
