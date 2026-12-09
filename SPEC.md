# Espelho local do Docker para o slackdep

## Objetivo
Manter um repositório local, no formato de repositório Slackware, com a release estável mais nova do Docker Engine, empacotada em `.txz`, para o slackdep consumir do mesmo modo que consome um repositório Slackware.

## Fonte
- Índice: `https://download.docker.com/linux/static/stable/x86_64/` (índice de diretório gerado pelo servidor).
- Arquivo: `docker-<versão>.tgz`, com `docker-<versão>.tgz.sha256` ao lado.
- Escopo desta versão: apenas o engine (`docker-<versão>.tgz`). As variantes `docker-cli_*`, `docker-engine_*` e `docker-rootless-extras-*` ficam fora até decisão explícita.

## Política de versão
- Sempre a release estável mais nova, ordenada por versão (`sort -V`).
- Versões de pré-release e variantes com sufixo são ignoradas.
- Ao sincronizar, a versão anterior é mantida como rollback. As demais são removidas.

## Layout local
```
/home/ahlr/Slackware/docker/            (MIRROR_ROOT)
# Pasta-irmã do espelho do Slackware, em /home/ahlr/Slackware/, cada conjunto de pacotes em sua própria pasta.
  29.10.1/
    docker-29.10.1-x86_64-1.txz         pacote Slackware gerado
    docker-29.10.1.tgz                  fonte oficial, para auditoria
    docker-29.10.1.tgz.sha256           checksum oficial
  PACKAGES.TXT                          índice no formato Slackware
  CHECKSUMS.md5                         md5 de cada .txz
  CHECKSUMS.md5.asc                     assinatura (se GPG_KEY estiver definida)
  current -> 29.10.1/                   release promovida
  MANIFEST                              origem e data de cada download
```

## Fluxo do sincronizador
1. Ler o índice oficial e identificar a versão mais nova.
2. Se ela já estiver em `current`, encerrar sem alterações.
3. Baixar o `.tgz` e o `.sha256` para um diretório temporário.
4. Verificar o SHA256. Se não bater, abortar e descartar o download.
5. Extrair o `.tgz` em um rootfs temporário e colocar os binários em `usr/bin/`.
6. Criar `install/slack-desc` e gerar o `.txz` como `tar` com dono `root:root` (`--owner=0 --group=0`) comprimido com `xz`. Assim o script não precisa de root nem de `makepkg`.
7. Gerar `PACKAGES.TXT` e `CHECKSUMS.md5`, assinar se houver chave, e registrar o `MANIFEST`.
8. Promover `current` de forma atômica, depois de todas as etapas anteriores terem passado.
9. Remover versões além da anterior.

## Instalação e doinst
- Após `installpkg` ou `upgradepkg`, o slackdep extrai `install/doinst.sh` do pacote e o executa na raiz (`cd / && tar -xJOf <pacote> ./install/doinst.sh | sh`). Motivo: no teste de 2026-11-24, o `installpkg` instalou o pacote, mas o bloco do `rc.local` não foi adicionado. A causa não foi confirmada; o passo explícito garante o resultado. O `doinst.sh` é idempotente, então executá-lo de novo não duplica os blocos.

## Pendências
- **Remoção do bloco no rc.local.** Ao remover o pacote, o slackdep deve apagar o trecho entre `# BEGIN rc.docker` e `# END rc.docker` em `/etc/rc.d/rc.local` e `/etc/rc.d/rc.local_shutdown`. Comando de referência: `sed -i '/^# BEGIN rc.docker/,/^# END rc.docker/d' /etc/rc.d/rc.local /etc/rc.d/rc.local_shutdown`. Parar o serviço com `rc.docker stop` antes de remover.
- **Componentes embutidos.** O `.tgz` oficial já traz `runc`, `containerd`, `containerd-shim-runc-v2`, `ctr`, `docker-init` (equivalente ao tini) e `docker-proxy`, além de `dockerd` e `docker`. Por isso o pacote é monolítico: não se deve instalar containerd ou runc separadamente, porque os mesmos caminhos seriam sobrescritos. Se algum dia for preciso separar, a decisão muda.
- **Serviço `rc.docker`.** O pacote não traz script de inicialização. Ele será um `doinst.sh` ou um arquivo incluído, a definir.
- **Chave GPG.** Sem chave definida, o `CHECKSUMS.md5` fica sem assinatura, e o slackdep precisa decidir se aceita o repositório assim.
- **Teste de promoção.** Ainda não definido o teste que a nova versão precisa passar (por exemplo, subir o `dockerd` e rodar um contêiner de teste) antes da promoção.
- **Teste real.** O sincronizador ainda não foi executado contra o servidor oficial. A primeira execução deve ser feita em um diretório de teste.

## Núcleo e módulos (decidido em 2026-11-27)

### Princípio
- **Núcleo:** tudo o que é preciso para gerenciar pacotes SlackBuilds: resolução de dependências pelos arquivos `.dep`, instalar, atualizar, remover, simulação, atualizações seletivas, recompilação de dependentes, verificação de bibliotecas quebradas e exportação/importação com templates do slackpkg. O núcleo é a única parte enviada ao SlackBuilds.org.
- **Módulos:** recursos opcionais, instalados explicitamente com `slackdep module install <nome>`. Um módulo é distribuído separadamente do núcleo. Sem esse comando, o módulo não baixa nada e nenhum código dele roda.

### Fontes de pacotes
- **Ponce** e **Alien Bob** são árvores de SlackBuilds, tratadas do mesmo jeito que a do SBo: entram pela configuração e não são módulos. O SlackBuilds.org continua como padrão.
- Ainda não confirmado: se os scripts do Alien Bob (ex.: `flatpak.SlackBuild`) trazem `.info` e `.dep` no formato do SlackBuilds.org. Se não trouxerem, será preciso um adaptador para essa fonte.
- A submissão ao SlackBuilds.org não é afetada: o slackdep consome esses scripts, não os submete.

### Flatpak
- **Instalar o próprio Flatpak:** feito pelo núcleo, pelo SlackBuilds.org, pela resolução normal de `.dep`. Não por `curl`. Nome do pacote e lista `REQUIRES` precisam ser conferidos no repositório do SlackBuilds.org antes de depender disso.
- **Gerenciar os pacotes Flatpak:** módulo `slackdep module install flatpak` (planejado). Lista, instala, atualiza e remove apps chamando o comando `flatpak` do sistema. Adiciona o remote Flathub só quando o usuário pede.
- **Status:** plano por enquanto. Os comandos `flatpak` da 0.5.0 continuam no núcleo até a refatoração ser feita.

### Docker
- O módulo segue as regras desta própria seção (espelho local, binários oficiais do `download.docker.com`, `CHECKSUMS.md5` assinado quando houver chave, nunca fazer downgrade, contrato de instalar, atualizar e remover descrito acima).
- O código do módulo Docker vem do GitHub. Os binários continuam vindo de `download.docker.com`.

### Distribuição dos módulos
- Antes de instalar ou atualizar um módulo, o slackdep deve:
  - fixar o módulo em uma tag ou commit, nunca em um branch móvel;
  - verificar a assinatura da tag ou commit, ou um checksum publicado, quando a fonte fornecer;
  - mostrar ao usuário nome, fonte e versão do módulo, e pedir confirmação antes de instalar.

### Por que módulos
- As diretrizes do SlackBuilds.org não proíbem explicitamente binários pré-compilados nem passos de download. Exigem que o campo `DOWNLOAD` aponte para tarballs de código-fonte e rejeitam submissões que incluam código-fonte. Manter os recursos com binários fora do núcleo é uma precaução, não uma regra confirmada.

### Questões em aberto
- Qual método de assinatura ou checksum cada fonte fornece (tags, commits assinados ou arquivos de checksum).
- Se os mantenedores aceitam o gerenciamento de Flatpak no núcleo. Decidir após o retorno da primeira submissão.
- Formato dos scripts do Alien Bob (`.info` e `.dep`) e o adaptador necessário.
- Se a distribuição dos módulos precisa de repositório próprio ou de um SlackBuild.
