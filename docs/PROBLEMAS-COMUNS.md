# Problemas comuns

Levantados no manual oficial, no fórum (help.nextcloud.com) e em guias da comunidade, filtrados para o que acontece
**neste** stack: imagem Docker fpm com nginx, MariaDB, Redis, NPM. Cada item: sintoma, causa, correção.

Atalho usado nos comandos:

```bash
occ() { docker compose exec -u www-data app php occ "$@"; }
```

Primeiro diagnóstico, sempre: `occ setupchecks` (lista todos os avisos do painel), `occ status`,
`docker compose logs --tail 100 app` e o log do Nextcloud em *Administração > Registro*.

## Acesso e proxy

### "Acesso por domínio não confiável" (Access through untrusted domain)

- **Causa:** o nome no navegador não está em `trusted_domains`. A variável `NEXTCLOUD_TRUSTED_DOMAINS` (que vem de
  `NC_DOMAIN`) **só é lida na instalação**: mudar o domínio no `.env` depois não muda nada.
- **Correção:**

  ```bash
  occ config:system:get trusted_domains
  occ config:system:set trusted_domains 1 --value=novo.dominio.com.br   # próximo índice livre
  ```

  Use só o nome, sem `https://` e sem porta. Acesso por IP da LAN também precisa estar na lista (ou use o nome).

### Aviso "A configuração do cabeçalho do proxy reverso está incorreta"

- **Causa:** a requisição chega de um IP fora de `trusted_proxies`. Neste projeto, `NC_TRUSTED_PROXIES` cobre as
  redes Docker (`172.16.0.0/12`), que é o caso do NPM em Docker no mesmo host. **NPM em outro host** chega com o IP
  dele na LAN.
- **Correção:** acrescente o IP do NPM: `NC_TRUSTED_PROXIES=172.16.0.0/12 192.168.10.5` e `./setup.sh`. Sem isso,
  todos os acessos parecem vir do proxy, o que também quebra a proteção contra força bruta (bloqueia o proxy
  inteiro).

### 502 Bad Gateway no NPM

- **Causa:** o NPM não alcança o nginx. Na migração do apache, o destino muda de `nextcloud-app` para
  `nextcloud-web` (no FPM, o `app` não fala HTTP).
- **Correção:** com o override, destino `nextcloud-web:80` e o NPM na mesma rede (`PROXY_NETWORK`). Sem override,
  destino `IP do host:NC_HTTP_PORT`, e `WEB_BIND` precisa ser um IP que o NPM alcança (127.0.0.1 só serve para NPM
  no próprio host, fora de Docker). Teste de dentro do NPM: `docker exec <npm> curl -sI http://nextcloud-web/status.php`.

### 504 Gateway Timeout / lentidão no pico

- **Causa:** todos os workers do PHP-FPM ocupados (o log do app mostra `server reached pm.max_children`), ou
  operação longa passando do timeout do proxy.
- **Correção:** [DESEMPENHO.md](DESEMPENHO.md) (`FPM_MAX_CHILDREN`) e os timeouts de
  [PROXY-NPM.md](PROXY-NPM.md).

### 413 Request Entity Too Large / upload grande falha ou some em 100%

- **Causa:** limite de corpo no proxy (o NPM usa o padrão do nginx) ou buffering do proxy em disco.
- **Correção:** no Proxy Host do NPM, `client_max_body_size 0;`, `proxy_request_buffering off;` e timeouts longos
  ([PROXY-NPM.md](PROXY-NPM.md)). Do lado dos containers já está liberado (nginx com `client_max_body_size 0`,
  `NC_PHP_UPLOAD_LIMIT`). Os clientes oficiais enviam em partes (chunks), então o problema aparece mais no navegador e
  em WebDAV direto.

### Aviso de `.well-known/caldav` / `carddav`

- **Causa:** o proxy não redireciona as URLs de descoberta.
- **Correção:** no FPM quem responde é o nginx interno (`config/nginx/nginx.conf.template`). Se o aviso aparece,
  o NPM está desviando esses caminhos: apague *Custom locations* ou `location` de `.well-known` herdados do apache
  no Proxy Host ([PROXY-NPM.md](PROXY-NPM.md)).

### "CSRF check failed" / login volta para a tela de login

- **Causa:** cookies velhos ou bloqueados, proxy mexendo no cabeçalho Cookie, disco cheio (sessão não grava) ou
  `overwriteprotocol` errado.
- **Correção:** teste em janela anônima; `df -h`; confira que `OVERWRITEPROTOCOL` é `https` (é o padrão aqui) e que o
  NPM tem "Force SSL".

## Manutenção e atualização

### Preso em "modo de manutenção"

- **Causa:** upgrade em andamento ou um processo que falhou e deixou a flag ligada.
- **Correção:** confira que não há upgrade rodando (`docker compose logs app`); então `occ maintenance:mode --off`.
  Se recusar, `occ status` mostra se há upgrade pendente: resolva-o primeiro.

### "Atualização necessária" / só alguns comandos do occ disponíveis

- **Causa:** o código (imagem) é mais novo que o banco; o upgrade automático do entrypoint falhou ou foi
  interrompido.
- **Correção:** `occ upgrade` (dentro de `tmux`/`screen`, pode demorar). Se um app trava a migração:
  `occ app:disable <app>` e `occ upgrade` de novo. Nunca troque a tag para um major mais antigo para "voltar": o
  banco já foi migrado (restaure snapshot/dump).

### "Updates between multiple major versions are unsupported"

- **Causa:** `NC_IMAGE_TAG` pulou um major. O `setup.sh` bloqueia, mas acontece com `docker compose up` direto.
- **Correção:** volte a tag para o major seguinte ao instalado e use `scripts/atualizar-nextcloud.sh`.

### Apps desabilitados depois do upgrade

- **Causa:** o upgrade desabilita apps sem versão compatível com o novo major.
- **Correção:** `occ app:list --disabled`; quando o app tiver versão nova, `occ app:update <app>` e
  `occ app:enable <app>`.

### Avisos de índices, colunas ou chaves primárias faltando

- **Correção:** `scripts/occ-config.sh --sem-apps` (roda `db:add-missing-indices`, `-columns` e `-primary-keys`).

### "Uma ou mais migrações de mimetype disponíveis"

- **Correção:** `occ maintenance:repair --include-expensive` (ou `scripts/occ-config.sh --reparo`), fora do horário.

## Arquivos e armazenamento

### HTTP 423 "arquivo está bloqueado" (file is locked)

- **Causa:** lock órfão de sincronização interrompida ou worker que caiu. Com locking no banco, os locks ficam em
  `oc_file_locks`; aqui o locking é no Redis.
- **Correção:** confira que o Redis está em uso (`occ config:system:get redis` e `memcache.locking`). Locks no Redis
  expiram sozinhos (TTL); para limpar na hora, `docker compose restart cache` (é só cache). Truncar `oc_file_locks`
  não adianta com Redis.

### "Diretório de dados inválido" / falta o `.ocdata` / "não é possível gravar"

- **Causa:** unidade de rede não montada (o Nextcloud vê a pasta vazia), dono diferente do UID 33, ou NFS com
  `root_squash` impedindo o `chown`.
- **Correção:** [ARMAZENAMENTO.md](ARMAZENAMENTO.md). O `setup.sh` já recusa subir sem o `.ocdata`; confira
  `findmnt`, dono `33:33` e modo `770` na pasta de dados.

### Erro de cron sobre a pasta de dados, mas o app funciona

- **Causa (comum em compose feito à mão):** o container `cron` não tem os mesmos volumes do `app`.
- **Neste projeto:** `app` e `cron` montam as mesmas pastas; se você mexeu no override, mantenha os dois iguais.

### Arquivos copiados direto na pasta não aparecem

- **Causa:** o Nextcloud só conhece o que está no banco.
- **Correção:** `occ files:scan --all` (ou `--path="usuario/files/pasta"`). Prefira sempre enviar pelo Nextcloud ou
  por armazenamento externo.

## Avisos do painel

| Aviso | Correção |
| --- | --- |
| Tarefas em segundo plano não executadas | `occ background:cron` e confira `docker compose ps cron` |
| Limite de memória do PHP abaixo de 512 MB | `NC_PHP_MEMORY_LIMIT` |
| OPcache / buffer de strings internas | `NC_OPCACHE_MEMORY` / `NC_OPCACHE_INTERNED` (use o valor que o aviso pede) |
| Região de telefone padrão | `occ-config.sh` já define `BR` |
| Janela de manutenção não definida | `occ-config.sh` já define |
| Sem servidor de e-mail configurado | *Administração > Configurações básicas > Servidor de e-mail* |
| Imagick sem suporte a SVG | Só afeta previews de SVG e parte do tema; pode ignorar |
| Cabeçalho HSTS ausente | HSTS no NPM (aba SSL do Proxy Host) |

## Editores

### OnlyOffice: "token de segurança do documento não está corretamente formado" / não abre

- **Causa:** `ONLYOFFICE_JWT_SECRET` diferente da chave no app ONLYOFFICE do Nextcloud, ou endereço do servidor de
  documentos errado (http vs https).
- **Correção:** a mesma chave nos dois lados; endereço `https://` do Proxy Host do OnlyOffice; Websockets ligados no
  NPM.

### Collabora: "Unauthorized WOPI host"

- **Causa:** o Nextcloud chega por um endereço que não está no `aliasgroup1` do Collabora.
- **Correção:** `NC_DOMAIN` precisa ser exatamente o domínio usado; `./setup.sh` recria o Collabora.

## Redis

### "NOAUTH Authentication required" / erro 500 depois de trocar a senha

- **Causa:** `REDIS_PASSWORD` mudou, mas o `config.php` antigo tinha outra senha gravada (instalações feitas à mão).
- **Correção:** a imagem lê `REDIS_HOST_PASSWORD` a cada requisição; confira que não há um bloco `redis` fixo no
  `config.php` (`occ config:system:get redis`). Se houver, remova-o ou atualize a senha nele.

## PHP-FPM e nginx

### 502 Bad Gateway vindo do nginx (o NPM chega, o PHP não responde)

- **Causa:** o container `app` caiu, está reiniciando (upgrade em andamento) ou o nginx não resolve `app`.
- **Correção:** `docker compose ps app` e `docker compose logs --tail 50 app`. O nginx (`web`) e o `app` precisam
  estar na mesma rede do projeto; se você mexeu no override, mantenha o `web` também na rede `default`.

### "WARNING: [pool www] server reached pm.max_children setting"

- **Causa:** mais requisições simultâneas que workers. O padrão do PHP (5) é o caso clássico; aqui o padrão é 64.
- **Correção:** `FPM_MAX_CHILDREN` conforme a RAM ([DESEMPENHO.md](DESEMPENHO.md)).

### Página sem estilo / estáticos 404, mas o login funciona

- **Causa:** o `web` monta um `NC_HTML_DIR` diferente do `app` (o nginx serve os estáticos direto do disco).
- **Correção:** o `web` e o `app` usam a mesma variável `NC_HTML_DIR`; não sobrescreva o volume de um só no override.
  Depois de atualizar o Nextcloud, `docker compose restart web` se algum asset novo não aparecer.

### "File not found." em texto puro

- **Causa:** o nginx passou um caminho de script que não existe para o PHP (ex.: `NC_HTML_DIR` vazio na primeira
  subida, antes de o `app` copiar o código).
- **Correção:** espere a instalação terminar (`docker compose logs -f app`) e recarregue.

### Requisições lentas

- O pool grava no log do `app` toda requisição mais lenta que `FPM_SLOWLOG_TIMEOUT` (padrão 10 s), com o stack
  trace do PHP: `docker compose logs app | grep -A20 'slow'`. Mostra se o tempo está no banco, num app ou em
  armazenamento externo.

## Fontes

- [Nextcloud: Issues and troubleshooting](https://docs.nextcloud.com/server/stable/admin_manual/issues/general_troubleshooting.html)
- [Nextcloud: Reverse proxy](https://docs.nextcloud.com/server/stable/admin_manual/configuration_server/reverse_proxy_configuration.html)
- [Nextcloud: Server tuning](https://docs.nextcloud.com/server/stable/admin_manual/installation/server_tuning.html)
- [Nextcloud: NGINX configuration](https://docs.nextcloud.com/server/stable/admin_manual/installation/nginx.html)
- Fórum: [pm.max_children atingido](https://help.nextcloud.com/t/nextcloud-service-crashes-when-downloading-files-at-low-speed/223364)
- Fórum: [trusted domains com Docker e proxy](https://help.nextcloud.com/t/docker-reverse-proxy-and-trusted-domains/117891),
  [aviso de proxy reverso](https://help.nextcloud.com/t/the-reverse-proxy-header-configuration-is-incorrect-or-you-are-accessing-nextcloud-from-a-trusted-proxy/139286),
  [502 com NPM](https://help.nextcloud.com/t/nextcloud-nginx-proxy-manager-502-bad-getway/128101),
  [413 no WebDAV com NPM](https://help.nextcloud.com/t/webdav-http-error-request-entity-too-large/228103),
  [cron sem o volume de dados](https://help.nextcloud.com/t/ncdata-not-found-it-does-exist/235201),
  [NFS e permissões](https://help.nextcloud.com/t/nextcloud-data-folder-invalid-permissions-setup/162496)
- [LumaDock: Nextcloud troubleshooting common errors](https://lumadock.com/tutorials/nextcloud-troubleshooting-common-errors)
