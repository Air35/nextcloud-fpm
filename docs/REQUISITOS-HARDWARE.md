# Requisitos de hardware por porte de empresa

O Nextcloud não publica uma tabela única de hardware por usuário; o que define o tamanho é o número de **usuários
ativos ao mesmo tempo** e os apps ligados (editor de documentos, previews de fotos, Talk). A tabela abaixo é uma
estimativa de partida para **este** stack (nginx + PHP-FPM + MariaDB + Redis numa VM), montada a partir das recomendações
oficiais e de guias de dimensionamento da comunidade. Valide com as medições de [DESEMPENHO.md](DESEMPENHO.md)
depois de algumas semanas de uso.

**Premissa:** em empresa, 15–20% dos usuários cadastrados ficam ativos ao mesmo tempo (clientes de sincronização
abertos o dia todo contam). Se o seu perfil é diferente (ex.: todo mundo sincroniza muito ao mesmo tempo), suba um
degrau.

## Tabela (VM única, sem editor de documentos)

| Porte | Usuários cadastrados | Simultâneos | vCPU | RAM | Disco do sistema + app + banco | Observações |
| --- | --- | --- | --- | --- | --- | --- |
| Micro | até 10 | até 2 | 2 | 4 GB | 40 GB SSD | Escritório pequeno, cartório pequeno |
| Pequena | 10–50 | até 10 | 4 | 8 GB | 60 GB SSD | `FPM_MAX_CHILDREN` ~40 |
| Média | 50–150 | até 30 | 8 | 16 GB | 80 GB SSD/NVMe | Banco em disco próprio; buffer pool 2–4 GB |
| Grande | 150–500 | até 100 | 12–16 | 32 GB | 120 GB NVMe | Faixa onde o FPM mais compensa; banco em disco dedicado |
| Corporativa | 500+ | 100+ | — | — | — | Fora do escopo de uma VM: banco separado, vários nós de app, storage de objetos. Ver portal de recomendações da Nextcloud |

A VM de referência (12 vCPUs, 24 GB, Xeon X99) atende a faixa "Média" com folga e o começo da "Grande".

**Arquivos dos usuários** (à parte, `NC_USERDATA_DIR`): cota média × usuários, **+30 a 50%** para versões e lixeira
(que o Nextcloud guarda por padrão) e **+5 a 10%** para previews se houver muitas fotos. Exemplo: 50 usuários × 20 GB
= 1 TB → reserve 1,4–1,5 TB.

## Acréscimos por recurso

| Recurso | Acréscimo | Comentário |
| --- | --- | --- |
| OnlyOffice (perfil `onlyoffice`) | +2 vCPU e +4 GB a cada ~20 pessoas editando ao mesmo tempo | O servidor de documentos pede ao menos 2 núcleos e 4 GB por si só; em empresa média, prefira VM própria |
| Collabora (perfil `collabora`) | +1 vCPU e +1 GB a cada ~10 documentos abertos | Um processo por documento aberto |
| Previews de muitas fotos/vídeos | +2 vCPU | Ou Imaginary / Preview Generator fora do horário |
| Talk (chat e chamadas 1:1) | quase nada | Chamadas em grupo pesam nos **clientes** sem HPB |
| Talk com chamadas em grupo | VM separada | [Air35/nextcloud-hpb](https://github.com/Air35/nextcloud-hpb) (tem a própria tabela) |
| Antivírus (ClamAV) | +1 vCPU e +2 GB | O ClamAV carrega as assinaturas inteiras em memória |

## Como cada recurso é usado

- **CPU:** é o que o Nextcloud mais consome. Cada requisição PHP ocupa um núcleo enquanto roda; sincronização com
  muitos arquivos pequenos e geração de previews são os picos. Prefira menos núcleos mais rápidos a muitos lentos.
- **RAM:** ~50–120 MB por worker do PHP-FPM, mais 1 GB para o sistema, ~50 MB para o nginx e 1–4 GB
  para o banco (buffer pool). A conta `RAM = sistema + banco + Redis + workers × memória por worker` é a que define
  `FPM_MAX_CHILDREN`.
- **Disco:** sincronização gera muita leitura/escrita pequena e aleatória: **IOPS importam mais que MB/s**. Banco e
  `NC_HTML_DIR` em SSD/NVMe sempre; arquivos dos usuários podem ir para disco maior e mais lento (HDD em RAID, NAS),
  com perda de desempenho só nas operações de arquivo.
- **Rede:** 1 Gbit/s na LAN atende até a faixa "Média". Arquivos grandes (CAD, vídeo) com muitos usuários pedem
  10 Gbit/s no servidor. O link de internet limita o acesso externo e o Talk.

## Fontes

- [Nextcloud: System requirements](https://docs.nextcloud.com/server/stable/admin_manual/installation/system_requirements.html)
- [Nextcloud: Server tuning](https://docs.nextcloud.com/server/stable/admin_manual/installation/server_tuning.html) (memória por worker PHP)
- [Nextcloud Portal: Deployment recommendations](https://portal.nextcloud.com/article/Scalability/Deployment-recommendations/General-recommendations) (faixas: até 150, até 1.000, até 100 mil usuários)
- [centron: Which server for Nextcloud? Sizing RAM, CPU and storage](https://www.centron.de/tutorials/which-server-for-nextcloud-sizing)
- Fórum: [requisitos para organização pequena](https://help.nextcloud.com/t/nextcloud-system-requirements-for-a-small-organization/132675),
  [10 usuários com arquivos CAD](https://help.nextcloud.com/t/hardware-recommendations-nc-talk-smb-with-10-users/138170)
