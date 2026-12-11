# Armazenamento em unidades montadas

Cada pasta de dados tem a sua variável no `.env`, para poder ficar num disco ou storage diferente:

| Variável | Montada em | Conteúdo | Onde colocar |
| --- | --- | --- | --- |
| `NC_HTML_DIR` | `/var/www/html` | Código, `config.php`, apps | Disco local rápido. Pequeno (1–3 GB). |
| `NC_USERDATA_DIR` | `/var/www/html/data` | Arquivos dos usuários, versões, lixeira, previews | Onde houver espaço: disco extra, LVM, ZFS, NFS, iSCSI |
| `NC_DB_DIR` | `/var/lib/mysql` | MariaDB | **SSD/NVMe local ou bloco (iSCSI/disco virtual).** Nunca NFS/SMB. |
| `NC_BACKUP_DIR` | `/backup` (db-backup) | Dumps do banco | De preferência **outra** unidade que não a do banco |
| `NC_ONLYOFFICE_DIR` | `/var/www/onlyoffice/Data` | Cache e logs do OnlyOffice | Local |

Caminho relativo é relativo à pasta do projeto (o `setup.sh` cria). Caminho absoluto tem de existir.

## As travas

Uma unidade de rede que não montou no boot é o jeito mais comum de "perder" os arquivos: a pasta de montagem fica
vazia, o serviço sobe e grava no disco do sistema, e o Nextcloud passa a ver uma pasta de dados sem nada. Este
projeto tem três barreiras:

1. **`create_host_path: false`** em todos os binds do compose: se a pasta não existe, o container não sobe (o Docker
   não cria uma pasta vazia no lugar).
2. **`NC_MOUNTPOINTS`**: lista de pontos de montagem que o `setup.sh` exige montados (`mountpoint -q`). Declare
   aqui o ponto de montagem (ex.: `/mnt/nc-arquivos`), não a subpasta.
3. **`.ocdata`**: numa instância existente, o `setup.sh` recusa subir se `NC_USERDATA_DIR` não tem o marcador
   `.ocdata` do Nextcloud (pasta errada ou unidade vazia). Precisa de permissão de leitura na pasta: rode o
   `setup.sh` como root ou num usuário do grupo da pasta, senão ele só avisa.

O `setup.sh` também avisa quando uma pasta absoluta está no mesmo sistema de arquivos da raiz e `NC_MOUNTPOINTS`
está vazio.

## Montagem no host

Monte no **host** (fstab ou unidade systemd) e aponte a variável para a pasta montada. Não use volumes NFS do
próprio Docker: o host monta melhor, com retry, e as travas acima funcionam.

### Docker só depois da montagem

Sem isso, no boot o Docker pode subir os containers antes da unidade:

```bash
sudo systemctl edit docker.service
```

```ini
[Unit]
RequiresMountsFor=/mnt/nc-arquivos /mnt/nc-backup
```

`RequiresMountsFor` faz o Docker esperar as montagens e não subir sem elas.

### NFS

```fstab
# /etc/fstab
nas.local:/export/nextcloud  /mnt/nc-arquivos  nfs4  rw,hard,noatime,_netdev,x-systemd.mount-timeout=30  0 0
```

- `hard` (não `soft`): com `soft`, uma queda do NAS vira erro de E/S e arquivo corrompido.
- No servidor NFS, os arquivos têm de pertencer ao **UID/GID 33** (www-data no container), modo 750/770 nas pastas.
  Com `root_squash` (padrão), o container não consegue fazer `chown`: crie a pasta com dono 33:33 no próprio NAS.
- `nfs4` com `sec=sys` mapeia por número: o NAS precisa conhecer o 33 (no TrueNAS, crie um usuário com UID 33).
- File locking do Nextcloud é no Redis, não no NFS: não precisa de `lock` especial.

### SMB/CIFS

Funciona para `NC_USERDATA_DIR`, com limitações (sem permissões Unix reais, sem links simbólicos). Monte com o dono
e o modo forçados:

```fstab
//nas.local/nextcloud  /mnt/nc-arquivos  cifs  credentials=/root/.smb-nc,uid=33,gid=33,file_mode=0660,dir_mode=0770,vers=3.1.1,_netdev,nofail  0 0
```

Prefira NFS ou iSCSI quando der.

### iSCSI / disco virtual

Melhor opção para o banco fora do disco da VM: o sistema vê um disco de bloco, formatado em ext4/xfs/zfs. Monte por
UUID no fstab com `_netdev` (iSCSI) e declare em `NC_MOUNTPOINTS`.

### ZFS

Datasets separados por tipo de dado: `recordsize=1M` para `NC_USERDATA_DIR`, `recordsize=16K` para `NC_DB_DIR`,
`compression=lz4` nos dois. Snapshot do dataset do banco só é consistente com o MariaDB parado ou junto com o dump.

## Instalação nova com unidades montadas

1. Monte as unidades e confira (`findmnt`).
2. Crie as pastas com o dono certo:

   ```bash
   sudo mkdir -p /mnt/nc-arquivos/data
   sudo chown 33:33 /mnt/nc-arquivos/data && sudo chmod 770 /mnt/nc-arquivos/data
   ```

3. No `.env`: `NC_USERDATA_DIR=/mnt/nc-arquivos/data` e `NC_MOUNTPOINTS=/mnt/nc-arquivos`.
4. `./setup.sh`.

## Mudar a pasta de arquivos de uma instância existente

Como o container sempre vê `/var/www/html/data`, mudar de lugar não exige mexer no `config.php` nem no banco.
Do mais rápido para o mais lento, sem copiar quando der:

1. **Mesmo sistema de arquivos:** `sudo mv <pasta antiga> <pasta nova>` é um rename, instantâneo para qualquer
   tamanho. Confira antes com `stat -c %d` nas duas pastas (mesmo número = mesmo sistema de arquivos).
2. **A pasta já é uma unidade própria** (disco, LVM, dataset ZFS, export NFS): não mova arquivos, **remonte** a
   unidade no caminho novo (fstab ou `zfs set mountpoint=`) e aponte a variável.
3. **Disco novo de verdade:** aí é cópia, com `rsync`, como abaixo. Para volumes grandes, faça uma primeira passada
   com a instância no ar e só a última (diferencial, rápida) na janela de manutenção.

Cópia (caso 3):

```bash
# 1a passada com a instância no ar (copia o grosso)
sudo rsync -aHAX --info=progress2 <pasta antiga>/ /mnt/nc-arquivos/data/
# janela
docker compose exec -u www-data app php occ maintenance:mode --on
docker compose stop app cron
# passada final, só o que mudou (rápida)
sudo rsync -aHAX --delete --info=progress2 <pasta antiga>/ /mnt/nc-arquivos/data/
# confira: mesmo tamanho, .ocdata presente, dono 33
vi .env      # NC_USERDATA_DIR=/mnt/nc-arquivos/data, NC_MOUNTPOINTS=/mnt/nc-arquivos
./setup.sh
docker compose exec -u www-data app php occ maintenance:mode --off
```

Guarde a pasta antiga até validar. Se a instância tinha os arquivos dentro do `NC_HTML_DIR` (padrão
`data/nextcloud/data`), a pasta antiga é essa.

## Fontes

- [Docker Compose: bind create_host_path](https://docs.docker.com/reference/compose-file/services/#volumes)
- [systemd.unit: RequiresMountsFor](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html)
- Fórum Nextcloud: [pasta de dados em NFS e permissões](https://help.nextcloud.com/t/nextcloud-data-folder-invalid-permissions-setup/162496),
  [UID 33 no host](https://help.nextcloud.com/t/nextcloud-docker-permission-error-for-data-directory/87662),
  [.ncdata ausente com NFS desmontado](https://help.nextcloud.com/t/unable-to-backup-aio-the-ncdata-or-ocdata-file-is-missing/248172)
