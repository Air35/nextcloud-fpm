# Migração do nextcloud-apache para o nextcloud-fpm

Para uma instância que roda com o [nextcloud-apache](https://github.com/Air35/nextcloud-apache) 2.0 ou mais novo.

## O que muda e o que não muda

| | Apache | FPM |
| --- | --- | --- |
| Imagem | `nextcloud:X.Y.Z-apache` | `nextcloud:X.Y.Z-fpm` (**mesma versão**) |
| Servidor web | Apache dentro do `app` (mod_php) | nginx no container `web` |
| Destino do NPM | `nextcloud-app:80` | `nextcloud-web:80` |
| Ajuste de workers | `NC_APACHE_*` | `FPM_*` |
| Banco, Redis, cron, db-backup, editores | iguais | iguais |
| `/var/www/html`, `config.php`, arquivos | — | **os mesmos**, sem conversão |

O código do Nextcloud é o mesmo nas duas imagens; a mesma versão em `-fpm` sobe sobre o mesmo `/var/www/html` e o
mesmo banco sem upgrade. Por isso a migração é trocar o "motor", com a instância parada por poucos minutos.

**Pré-requisito:** a instância apache **atualizada e estável** (não migre no meio da escada 30 → 35) e
`NC_IMAGE_TAG` fixado em versão exata (`35.0.3-apache`, não `35-apache`).

## Os dados nunca são copiados

Instâncias de clientes passam de 2 TB: copiar não é opção. O `--importar-apache` tem dois modos, e nenhum copia
arquivo:

| | A. Apontar (padrão) | B. Mover (`--mover-dados`) |
| --- | --- | --- |
| O que faz | O `.env` do FPM aponta para as pastas do projeto apache (caminho absoluto) | `mv` da pasta `data/` do apache para a do FPM: um **rename**, instantâneo para qualquer tamanho |
| Condição | Nenhuma | Projeto FPM no **mesmo sistema de arquivos** do apache (o script confere e recusa se não for) |
| Janela | Minutos | Minutos |
| Rollback | Subir o apache de novo | `mv` de volta (instantâneo) e subir o apache |
| Depois | A pasta do projeto apache **não pode ser apagada** (tem os dados) | Projeto apache pode ser arquivado |
| Precisa de root | Não | Sim (`sudo`): os arquivos são do `www-data` e do `mysql` |

Pastas em **caminho absoluto** (unidades montadas, `NC_*_DIR=/mnt/...`) não se movem em nenhum dos modos: o FPM
recebe o mesmo caminho e pronto. Só as pastas relativas dentro de `data/` participam do `mv`. As fontes
(`local/fonts`, pequenas) são copiadas.

### Por que o script recusa mover entre sistemas de arquivos

Entre sistemas de arquivos diferentes, o `mv` não renomeia: copia tudo e apaga a origem, horas para 2 TB e com a
instância parada. O `setup.sh` compara o dispositivo das duas pastas (`stat -c %d`) e para antes. Nesse caso:

- use o modo A (apontar); ou
- crie o projeto FPM no mesmo sistema de arquivos do apache (ex.: `/opt/nextcloud-fpm` ao lado de `/opt/nextcloud`);
- ou, se os dados já estão numa unidade própria (disco, LVM, dataset ZFS), **remonte a unidade** no lugar novo em
  vez de mover arquivos: ajuste o ponto de montagem no fstab (ou `zfs set mountpoint=`), monte e use o modo A com
  `NC_*_DIR` absolutos apontando para lá.

Também recusa quando há uma unidade montada **dentro** de `data/` (ex.: `data/nextcloud/data` montado de um NAS):
mover o diretório pai deixaria a montagem para trás. Ajuste o fstab para o caminho novo ou use o modo A.

## Passo a passo (forma A)

Exemplo: projeto apache em `/opt/nextcloud`, FPM em `/opt/nextcloud-fpm`.

### 1. Preparar (sem parada)

Os exemplos usam o modo A. No modo B, a importação é feita **na janela** (passo 3), porque o `mv` exige o apache
derrubado.

```bash
cd /opt/nextcloud
docker compose exec -u www-data app php occ status         # versão e sem upgrade pendente
grep ^NC_IMAGE_TAG= .env                                   # versão exata, ex.: 35.0.3-apache

git clone https://github.com/Air35/nextcloud-fpm.git /opt/nextcloud-fpm
cd /opt/nextcloud-fpm
./setup.sh --importar-apache /opt/nextcloud
```

O `--importar-apache`:

- copia todas as variáveis com o mesmo nome (domínio, senhas, perfis, versões, proxy, OPcache…);
- troca `NC_IMAGE_TAG` de `35.0.3-apache` para `35.0.3-fpm`;
- aponta `NC_HTML_DIR`, `NC_USERDATA_DIR`, `NC_DB_DIR`, `NC_BACKUP_DIR`, `NC_ONLYOFFICE_DIR` e `NC_FONTS_DIR` para as
  pastas do projeto apache, em caminho absoluto;
- usa o `NC_APACHE_MAX_WORKERS` de lá como ponto de partida de `FPM_MAX_CHILDREN`.

Revise o `.env` criado. Baixe as imagens antes da janela:

```bash
docker compose pull
```

Copie também o que for local do apache e fizer sentido aqui: `local/apps.txt`, anotações.

### 2. Decidir o NPM

`scripts/npm-config.sh` mostra exatamente o que fica no Proxy Host depois da migração. Detalhes em
[PROXY-NPM.md](PROXY-NPM.md), seção "Vindo do nextcloud-apache".

| Cenário | No FPM | No NPM, na janela |
| --- | --- | --- |
| NPM em Docker **no mesmo host** | `cp docker-compose.override.yml.example docker-compose.override.yml` | Proxy Hosts: `nextcloud-app:80` → `nextcloud-web:80` (OnlyOffice e Collabora mantêm os nomes) |
| NPM em **outro host** | Sem override; `WEB_BIND` = IP da LAN (veio do apache) e `NC_HTTP_PORT` igual ao do apache | **Nada muda**: mesmo IP e porta; só confira que `NC_TRUSTED_PROXIES` inclui o IP do NPM |

### 3. Janela

```bash
# backup
cd /opt/nextcloud
scripts/dump-db.sh --manutencao
# (snapshot da VM aqui)

# para o apache (remove os containers, os dados ficam)
docker compose exec -u www-data app php occ maintenance:mode --on
docker compose down
# os dois projetos têm o mesmo COMPOSE_PROJECT_NAME: daqui em diante, um "docker compose"
# nesta pasta agiria sobre os containers do FPM. Desarma o compose do apache:
mv .env .env.migrado-para-fpm

# só no modo B: importa movendo data/ (rename) para o projeto fpm
cd /opt/nextcloud-fpm
# sudo ./setup.sh --importar-apache /opt/nextcloud --mover-dados

# sobe o FPM
./setup.sh
docker compose ps
docker compose exec -u www-data app php occ maintenance:mode --off
```

No modo B, o `--mover-dados` confere de novo que não sobrou container do apache, que é o mesmo sistema de arquivos
e que não há montagem dentro de `data/`; só então faz o `mv` e imprime o comando de rollback.

O `setup.sh` do FPM recusa subir enquanto existirem containers `nextcloud-*` criados pela pasta do apache; por isso o
`docker compose down` lá, e não só `stop`.

NPM no mesmo host: troque agora o destino do Proxy Host para `nextcloud-web:80`.

### 4. Validar

```bash
docker compose exec -u www-data app php occ status
docker compose exec -u www-data app php occ setupchecks
curl -sI https://<NC_DOMAIN>/status.php | head -1
docker compose logs --tail 50 web app
```

- [ ] Login, navegação, upload grande pelo navegador, download.
- [ ] Cliente de desktop sincronizando; app móvel.
- [ ] CalDAV/CardDAV (`.well-known` agora vem do nginx).
- [ ] Editor (OnlyOffice/Collabora) abrindo documento.
- [ ] *Administração > Visão geral* sem avisos novos (cabeçalhos de segurança, `.well-known`, proxy).
- [ ] No dia seguinte: dump do db-backup gerado e cron rodando (*Administração > Configurações básicas*).

### 5. Rollback

```bash
cd /opt/nextcloud-fpm && docker compose down
# só no modo B: devolve os dados (rename, instantâneo)
# sudo mv /opt/nextcloud-fpm/data /opt/nextcloud/data
cd /opt/nextcloud && mv .env.migrado-para-fpm .env && ./setup.sh
# NPM no mesmo host: destino de volta para nextcloud-app:80
```

Funciona porque nada foi convertido: mesma versão, mesmas pastas, mesmo banco.

### 6. Depois

- Ajuste `FPM_*` com as medições de [DESEMPENHO.md](DESEMPENHO.md) (o FPM costuma comportar mais workers que o
  Apache com a mesma RAM, porque o nginx serve os estáticos).
- Modo A: **não apague** `/opt/nextcloud`, os dados estão lá. Para desacoplar depois, com a instância parada:
  `docker compose down`, `sudo mv /opt/nextcloud/data /opt/nextcloud-fpm/data` (mesmo sistema de arquivos), troque
  no `.env` do FPM os caminhos absolutos `/opt/nextcloud/data/...` por `./data/...` e `./setup.sh`.

## Problemas típicos da migração

| Sintoma | Causa | Correção |
| --- | --- | --- |
| 502 no NPM | Destino ainda `nextcloud-app:80` (no FPM o app não fala HTTP) | `nextcloud-web:80` |
| `setup.sh`: container pertence ao projeto em /opt/nextcloud | Containers do apache ainda criados | `docker compose down` no apache |
| `setup.sh`: NC_IMAGE_TAG pula versões / mais antigo | Tag do apache era `35-apache` e a versão real é outra | Fixe a versão exata no apache antes de importar |
| Página sem estilo | `web` sem o mesmo `NC_HTML_DIR` | Ver [PROBLEMAS-COMUNS.md](PROBLEMAS-COMUNS.md) |
| `--mover-dados`: sistemas de arquivos diferentes | Mover viraria cópia | Modo A, ou projeto no mesmo sistema de arquivos, ou remontar a unidade |
| `--mover-dados`: não consegui mover (permissão) | Arquivos do `www-data`/`mysql` | `sudo ./setup.sh --importar-apache ... --mover-dados` |
| Aviso de proxy reverso | NPM em outro host fora de `NC_TRUSTED_PROXIES` | Acrescente o IP do NPM |

## Fontes

- [Imagem oficial nextcloud (variantes apache e fpm)](https://hub.docker.com/_/nextcloud)
- [Nextcloud: NGINX configuration](https://docs.nextcloud.com/server/stable/admin_manual/installation/nginx.html)
