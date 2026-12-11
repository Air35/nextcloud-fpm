# Instalação nova

Debian 13 com Docker e o plugin Compose 2.24+. Dimensionamento: [REQUISITOS-HARDWARE.md](REQUISITOS-HARDWARE.md).
Em VM no Proxmox, reserve um disco (ou unidade de rede) para os arquivos dos usuários, separado do sistema:
[ARMAZENAMENTO.md](ARMAZENAMENTO.md).

## 1. Clonar e gerar o .env

```bash
git clone https://github.com/Air35/nextcloud-fpm.git nextcloud && cd nextcloud
./setup.sh
```

A primeira execução cria o `.env` com senhas aleatórias (não exibidas) e para.

## 2. Ajustar o .env

| Variável | O que pôr |
| --- | --- |
| `NC_DOMAIN` | Domínio público (o mesmo do Proxy Host no NPM) |
| `COMPOSE_PROFILES` | `onlyoffice`, `collabora`, os dois ou vazio |
| `CODE_DOMAIN` | Domínio do Collabora, se o perfil estiver ativo |
| `NC_*_DIR` | Pastas de dados: relativas (padrão, em `./data`) ou absolutas em unidades montadas |
| `NC_MOUNTPOINTS` | Pontos de montagem que precisam estar montados para subir |
| `WEB_BIND` | `127.0.0.1` (NPM no host), IP da LAN (NPM em outra máquina) ou indiferente com o override |
| `NC_IMAGE_TAG` | Versão atual do Nextcloud, **variante fpm** (ex.: `35.0.3-fpm`) |
| `FPM_MAX_CHILDREN` | Teto de workers PHP ([DESEMPENHO.md](DESEMPENHO.md)) |

O restante tem padrão razoável. Ajustes de desempenho: [DESEMPENHO.md](DESEMPENHO.md).

## 3. NPM em Docker neste servidor?

```bash
cp docker-compose.override.yml.example docker-compose.override.yml
```

Sem o override, as portas ficam publicadas em `WEB_BIND`. Proxy Hosts: [PROXY-NPM.md](PROXY-NPM.md).

## 4. Fontes extras (opcional)

OnlyOffice e Collabora leem fontes de `NC_FONTS_DIR` (padrão `local/fonts`), montado somente leitura. Copie os
`.ttf`/`.otf` para lá e reinicie o editor. Para o OnlyOffice reconstruir a lista de fontes:

```bash
docker compose exec onlyoffice documentserver-generate-allfonts.sh
```

As fontes ficam fora do Git: fontes do Windows/Office têm licença que não permite redistribuição, e versioná-las
deixava o repositório com centenas de MB.

## 5. Subir e configurar

```bash
./setup.sh
docker compose logs -f app          # espere a instalação terminar
cp scripts/apps.example.txt local/apps.txt && vi local/apps.txt
scripts/occ-config.sh
```

O `occ-config.sh` **força** pt_BR (`force_language` e `force_locale`): usuários não conseguem trocar o idioma da
interface. Se a empresa tiver quem precise de outro idioma, remova essas duas linhas do script ou rode
`occ config:system:delete force_language` (e `force_locale`).

## 6. Editor de documentos

No Nextcloud, como admin:

- **OnlyOffice**: app `onlyoffice`; *Administração > ONLYOFFICE*: endereço `https://<domínio do OnlyOffice>/` e a
  chave secreta = `ONLYOFFICE_JWT_SECRET` do `.env`.
- **Collabora**: app `richdocuments`; *Administração > Office*: "Usar seu próprio servidor", endereço
  `https://<CODE_DOMAIN>`.

## 7. Conferência

- *Administração > Visão geral* sem alertas (o primeiro cron leva até 5 min para rodar).
- `docker compose ps`: todos `healthy`/`running`.
- No dia seguinte, um dump em `NC_BACKUP_DIR/db/` ([BACKUP-RESTAURACAO.md](BACKUP-RESTAURACAO.md)).
