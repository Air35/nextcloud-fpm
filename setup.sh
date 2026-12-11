#!/usr/bin/env bash
# =============================================================================
#  setup.sh - prepara e sobe a instância do Nextcloud NA PASTA DO PROJETO
# =============================================================================
#
#  Não instala nada no sistema (/etc, /opt, /usr, systemd): tudo fica aqui ou nas pastas NC_*_DIR do .env.
#
#  1a execução: cria o .env e para, para você revisar domínio e opções.
#    - Instalação nova: senhas aleatórias.
#    - Migração do nextcloud-apache (--importar-apache PASTA): copia o .env de lá,
#      troca a imagem para a variante -fpm DA MESMA VERSÃO e aponta as pastas de dados
#      para as do projeto apache (caminhos absolutos). Ver docs/MIGRACAO-APACHE.md.
#  Depois: valida o .env, confere a versão e as pastas, e roda docker compose up -d.
#
#  Pode ser rodado de novo a qualquer momento (ex.: depois de um git pull): acrescenta ao
#  .env as variáveis novas do .env.example sem alterar as existentes (cópia em .env.bak.*).
#
#  Proteções:
#    - Recusa subir um Nextcloud mais de UM major acima do instalado, ou abaixo dele.
#    - Recusa subir se containers com os mesmos nomes pertencem a outro projeto (ex.: o
#      nextcloud-apache ainda criado): dois stacks gravariam nos mesmos dados.
#    - Senhas de banco nunca são regeneradas numa instância que já tem dados.
#    - Pastas absolutas precisam existir; NC_MOUNTPOINTS precisam estar montados; a pasta
#      de arquivos de uma instância existente precisa ter o .ocdata.
#
#  Uso:
#    ./setup.sh               prepara e sobe
#    ./setup.sh --nao-subir   só prepara e valida (não roda o up)
#    ./setup.sh --importar-apache /opt/nextcloud   migra do projeto nextcloud-apache
#    ./setup.sh -h            ajuda
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
umask 077

SUBIR=1
IMPORTAR=""
CARIMBO="$(date +%Y%m%d-%H%M%S)"
EXEMPLO_DOMINIO="drive.seudominio.com.br"

# Senhas geradas numa instalação nova
SENHAS=(NC_ADMIN_PASS MARIADB_PASSWORD MARIADB_ROOT_PASSWORD REDIS_PASSWORD ONLYOFFICE_JWT_SECRET CODE_ADMIN_PASS)

# =============================================================================
#  Funções
# =============================================================================
die()   { echo "ERRO: $*" >&2; exit 1; }
aviso() { echo "AVISO: $*" >&2; }
uso()   { sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

# Senha alfanumérica (sem caracteres que o compose interpretaria no .env, como $)
rand() { local s; s=$(LC_ALL=C tr -dc 'A-Za-z0-9' < <(head -c 4096 /dev/urandom)); echo "${s:0:$1}"; }

# Lê CHAVE do .env (última ocorrência, sem aspas). Vazio se não existir.
envget() {
  local arq="${2:-.env}"
  [[ -f "$arq" ]] || return 0
  sed -n "s/^$1=//p" "$arq" | tail -1 | sed -E 's/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/'
}

# Grava CHAVE=valor no .env (substitui a linha existente ou acrescenta no fim).
envset() {
  local k="$1" v="$2" tmp
  if grep -qE "^${k}=" .env; then
    tmp="$(mktemp .env.tmp.XXXXXX)"
    K="$k" V="$v" awk 'BEGIN{k=ENVIRON["K"]} index($0, k"=")==1 {print k "=" ENVIRON["V"]; next} {print}' .env > "$tmp"
    cat "$tmp" > .env && rm -f "$tmp"
  else
    printf '%s=%s\n' "$k" "$v" >> .env
  fi
}

# Caminho de uma variável de pasta do .env, absoluto (relativo = relativo à pasta do projeto,
# como no compose). Uso: caminho VAR padrão
caminho() {
  local d; d="$(envget "$1")"; d="${d:-$2}"
  [[ "$d" == /* ]] || d="$PWD/${d#./}"
  printf '%s' "${d%/}"
}
dir_html()     { caminho NC_HTML_DIR ./data/nextcloud; }
dir_userdata() { caminho NC_USERDATA_DIR ./data/nextcloud/data; }

# Garante que a pasta existe. Relativa (dentro do projeto): cria. Absoluta: só cria a
# subpasta se a base existir; a base em si (unidade montada) tem de existir.
garantir_pasta() {
  local var="$1" dir="$2" original
  original="$(envget "$var")"
  if [[ -z "$original" || "$original" != /* ]]; then
    mkdir -p "$dir"
  elif [[ ! -d "$dir" ]]; then
    [[ -d "$(dirname "$dir")" ]] || die "$var: $(dirname "$dir") não existe. A unidade está montada?"
    mkdir -p "$dir"
  fi
}

# Versão instalada (ex.: 30.0.4), lida do version.php da instância. Vazio se não há instância.
versao_instalada() {
  local f; f="$(dir_html)/version.php"
  [[ -e "$f" ]] || return 0
  [[ -r "$f" ]] || die "existe $f mas não consigo lê-lo (permissão). Rode como um usuário que leia a pasta de dados."
  sed -n "s/^\$OC_VersionString = '\([^']*\)'.*/\1/p" "$f"
}

# Major de uma versão ou tag (35.0.3-apache -> 35). Vazio se a tag não começar com número.
major() { if [[ "$1" =~ ^([0-9]+) ]]; then printf '%s' "${BASH_REMATCH[1]}"; fi; }

# Docker Compose 2.24+ (tag !reset do override)
verificar_docker() {
  command -v docker >/dev/null || die "docker não encontrado"
  docker compose version >/dev/null 2>&1 || die "plugin 'docker compose' não encontrado"
  local v ma mi
  v="$(docker compose version --short 2>/dev/null | sed 's/^v//')"
  ma="${v%%.*}"; mi="${v#*.}"; mi="${mi%%.*}"
  if [[ "$ma" =~ ^[0-9]+$ && "$mi" =~ ^[0-9]+$ ]] && (( ma < 2 || (ma == 2 && mi < 24) )); then
    die "Docker Compose $v: este projeto precisa da 2.24 ou mais nova"
  fi
}

# =============================================================================
#  Criação do .env
# =============================================================================

# Instalação nova: senhas aleatórias.
criar_env_novo() {
  local k
  for k in "${SENHAS[@]}"; do envset "$k" "$(rand 32)"; done
  cat <<EOF
Criado .env com senhas geradas (não exibidas; guarde o .env no seu cofre de senhas).

Agora edite o .env:
  NC_DOMAIN          domínio público (o mesmo do NPM)
  COMPOSE_PROFILES   onlyoffice e/ou collabora, se for usar
  WEB_BIND           interface das portas web
  NC_*_DIR           pastas de dados, se forem unidades montadas (docs/ARMAZENAMENTO.md)
e rode ./setup.sh de novo.
EOF
}

# Migração do nextcloud-apache: mesmas variáveis, imagem -fpm da mesma versão, pastas de lá.
importar_apache() {
  local origem="$1" ae k v tag
  origem="$(cd "$origem" 2>/dev/null && pwd)" || die "pasta não encontrada: $1"
  ae="$origem/.env"
  [[ -f "$ae" ]] || die "não achei $ae (passe a pasta do projeto nextcloud-apache)"

  # Tudo que existe com o mesmo nome no .env de lá e no nosso .env.example
  while IFS= read -r k; do
    case "$k" in NC_IMAGE_TAG|NC_HTML_DIR|NC_USERDATA_DIR|NC_DB_DIR|NC_BACKUP_DIR|NC_ONLYOFFICE_DIR|NC_FONTS_DIR) continue ;; esac
    v="$(envget "$k" "$ae")"
    if [[ -n "$v" ]]; then envset "$k" "$v"; fi
  done < <(grep -oE '^[A-Z0-9_]+=' .env.example | tr -d '=')

  # Pastas: as MESMAS do projeto apache, em caminho absoluto (os dados não se movem)
  local -A padrao=([NC_HTML_DIR]=./data/nextcloud [NC_USERDATA_DIR]=./data/nextcloud/data [NC_DB_DIR]=./data/db
                   [NC_BACKUP_DIR]=./data/backups [NC_ONLYOFFICE_DIR]=./data/onlyoffice [NC_FONTS_DIR]=./local/fonts)
  for k in "${!padrao[@]}"; do
    v="$(envget "$k" "$ae")"; v="${v:-${padrao[$k]}}"
    [[ "$v" == /* ]] || v="$origem/${v#./}"
    envset "$k" "${v%/}"
  done

  # Imagem: mesma versão, variante fpm
  tag="$(envget NC_IMAGE_TAG "$ae")"
  [[ "$tag" == *-apache ]] || die "NC_IMAGE_TAG do apache ($tag) não termina em -apache: fixe a versão lá antes"
  envset NC_IMAGE_TAG "${tag%-apache}-fpm"

  # Ponto de partida do pool: o teto de workers que o Apache tinha
  v="$(envget NC_APACHE_MAX_WORKERS "$ae")"
  if [[ -n "$v" ]]; then envset FPM_MAX_CHILDREN "$v"; fi

  cat <<FIM
Criado .env a partir de $ae.
  Imagem ............ $(envget NC_IMAGE_TAG)   (mesma versão, variante fpm)
  Domínio ........... $(envget NC_DOMAIN)
  Perfis ............ $(envget COMPOSE_PROFILES)
  Pastas de dados ... as do projeto apache:
    NC_HTML_DIR      = $(envget NC_HTML_DIR)
    NC_USERDATA_DIR  = $(envget NC_USERDATA_DIR)
    NC_DB_DIR        = $(envget NC_DB_DIR)
    NC_BACKUP_DIR    = $(envget NC_BACKUP_DIR)

Siga docs/MIGRACAO-APACHE.md: pare o stack apache (docker compose down LÁ) antes de
rodar ./setup.sh de novo AQUI.
FIM
}

# =============================================================================
#  Fluxo principal
# =============================================================================
while [[ $# -gt 0 ]]; do
  case "$1" in
    --nao-subir) SUBIR=0; shift ;;
    --importar-apache) IMPORTAR="${2:?informe a pasta do projeto nextcloud-apache}"; shift 2 ;;
    -h|--help)   uso; exit 0 ;;
    *) die "parâmetro desconhecido: $1 (use -h para ajuda)" ;;
  esac
done

[[ -f .env.example ]] || die ".env.example não encontrado"
[[ -f docker-compose.yml ]] || die "docker-compose.yml não encontrado"
verificar_docker

# --- 1. .env -------------------------------------------------------------------
[[ -n "$IMPORTAR" && -f .env ]] && die "já existe .env aqui: --importar-apache só na primeira execução (apague o .env para refazer)"
if [[ ! -f .env ]]; then
  cp .env.example .env
  chmod 600 .env
  if [[ -n "$IMPORTAR" ]]; then
    importar_apache "$IMPORTAR"
    exit 0
  fi
  VERSAO="$(versao_instalada)"
  if [[ -n "$VERSAO" ]]; then
    rm -f .env
    die "há uma instância Nextcloud $VERSAO em $(dir_html) mas nenhum .env.
       Para migrar do nextcloud-apache: ./setup.sh --importar-apache <pasta do projeto apache>.
       Não vou gerar senhas novas para um banco que já existe. Recupere o .env do cofre de senhas."
  else
    criar_env_novo
  fi
  exit 0
fi
chmod 600 .env

# --- 1b. Variáveis novas do .env.example (nunca altera as existentes) ------------
NOVAS=$(awk '
  NR == FNR { if (match($0, /^[A-Za-z_][A-Za-z0-9_]*=/)) tem[substr($0, 1, RLENGTH - 1)] = 1; next }
  /^#/      { buf = buf $0 "\n"; next }
  /^[A-Za-z_][A-Za-z0-9_]*=/ {
    k = $0; sub(/=.*/, "", k)
    if (!(k in tem)) printf "%s%s\n", buf, $0
    buf = ""; next
  }
  { buf = "" }
' .env .env.example)
if [[ -n "$NOVAS" ]]; then
  cp -p .env ".env.bak.$CARIMBO"
  printf '\n# --- Acrescentado pelo setup.sh em %s (do .env.example) ---\n%s\n' "$(date '+%F %T')" "$NOVAS" >> .env
  echo "Variáveis novas acrescentadas ao .env: $(printf '%s\n' "$NOVAS" | grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' | tr -d '=' | tr '\n' ' ')"
  echo "(cópia do .env anterior em .env.bak.$CARIMBO)"
fi

# --- 2. Validação do .env --------------------------------------------------------
VERSAO="$(versao_instalada)"
[[ -z "$(envget REDIS_PASSWORD)" ]] && { envset REDIS_PASSWORD "$(rand 32)"; echo "REDIS_PASSWORD gerada."; }

PERFIS=",$(envget COMPOSE_PROFILES | tr -d ' '),"
OBRIGATORIAS=(NC_DOMAIN NC_IMAGE_TAG NC_ADMIN_PASS MARIADB_PASSWORD MARIADB_ROOT_PASSWORD)
[[ "$PERFIS" == *",onlyoffice,"* ]] && OBRIGATORIAS+=(ONLYOFFICE_JWT_SECRET)
[[ "$PERFIS" == *",collabora,"*  ]] && OBRIGATORIAS+=(CODE_DOMAIN CODE_ADMIN_PASS)

for k in "${OBRIGATORIAS[@]}"; do
  [[ -n "$(envget "$k")" ]] && continue
  if [[ -z "$VERSAO" && " ${SENHAS[*]} " == *" $k "* ]]; then
    envset "$k" "$(rand 32)"; echo "$k gerada (instalação nova)."
  else
    die "$k está vazio no .env"
  fi
done
[[ "$(envget NC_DOMAIN)" == "$EXEMPLO_DOMINIO" ]] && die "NC_DOMAIN ainda é o valor de exemplo: edite o .env"
[[ "$PERFIS" == *",collabora,"* && "$(envget CODE_DOMAIN)" == "code.seudominio.com.br" ]] \
  && die "CODE_DOMAIN ainda é o valor de exemplo: edite o .env (ou tire collabora de COMPOSE_PROFILES)"

# --- 3. Versão do Nextcloud --------------------------------------------------------
TAG="$(envget NC_IMAGE_TAG)"
ALVO="$(major "$TAG")"
[[ -n "$ALVO" ]] || die "NC_IMAGE_TAG=$TAG: use uma tag com versão (ex.: 35.0.3-fpm), não latest/stable"
[[ "$TAG" == *fpm* ]] || die "NC_IMAGE_TAG=$TAG não é variante fpm: este compose precisa da imagem -fpm (o nginx fala com a porta 9000)"
if [[ -n "$VERSAO" ]]; then
  ATUAL="$(major "$VERSAO")"
  (( ALVO < ATUAL )) && die "NC_IMAGE_TAG=$TAG é MAIS ANTIGO que o instalado ($VERSAO). Downgrade não é suportado."
  (( ALVO > ATUAL + 1 )) && die "NC_IMAGE_TAG=$TAG pula versões: instalado $VERSAO. Suba um major por vez
       (próximo: $((ATUAL + 1))). Ver docs/ATUALIZACAO.md."
  (( ALVO == ATUAL + 1 )) && aviso "atualização de major: $VERSAO -> $TAG. Fez o dump do banco antes? (scripts/dump-db.sh)"
fi

# --- 4. Layout antigo ainda rodando? -------------------------------------------
PROJETO="$(envget COMPOSE_PROJECT_NAME)"; PROJETO="${PROJETO:-nextcloud}"
OUTROS="$(docker ps --filter "label=com.docker.compose.project.working_dir=$PWD" \
          --format '{{.Label "com.docker.compose.project"}}' | sort -u | grep -vx "$PROJETO" || true)"
[[ -n "$OUTROS" ]] && die "há containers de outro projeto compose rodando nesta pasta ($OUTROS).
       Pare o stack antigo antes: dois stacks gravariam nos mesmos dados."
# Containers com os nossos nomes criados por OUTRA pasta (ex.: o nextcloud-apache)
for svc in app cron db cache; do
  DONO="$(docker ps -a --filter "name=^${PROJETO}-${svc}\$" --format '{{.Label "com.docker.compose.project.working_dir"}}' | head -1)"
  if [[ -n "$DONO" && "$DONO" != "$PWD" ]]; then
    die "o container ${PROJETO}-${svc} pertence ao projeto em $DONO.
       Rode 'docker compose down' LÁ antes (docs/MIGRACAO-APACHE.md), ou mude COMPOSE_PROJECT_NAME aqui."
  fi
done

# --- 5. Armazenamento --------------------------------------------------------------
# 5a. Pontos de montagem obrigatórios
for mp in $(envget NC_MOUNTPOINTS); do
  mountpoint -q "$mp" || die "NC_MOUNTPOINTS: $mp não está montado. Monte a unidade antes de subir."
done

# 5b. Pastas (create_host_path: false no compose exige que existam)
garantir_pasta NC_HTML_DIR     "$(dir_html)"
garantir_pasta NC_USERDATA_DIR "$(dir_userdata)"
garantir_pasta NC_DB_DIR       "$(caminho NC_DB_DIR ./data/db)"
garantir_pasta NC_BACKUP_DIR   "$(caminho NC_BACKUP_DIR ./data/backups)/db"
garantir_pasta NC_FONTS_DIR    "$(caminho NC_FONTS_DIR ./local/fonts)"
if [[ "$PERFIS" == *",onlyoffice,"* ]]; then
  garantir_pasta NC_ONLYOFFICE_DIR "$(caminho NC_ONLYOFFICE_DIR ./data/onlyoffice)/document_data"
  garantir_pasta NC_ONLYOFFICE_DIR "$(caminho NC_ONLYOFFICE_DIR ./data/onlyoffice)/document_log"
fi
mkdir -p local

# 5c. Pasta em /mnt, /media ou /srv no sistema de arquivos da raiz: provável unidade não montada
if [[ -z "$(envget NC_MOUNTPOINTS)" ]]; then
  for var in NC_USERDATA_DIR NC_DB_DIR NC_BACKUP_DIR; do
    v="$(envget "$var")"
    # Só caminhos típicos de unidade montada; pastas comuns no disco do sistema são legítimas
    [[ "$v" =~ ^/(mnt|media|srv)/ && -d "$v" ]] || continue
    [[ "$(df -P "$v" | awk 'NR==2{print $6}')" == "/" ]] \
      && aviso "$var=$v está no sistema de arquivos da raiz (/). Se devia ser uma unidade montada, declare-a em NC_MOUNTPOINTS."
  done
fi

# 5d. Instância existente: a pasta de arquivos tem de ser a mesma (marcador .ocdata)
if [[ -n "$VERSAO" ]]; then
  UD="$(dir_userdata)"
  if [[ -r "$UD" && -x "$UD" ]]; then
    [[ -e "$UD/.ocdata" || -e "$UD/.ncdata" ]] || die "NC_USERDATA_DIR=$UD não tem .ocdata/.ncdata: não é a pasta de dados desta instância
       (unidade não montada, ou caminho errado). O Nextcloud trataria os arquivos como perdidos."
  else
    aviso "sem permissão para conferir $UD/.ocdata (pasta do www-data). Rode como root para checar, ou confira à mão."
  fi
fi

# Override do NPM: a rede externa precisa existir
if [[ -f docker-compose.override.yml ]]; then
  REDE="$(envget PROXY_NETWORK)"; REDE="${REDE:-proxy_network}"
  docker network inspect "$REDE" >/dev/null 2>&1 \
    || die "a rede '$REDE' do override não existe (docker network create $REDE, ou ajuste PROXY_NETWORK)"
fi

# --- 6. Valida e sobe ------------------------------------------------------------
docker compose config -q || die "docker compose config falhou: corrija o .env/override antes de subir"
echo "docker compose config: OK"

if [[ $SUBIR -eq 0 ]]; then
  echo "Preparado (--nao-subir). Para subir: docker compose up -d"
  exit 0
fi

docker compose up -d --remove-orphans
docker compose ps

cat <<EOF

Instância no ar (perfis: $(envget COMPOSE_PROFILES | sed 's/^$/nenhum/')).
EOF
if [[ -z "$VERSAO" ]]; then
  cat <<EOF
Instalação nova: aguarde a instalação terminar (docker compose logs -f app) e rode
  scripts/occ-config.sh       ajustes de sistema (pt_BR, cron, índices, apps de local/apps.txt)
Depois: docs/PROXY-NPM.md e docs/BACKUP-RESTAURACAO.md.
EOF
fi
