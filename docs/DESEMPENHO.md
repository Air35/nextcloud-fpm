# Otimização de desempenho

Baseado no manual oficial (*Server tuning*, Nextcloud 35), adaptado a este stack (nginx + `nextcloud:*-fpm`, MariaDB,
Redis, NPM na frente). Ordem: **medir, achar o gargalo, ajustar uma coisa, medir de novo.**

Referência de hardware: [REQUISITOS-HARDWARE.md](REQUISITOS-HARDWARE.md).

## 1. Já vem configurado

| Item | Onde | Por que importa |
| --- | --- | --- |
| Pool do PHP-FPM dinâmico com teto explícito | `config/php-fpm/zz-nextcloud.conf` | O padrão do PHP (5 workers) é causa comum de 502/504 |
| Reciclagem de workers (`pm.max_requests`) | idem | Contém vazamento de memória de extensões |
| Slowlog do FPM no log do `app` | idem | Mostra onde a requisição lenta gasta tempo |
| nginx serve estáticos, gzip, cache `immutable` | `config/nginx/nginx.conf.template` | CSS/JS/ícones não ocupam workers PHP |
| Redis para cache distribuído e **file locking** | compose | Locking no banco é gargalo e gera "file is locked" |
| APCu, cron em container próprio, janela de manutenção | imagem / compose / `occ-config.sh` | Tarefas pesadas fora das requisições e de madrugada |
| OPcache com revalidação a cada 60 s e JIT | `config/php/zz-nextcloud.ini` | Recomendações do manual de tuning |
| MariaDB `READ-COMMITTED` + binlog `ROW` | compose | Recomendação do Nextcloud para MySQL/MariaDB |

## 2. Medir antes de mexer

```bash
docker compose exec -u www-data app php occ setupchecks   # avisos do próprio Nextcloud
docker stats --no-stream                                   # consumo por container
top; iostat -x 5; free -h                                  # CPU, disco (wa/%util), swap

# Memória média por worker do FPM (o comando do manual, dentro do container)
# (a imagem não tem o ps do procps: lê direto do /proc)
docker compose exec app sh -c 'for s in /proc/[0-9]*/status; do grep -q "^Name:.*php-fpm" "$s" 2>/dev/null && grep VmRSS "$s"; done | awk "{s+=\$2;n++} END {if (n) print s/n/1024 \" MB por worker, \" n \" processos\"}"'

# Pool chegando no teto?
docker compose logs app | grep -c 'reached pm.max_children'

# Requisições lentas: a linha "executing too slow" sempre aparece; o stack trace do PHP só
# vem se o container tiver a capability SYS_PTRACE (sem ela, o log mostra "failed to ptrace")
docker compose logs app | grep -A15 'executing too slow'

# Banco: leituras do disco (reads) vs. total (read_requests)
docker compose exec db sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "SHOW GLOBAL STATUS LIKE \"Innodb_buffer_pool_read%\""'
```

## 3. Pool do PHP-FPM

Fórmula do manual:

```
FPM_MAX_CHILDREN = floor(RAM disponível para o PHP / RSS médio por worker)
```

O manual dá 50–100 MB por worker em uso típico (mais com Imagick ou LDAP). Exemplo da VM de referência (24 GB):
4 GB para o banco, 1 GB para Redis e sistema, 2 GB de folga → ~16 GB para o PHP; a 100 MB por worker, até 160.
Comece em 100 e observe `free -h` e o aviso de `max_children` no pico.

| Variável | Padrão | Comentário |
| --- | --- | --- |
| `FPM_MAX_CHILDREN` | `64` | Teto de requisições PHP simultâneas |
| `FPM_START_SERVERS` | `12` | Workers ao subir |
| `FPM_MIN_SPARE` / `FPM_MAX_SPARE` | `8` / `24` | Ociosos prontos. Clientes de sincronização chegam em rajadas: folga evita latência |
| `FPM_MAX_REQUESTS` | `500` | O manual sugere 500–1000 |
| `FPM_SLOWLOG_TIMEOUT` | `10s` | Requisição mais lenta que isso vai para o log com stack trace |

O modo `pm = dynamic` é o recomendado. `static` (sempre `max_children` processos) só em servidor dedicado com carga
previsível; `ondemand` **não** é recomendado para o Nextcloud, porque os clientes consultam a cada 30 s e cada
consulta pagaria a partida a frio.

### Exemplo do manual (2 GB para o PHP)

```
FPM_MAX_CHILDREN=30
FPM_START_SERVERS=8
FPM_MIN_SPARE=4
FPM_MAX_SPARE=16
FPM_MAX_REQUESTS=500
```

## 4. PHP e banco

| Variável | Padrão | Comentário |
| --- | --- | --- |
| `NC_PHP_MEMORY_LIMIT` | `1024M` | Teto por processo, não reserva. Mínimo recomendado 512M. |
| `NC_OPCACHE_MEMORY` | `256` | MB. Suba se o `setupchecks` avisar de OPcache cheio. |
| `NC_OPCACHE_INTERNED` | `32` | MB. Aviso de OPcache mais comum; siga o valor que o aviso pedir. |
| `NC_OPCACHE_JIT` | `1255` | JIT do manual (x86). `disable` se notar instabilidade. |
| `MARIADB_INNODB_BUFFER_POOL` | `1G` | Perto do tamanho do banco, até ~25–40% da RAM. 24 GB → 4G. |

Banco em SSD/NVMe local ([ARMAZENAMENTO.md](ARMAZENAMENTO.md)); em VM, o manual recomenda dispositivo de bloco
dedicado para o banco.

## 5. Ajustes no Nextcloud (occ)

```bash
occ() { docker compose exec -u www-data app php occ "$@"; }
occ config:system:set preview_max_x --value=2048 --type=integer
occ config:system:set preview_max_y --value=2048 --type=integer
occ config:system:set preview_format --value=webp
occ config:system:set loglevel --value=2 --type=integer      # 0 (debug) só para diagnosticar
occ db:add-missing-indices
```

## 6. Alavancas maiores

| Alavanca | Ganho | Custo |
| --- | --- | --- |
| **Imaginary** para previews | Previews fora do PHP, mais rápidos e com menos memória | Um container; incompatível com criptografia no servidor |
| **Client Push** (`notify_push`) | Fim do polling de 30 s dos clientes de desktop | Um container e regra no NPM |
| **HPB do Talk** ([nextcloud-hpb](https://github.com/Air35/nextcloud-hpb)) | Chamadas em grupo sem pesar no servidor | Outra VM, de preferência |
| **Disco NVMe** para banco e `NC_HTML_DIR` | IOPS de sincronização | Hardware |

## 7. Proxmox e host

CPU da VM como `host` (AES-NI: `grep -m1 -o aes /proc/cpuinfo`), sem balloon agressivo, disco com `iothread` e
`discard`, HTTP/2 e HSTS no NPM.

## 8. Sinais e o que fazer

| Sinal | Provável causa | Ajuste |
| --- | --- | --- |
| 502/504 no pico, `reached pm.max_children` no log | Pool pequeno | `FPM_MAX_CHILDREN` (se houver RAM) |
| Swap crescendo | Pool grande demais para a RAM | Baixe `FPM_MAX_CHILDREN`, meça o RSS |
| Primeira requisição lenta após ocioso | Poucos workers ociosos | `FPM_MIN_SPARE` maior |
| Memória do `app` crescendo sem parar | Vazamento em extensão | `FPM_MAX_REQUESTS` menor (ex.: 300) |
| Slowlog aponta para consultas | Banco | Buffer pool, `mariadb-check --analyze`, disco |
| Load alto com CPU ociosa | Disco | Mover banco/arquivos para disco melhor |

## Fontes

- [Nextcloud: Server tuning](https://docs.nextcloud.com/server/stable/admin_manual/installation/server_tuning.html)
- [Nextcloud: NGINX configuration](https://docs.nextcloud.com/server/stable/admin_manual/installation/nginx.html)
- [PHP: FPM configuration](https://www.php.net/manual/en/install.fpm.configuration.php)
- [MariaDB: Optimization and Tuning](https://mariadb.com/docs/server/ha-and-performance/optimization-and-tuning)
