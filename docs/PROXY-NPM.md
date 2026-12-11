# Nginx Proxy Manager apontando para o nextcloud-fpm

O NPM termina o TLS e repassa em HTTP para o **nginx interno** do projeto (container `web`), que por sua vez fala
FastCGI com o PHP-FPM (`app`). O NPM **nunca** aponta para o `app`: no FPM ele não fala HTTP (porta 9000, FastCGI).

```text
cliente ──https──► NPM ──http:80──► nextcloud-web (nginx) ──fastcgi:9000──► nextcloud-app (php-fpm)
```

O atalho: depois de subir a instância, rode

```bash
scripts/npm-config.sh            # mostra, campo por campo, o que preencher no NPM para ESTA instância
scripts/npm-config.sh --testar   # NPM em Docker neste host: testa a conexão de dentro do container do NPM
```

Ele lê o `.env` e a presença do override e imprime destino, porta, opções e o bloco da aba *Advanced*.

## 1. Escolha o cenário

| | A. NPM em Docker **neste** host | B. NPM em **outro** host (ou no host, fora do Docker) |
| --- | --- | --- |
| Override | `cp docker-compose.override.yml.example docker-compose.override.yml` | Sem override |
| Como o NPM chega ao nginx | Rede Docker `PROXY_NETWORK`, pelo nome `nextcloud-web` | Porta `NC_HTTP_PORT` publicada em `WEB_BIND` |
| `WEB_BIND` | Indiferente (o override remove as portas) | IP da LAN deste host (ex.: `192.168.10.20`). `127.0.0.1` só para NPM no host sem Docker |
| `NC_TRUSTED_PROXIES` | `172.16.0.0/12` (padrão) | Padrão **+ IP do NPM**: `172.16.0.0/12 192.168.10.5` |
| Firewall | Nada a abrir | Portas web **só** para o IP do NPM ([seção 5](#5-restringir-as-portas-ao-npm-cenário-b)) |

Depois de mudar o override ou o `.env`: `./setup.sh`.

### Cenário A: o NPM precisa estar na mesma rede

```bash
docker network inspect proxy_network -f '{{range .Containers}}{{.Name}} {{end}}'
```

A lista deve ter o container do NPM **e** `nextcloud-web`. Se o NPM não aparece, a rede dele tem outro nome
(ajuste `PROXY_NETWORK` no `.env`) ou ele não está em rede externa nenhuma. No compose do NPM:

```yaml
services:
  npm:
    networks: [proxy_network]
networks:
  proxy_network:
    external: true
```

## 2. Proxy Host do Nextcloud

*Hosts > Proxy Hosts > Add Proxy Host* (ou editar o existente).

**Details**

| Campo | Cenário A | Cenário B |
| --- | --- | --- |
| Domain Names | `NC_DOMAIN` | `NC_DOMAIN` |
| Scheme | `http` | `http` |
| Forward Hostname / IP | `nextcloud-web` | IP deste host (o `WEB_BIND`) |
| Forward Port | `80` | `NC_HTTP_PORT` (8080) |
| Cache Assets | desligado | desligado |
| Block Common Exploits | ligado | ligado |
| Websockets Support | ligado | ligado |

O prefixo `nextcloud-` é o `COMPOSE_PROJECT_NAME`; se você mudou, o destino muda junto.

**Custom locations:** nenhuma. O nginx interno já trata `/.well-known/caldav` e `carddav` (com redirecionamento
relativo, que funciona atrás do NPM), os cabeçalhos de segurança e o cache dos estáticos. Repetir isso no NPM só
cria duas fontes de verdade.

"Cache Assets" desligado pelo mesmo motivo: o nginx interno já manda `Cache-Control` (com `immutable` nos recursos
versionados), e o cache do NPM em disco só atrapalha depois de uma atualização.

**SSL**

| Campo | Valor |
| --- | --- |
| SSL Certificate | Let's Encrypt (ou o existente) |
| Force SSL | ligado |
| HTTP/2 Support | ligado |
| HSTS Enabled | ligado (o nginx interno não envia HSTS: é aqui que ele entra) |

**Advanced:** cole o conteúdo de [`config/npm/nextcloud.advanced.conf`](../config/npm/nextcloud.advanced.conf):

```nginx
client_max_body_size 0;
proxy_request_buffering off;
proxy_buffering off;
proxy_max_temp_file_size 0;
proxy_connect_timeout 60s;
proxy_send_timeout 3600s;
proxy_read_timeout 3600s;
send_timeout 3600s;
```

| Diretiva | Sem ela |
| --- | --- |
| `client_max_body_size 0` | Upload grande pelo navegador ou WebDAV dá 413 (o padrão do nginx é 1 MB) |
| `proxy_request_buffering off` | O NPM grava o upload inteiro no disco dele antes de repassar: lento e enche o disco do NPM |
| `proxy_buffering off` + `proxy_max_temp_file_size 0` | Downloads grandes passam pelo disco do NPM |
| Timeouts de 3600 s | ZIP de pasta grande, upload lento ou operação demorada caem em 504 depois de 60 s |

Os mesmos tempos estão no nginx interno (`fastcgi_read_timeout`) e no PHP (`max_execution_time`): o mais curto da
cadeia é o que vale.

## 3. OnlyOffice e Collabora (se o perfil estiver ativo)

Um Proxy Host para cada, no domínio próprio do editor:

| | OnlyOffice | Collabora |
| --- | --- | --- |
| Forward (cenário A) | `nextcloud-onlyoffice` : `80` | `nextcloud-collabora` : `9980` |
| Forward (cenário B) | `WEB_BIND` : `ONLYOFFICE_HTTP_PORT` (8081) | `WEB_BIND` : `COLLABORA_HTTP_PORT` (9980) |
| Scheme | `http` | `http` |
| Websockets Support | **ligado** (obrigatório) | **ligado** (obrigatório) |
| SSL | igual ao do Nextcloud | igual ao do Nextcloud |
| Advanced | [`config/npm/editor.advanced.conf`](../config/npm/editor.advanced.conf) | idem |

## 4. Vindo do nextcloud-apache

Edite o Proxy Host existente; não precisa recriar:

| Cenário | O que muda |
| --- | --- |
| A (NPM em Docker aqui) | *Forward Hostname*: `nextcloud-app` → **`nextcloud-web`**. Porta continua `80`. Troque o *Advanced* pelo bloco acima e apague as *Custom locations* / `location` de `.well-known` que existiam para o apache. Editores: sem mudança. |
| B (NPM em outro host) | Nada no destino (mesmo IP e porta, se `NC_HTTP_PORT` é o mesmo). Atualize só o *Advanced*. |

Faça a troca na janela da migração, logo depois de subir o FPM ([MIGRACAO-APACHE.md](MIGRACAO-APACHE.md)). Rollback:
destino de volta para `nextcloud-app`.

## 5. Restringir as portas ao NPM (cenário B)

Porta publicada pelo Docker **não** passa pelas regras de entrada do host (`INPUT`, UFW): o Docker encaminha antes
(DNAT/FORWARD). "Liberar só para o IP do NPM" no UFW não protege nada; sem filtro, qualquer máquina da LAN chega em
HTTP puro ao Nextcloud e aos editores (inclusive o console admin do Collabora).

1. **Firewall do Proxmox na VM** (mais simples): na aba *Firewall* da VM, aceitar as portas web só do IP do NPM e
   descartar o resto.
2. **Chain `DOCKER-USER`** dentro da VM:

   ```bash
   NPM=192.168.10.5
   for p in 8080 8081 9980; do   # NC_HTTP_PORT, ONLYOFFICE_HTTP_PORT, COLLABORA_HTTP_PORT
     iptables -I DOCKER-USER -p tcp -m conntrack --ctorigdstport $p --ctdir ORIGINAL ! -s $NPM -j DROP
   done
   ```

   `--ctorigdstport` compara a porta original (antes do DNAT do Docker). Torne persistente com
   `iptables-persistent` (ou o equivalente em nftables).

No cenário B o tráfego entre o NPM e o nginx interno é HTTP sem TLS na LAN. Aceitável numa rede de servidores
isolada; se passar por rede de usuários, prefira o cenário A.

## 6. Conferência

```bash
scripts/npm-config.sh --testar                                             # cenário A
curl -sI https://<NC_DOMAIN>/status.php | head -1                          # HTTP/2 200
curl -sI https://<NC_DOMAIN>/.well-known/caldav | grep -i location        # /remote.php/dav/
docker compose exec -u www-data app php occ setupchecks | grep -iE 'proxy|well-known|header'   # sem avisos
```

| Sintoma | Causa provável |
| --- | --- |
| 502 Bad Gateway | Destino `nextcloud-app` (vindo do apache), NPM fora da `PROXY_NETWORK`, ou `web` parado |
| 413 Request Entity Too Large | Bloco *Advanced* não aplicado (salvou o Proxy Host?) |
| 504 em operação longa | Timeouts do *Advanced* ou `FPM_MAX_CHILDREN` no teto ([DESEMPENHO.md](DESEMPENHO.md)) |
| Aviso "cabeçalho do proxy reverso" | Cenário B sem o IP do NPM em `NC_TRUSTED_PROXIES` |
| Redireciona para `http://...:8080` | Não deveria (o nginx interno usa `absolute_redirect off`); confira se o *Advanced* não tem `location` antigo do apache |
| Editor abre e "perde a conexão" | *Websockets Support* desligado no Proxy Host do editor |

## Fontes

- [Nextcloud: Reverse proxy](https://docs.nextcloud.com/server/stable/admin_manual/configuration_server/reverse_proxy_configuration.html)
- [Nextcloud: NGINX configuration](https://docs.nextcloud.com/server/stable/admin_manual/installation/nginx.html)
- Fórum: [413 no WebDAV atrás do NPM](https://help.nextcloud.com/t/webdav-http-error-request-entity-too-large/228103),
  [502 com NPM](https://help.nextcloud.com/t/nextcloud-nginx-proxy-manager-502-bad-getway/128101)
