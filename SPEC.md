# Política de pacotes do slackdep

## Regras do SlackBuilds.org que o slackdep segue
- O SBo não distribui binários pré-compilados e não aceita scripts que baixem ou empacotem binários prontos (FAQ, item 19).
- O campo `DOWNLOAD` do `.info` aponta para tarball de código-fonte.
- A submissão não inclui código-fonte.
- Recursos que instalam binários pré-compilados de terceiros (apps do Flathub, imagens e binários do Docker) ficam **fora do núcleo** e entram como módulos, com verificação e confirmação do usuário (ver abaixo).
- Instalar dependências a partir dos repositórios do slackpkg (`-binary=on`) continua no núcleo: são pacotes da própria Slackware, não binários de terceiros.

## Núcleo e módulos (decidido em 2026-11-27, ajustado em 2026-12-09)

### Princípio
- **Núcleo:** tudo o que é preciso para gerenciar pacotes SlackBuilds: resolução de dependências pelos arquivos `.dep`, instalar, atualizar, remover, simulação, atualizações seletivas, recompilação de dependentes, verificação de bibliotecas quebradas e exportação/importação com templates do slackpkg. O núcleo é a única parte enviada ao SlackBuilds.org.
- **Módulos:** recursos opcionais, instalados explicitamente com `slackdep module install <nome>`. Um módulo é distribuído separadamente do núcleo. Sem esse comando, o módulo não baixa nada e nenhum código dele roda.

### Comando `slackdep module` (implementado)
- `slackdep module list`: mostra os módulos instalados e os configurados. Não exige root.
- `slackdep module install NOME...`: baixa, verifica, mostra os dados e pede confirmação. Exige root (com `-dry_run=on` só baixa para verificar e não instala).
- `slackdep module remove NOME...`: remove o módulo instalado, com confirmação. Exige root.
- **Configuração:** `/etc/slackdep/modules.conf`, uma linha por módulo: `NOME URL TAG SHA256`. Nenhum módulo vem configurado por padrão.
- **Catálogo oficial:** `modules.catalog`, instalado com o pacote em `/usr/libexec/slackdep/`, tem a linha de cada módulo oficial. Se o módulo não estiver em `modules.conf`, o `module install` mostra a linha do catálogo e pede confirmação. Só depois de a instalação ser confirmada a linha é gravada em `modules.conf`.
- **SHA256:** hash de `module.info` seguido de `module.sh`, nessa ordem (`cat module.info module.sh | sha256sum`). É obrigatório. Se não bater, nada é instalado.
- **Formato do módulo:** `module.info` com `PRGNAM`, `VERSION` e `DESCRIPTION` entre aspas, e `module.sh`. Opcionalmente, `REQUIRES` lista pacotes SlackBuilds que o módulo precisa: se algum não estiver instalado, o `module install` mostra o comando `slackdep install NOME`. Nenhum outro arquivo é copiado.
- **Fixação:** a tag é fixa, nunca um branch. O slackdep mostra o commit e informa se a tag tem assinatura GPG válida.
- **Destino:** `/usr/libexec/slackdep/modules/NOME/`, com registro em `/var/lib/slackdep/modules/NOME`.
- **Comandos de módulo:** um módulo instalado cria o comando `slackdep NOME`, que chama a função `module_NOME_run` definida no `module.sh`. Nenhum código do módulo roda antes disso, e o comando some com `module remove`.

### Flatpak
- **Instalar o próprio Flatpak:** continua sendo responsabilidade do núcleo, pela resolução normal de `.dep` do SlackBuilds.org. Nome e `REQUIRES` precisam ser conferidos no repositório antes de depender disso.
- **Módulo `flatpak` (planejado):** gerencia apps do Flathub pelo comando `flatpak` do sistema (`search`, `info`, `install`, `remove`, `update`, `list`, `apply`). Adiciona o remote `flathub` só quando o usuário pede. Registra as ações em `/var/lib/slackdep/logs/flatpak.log`.
- **`/etc/slackdep/flatpak.list` é mantido:** lista de apps, um por linha, `#` comenta. O módulo `flatpak` vai lê-la no `apply`.
- **Status:** os comandos `flatpak` foram removidos do núcleo na 0.6.0 e voltarão como módulo.

### Docker
- **Status:** o espelho local foi removido do repositório na 0.6.0. O retorno, se houver, será como módulo, com regras próprias a definir em nova seção deste arquivo.

### Versão upstream mais nova
- Em `install`, `reinstall`, `upgrade` e `upgrade-all`, cada pacote que será compilado do SlackBuilds.org e cuja versão upstream é mais nova recebe a pergunta.
- Padrão: manter a versão do SlackBuilds.org (Enter).
- Se o usuário escolher a upstream: o SlackBuild é copiado para o repositório local (`LOCALREPO` ou `$WORKDIR/local`) e levado à versão nova com `bump`, que baixa o fonte e calcula o MD5. O pacote é então compilado a partir da cópia local.
- Com `-dry_run=on`, mostra a diferença sem perguntar nem alterar nada.

### Fontes de pacotes
- **Ponce** e **Alien Bob** são árvores de SlackBuilds, tratadas do mesmo jeito que a do SBo: entram pela configuração e não são módulos. O SlackBuilds.org continua como padrão.
- Ainda não confirmado: se os scripts do Alien Bob (ex.: `flatpak.SlackBuild`) trazem `.info` e `.dep` no formato do SlackBuilds.org. Se não trouxerem, será preciso um adaptador para essa fonte.
- A submissão ao SlackBuilds.org não é afetada: o slackdep consome esses scripts, não os submete.

### Questões em aberto
- URL oficial do repositório de módulos e quem assina as tags.
- Formato dos scripts do Alien Bob (`.info` e `.dep`) e o adaptador necessário.
- Se a distribuição dos módulos precisa de repositório próprio ou de um SlackBuild.
- Regras do espelho Docker, caso ele volte como módulo.
