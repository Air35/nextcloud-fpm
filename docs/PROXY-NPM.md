# Proxy reverso no Nginx Proxy Manager

O TLS termina no NPM. O Nextcloud confia nos cabeçalhos `X-Forwarded-*` vindos de `NC_TRUSTED_PROXIES` e gera os
links com `https://NC_DOMAIN`.

## NPM no mesmo host ou em outro host

| | NPM em Docker **neste** host | NPM em **outro** host (ou fora do Docker) |
| --- | --- | --- |
| Override | `cp docker-compose.override.yml.example docker-compose.override.yml` | Sem override |
| Como o NPM chega | Pela rede Docker `PROXY_NETWORK`, pelo nome do container | Pela porta publicada em `WEB_BIND` |
| `WEB_BIND` | Indiferente (o override remove as portas) | IP da LAN deste host (ex.: `192.168.10.20`); `127.0.0.1` só se o NPM roda no host sem Docker |
| `NC_TRUSTED_PROXIES` | `172.16.0.0/12` (padrão) | Padrão **+ IP do NPM**: `172.16.0.0/12 192.168.10.5` |
| Firewall | Nada a abrir | Portas web **só** para o IP do NPM, no firewall do Proxmox ou na chain `DOCKER-USER` (abaixo) |

### Restringir as portas ao NPM (NPM em outro host)

Porta publicada pelo Docker **não** passa pelas regras de entrada do host (`INPUT`, UFW): o Docker encaminha antes
(DNAT/FORWARD). Regra de firewall comum "liberar só para o IP do NPM" não protege nada; sem filtro, qualquer
máquina da LAN chega em HTTP puro ao Nextcloud e aos editores (inclusive o console admin do Collabora).

Duas formas que funcionam:

1. **Firewall do Proxmox na VM** (mais simples): na aba *Firewall* da VM, aceitar as portas web só do IP do NPM e
   descartar o resto. Filtra antes de o pacote chegar à VM.
2. **Chain `DOCKER-USER`** dentro da VM (é a chain que o Docker reserva para isso):

   ```bash
   NPM=192.168.10.5
   for p in 8080 8081 9980; do   # NC_HTTP_PORT, ONLYOFFICE_HTTP_PORT, COLLABORA_HTTP_PORT
     iptables -I DOCKER-USER -p tcp -m conntrack --ctorigdstport $p --ctdir ORIGINAL ! -s $NPM -j DROP
   done
   ```

   `--ctorigdstport` compara a porta original (antes do DNAT do Docker). Torne persistente com
   `iptables-persistent` (ou o equivalente em nftables).

Com NPM em outro host, o tráfego entre o NPM e o Nextcloud é HTTP sem TLS na LAN. Aceitável numa rede de servidores
isolada; se passar por rede de usuários, prefira o NPM no mesmo host.

## Destinos

| Serviço | Com o override | Sem o override |
| --- | --- | --- |
| Nextcloud | `nextcloud-web` porta `80` | `WEB_BIND` porta `NC_HTTP_PORT` (8080) |
| OnlyOffice | `nextcloud-onlyoffice` porta `80` | `WEB_BIND` porta `ONLYOFFICE_HTTP_PORT` (8081) |
| Collabora | `nextcloud-collabora` porta `9980` | `WEB_BIND` porta `COLLABORA_HTTP_PORT` (9980) |

Os nomes começam com `COMPOSE_PROJECT_NAME` (padrão `nextcloud`). Esquema `http` nos três.

## Proxy Host do Nextcloud

- *Details*: Block Common Exploits e **Websockets Support** ligados.
- *SSL*: certificado, Force SSL, HTTP/2, HSTS.
- *Advanced*:

  ```nginx
  client_max_body_size 0;
  proxy_request_buffering off;
  proxy_buffering off;
  proxy_read_timeout 3600s;
  proxy_send_timeout 3600s;

  location = /.well-known/carddav { return 301 $scheme://$host/remote.php/dav; }
  location = /.well-known/caldav  { return 301 $scheme://$host/remote.php/dav; }
  ```

`client_max_body_size 0` e o buffering desligado evitam que uploads grandes falhem (413) ou passem pelo disco do NPM.

## OnlyOffice e Collabora

Proxy Host próprio para cada um, com **Websockets Support** ligado (os dois editores dependem dele) e SSL igual ao
do Nextcloud. O Collabora só aceita o Nextcloud de `https://NC_DOMAIN` (`aliasgroup1` no compose).

## Conferência

```bash
docker compose exec -u www-data app php occ config:system:get overwrite.cli.url
docker compose exec -u www-data app php occ setupchecks | grep -i proxy   # não deve haver aviso
curl -sI https://<NC_DOMAIN>/status.php | head -1
```

## Fontes

- [Nextcloud: Reverse proxy](https://docs.nextcloud.com/server/stable/admin_manual/configuration_server/reverse_proxy_configuration.html)
- Fórum: [413 no WebDAV atrás do NPM](https://help.nextcloud.com/t/webdav-http-error-request-entity-too-large/228103)
