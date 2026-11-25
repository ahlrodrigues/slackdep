# slackdep

Gerenciador de dependências para **SlackBuilds** no Slackware, no espírito do
`slackpkg` e do `slackpkg+`.

Ele lê as árvores do [SlackBuilds.org](https://slackbuilds.org), resolve o
`REQUIRES` dos arquivos `.info`, compila tudo na ordem certa, instala e
remove. Também registra o que entrou só como dependência, para poder limpar
órfãos depois.

Recursos principais:

- escolhe a árvore do SBo pela **versão do Slackware** (`/etc/slackware-version`),
  sem perguntar, e deixa **escolher quais pacotes atualizar** antes de
  confirmar;
- não oferece **downgrade** de apps que se atualizam sozinhos (como o Obsidian),
  com o comando `self-updating` para gerenciar isso;
- segue as **configurações do slackpkg** (mirror, blacklist, `WGETFLAGS`,
  `CHECKMD5`, `CHECKGPG`, templates);
- aceita um **repositório local** de SlackBuilds, com prioridade sobre o SBo;
- lê os **arquivos `.dep`** de pacotes binários (`depcheck`, `depfix`);
- compara com a **versão upstream** e atualiza SlackBuilds locais (`bump`);
- **simula** qualquer operação sem root (`--dry-run`), **retoma** planos
  interrompidos (`resume`) e **desfaz** a última transação (`undo`);
- aponta **bibliotecas ausentes** depois de atualizações do sistema
  (`check-libs`) e oferece recompilar quem depende do que mudou.

O histórico de mudanças está em [CHANGELOG.md](CHANGELOG.md).

Funciona **pelos próprios comandos do slackpkg**, como o slackpkg+ faz com
repositórios de terceiros. No exemplo abaixo, o pacote é o
[QGIS](https://qgis.org), um programa livre de geoprocessamento (mapas e dados
geográficos). Ele foi escolhido por ter uma das maiores cadeias de
dependências do SBo: 28 pacotes antes dele, entre compilações e binários.

```
# slackpkg install qgis

slackdep: SlackBuilds do SBo: qgis

Plano (árvore current):
  [compilar  ] cmake-opt-3.31.12  (dependência)
  [compilar  ] proj-9.9.0  (dependência)
  [binario   ] xerces-c  (repositório alienbob, via slackpkg)  (dependência)
  ...
  [compilar  ] qgis-3.44.15
Prosseguir com 29 ação(ões)? (S/n)
```

---

## Sumário

- [Por que existe](#por-que-existe)
- [Instalação](#instalação)
- [Primeiros passos](#primeiros-passos)
- [Uso pelo slackpkg](#uso-pelo-slackpkg)
- [Templates do slackpkg](#templates-do-slackpkg)
- [Configurações do slackpkg](#configurações-do-slackpkg)
- [Comando slackdep](#comando-slackdep)
- [Árvores: -current e 15.0](#árvores--current-e-150)
- [Assinatura GPG da árvore](#assinatura-gpg-da-árvore)
- [Como a resolução funciona](#como-a-resolução-funciona)
- [Escolher o que atualizar](#escolher-o-que-atualizar)
- [Opções de compilação por pacote](#opções-de-compilação-por-pacote)
- [Retomar um plano interrompido](#retomar-um-plano-interrompido)
- [Remoção e órfãos](#remoção-e-órfãos)
- [Histórico e undo](#histórico-e-undo)
- [Limpeza do cache](#limpeza-do-cache)
- [Versão upstream e bump](#versão-upstream-e-bump)
- [Arquivos .dep](#arquivos-dep)
- [Bibliotecas ausentes (check-libs)](#bibliotecas-ausentes-check-libs)
- [Apps flatpak (Flathub)](#apps-flatpak-flathub)
- [Versão do próprio slackdep](#versão-do-próprio-slackdep)
- [Arquivos](#arquivos)
- [Estrutura do código](#estrutura-do-código)
- [Limitações conhecidas](#limitações-conhecidas)
- [Licença](#licença)

---

## Por que existe

| Ferramenta  | Repositórios binários | Conhece o SBo | Resolve dependências |
|-------------|:---------------------:|:-------------:|:--------------------:|
| slackpkg    | oficial               | —             | —                    |
| slackpkg+   | oficial + terceiros   | só lista e baixa o script | —        |
| **slackdep**| usa os do slackpkg    | sim           | **sim**              |

O `slackpkg+` já indexa o SBo (variável `SBO[]`), mas bloqueia a instalação e
nunca lê o `REQUIRES`. O `slackdep` cobre exatamente essa lacuna e **convive**
com o slackpkg/slackpkg+: lê a mesma `pkglist` e, quando uma dependência existe
pronta em algum repositório configurado (oficial, alienbob, um diretório local),
instala o binário pelo `slackpkg` em vez de compilar.

O projeto tem duas partes:

- **plugin do slackpkg** (`/usr/libexec/slackpkg/functions.d/00slackdep.sh`):
  faz `slackpkg install/remove/upgrade/search/...` atenderem também o SBo;
- **comando `slackdep`**: faz o trabalho de fato e oferece o que o slackpkg
  não tem (`deps`, `rdeps`, `orphans`, `trees`, `mark`, `depcheck`,
  `check-libs`, `check-upstream`, `bump`, `resume`, `history`, `undo`,
  `config`). O slackpkg valida o
  comando antes de carregar os plugins, então nenhum plugin consegue criar
  comandos novos; o slackpkg+ tem a mesma limitação.

---

## Instalação

### Como pacote (recomendado)

```bash
git clone ssh://git@gitcafe.dev.br:2222/ahlrodrigues/slackdep.git
cd slackdep
sudo sh slackdep.SlackBuild             # gera /tmp/slackdep-<versão>-noarch-1_ahlr.txz
sudo installpkg /tmp/slackdep-*-noarch-1_ahlr.txz
```

Para atualizar uma versão já instalada:

```bash
git pull
sudo sh slackdep.SlackBuild
sudo upgradepkg /tmp/slackdep-*-noarch-1_ahlr.txz
```

Os arquivos de configuração (`slackdep.conf`, `aliases`, `upstream` e
`buildopts`) entram como `.new` e são tratados pelo `doinst.sh` (o mesmo
esquema de `slackpkg new-config`). Se você alterou algum deles em
`/etc/slackdep`, a versão nova fica ao lado como `.new`, para você comparar.

> **Vindo da 0.3.0:** o `slackdep.conf` ganhou `SELF_UPDATING`. Com `TREE=ask`
> (padrão), o slackdep não pergunta mais a árvore: ela vem de
> `/etc/slackware-version`.

> **Vindo da 0.2.0:** o `slackdep.conf` ganhou variáveis (`LOCALREPO`,
> `DEPDIRS`, `REBUILD_RDEPS`, `CHECKGPG`, `SBOGPG`, `SELF_URL`, `CHANGELOG`).
> Sem elas o slackdep usa os padrões, mas vale comparar com o `.conf.new`.

### Direto do repositório (desenvolvimento)

O script detecta quando roda de dentro do diretório do projeto e usa as funções
e a configuração locais:

```bash
sudo ./slackdep update
```

Para testar o plugin sem gerar o pacote, instale só ele e aponte para o
script do projeto:

```bash
sudo install -m755 00slackdep.sh /usr/libexec/slackpkg/functions.d/
sudo env SLACKDEP_BIN=$PWD/slackdep slackpkg install termcolor
```

---

## Primeiros passos

```bash
slackdep config                    # o que foi lido do slackpkg e está em uso
slackdep trees                     # árvores configuradas e situação
sudo slackdep update               # baixa a árvore da versão do Slackware
sudo slackdep update all           # baixa/atualiza todas
slackpkg search rclone             # resultados do slackpkg + do SBo
slackpkg info termcolor            # .info, dependências e README
slackdep deps qgis                 # árvore de dependências + ordem (só consulta)
slackpkg check-updates             # inclui SlackBuilds desatualizados
slackdep --dry-run install qgis    # mostra o plano sem root e sem alterar nada
```

A primeira atualização faz um clone raso (`--depth 1`) da árvore, com cerca de
300 MB em disco. Atualizações seguintes baixam só a diferença.

### Teste rápido

Para conferir o ciclo completo (compilar, instalar, registrar e remover) com
algo pequeno, use o `termcolor`, um módulo Python de poucos KB. A única
dependência dele (`python-hatch-vcs`) já vem no Slackware -current:

```bash
slackdep deps termcolor            # deve mostrar a dependência como [instalado]
sudo slackpkg install termcolor    # compila e instala
slackpkg info termcolor            # Situação: [instalado] (slackdep: explicit)
sudo slackpkg remove termcolor     # remove e limpa o registro
```

O log da compilação fica em `/var/lib/slackdep/logs/termcolor.log`.

---

## Uso pelo slackpkg

Com o pacote instalado, os comandos de sempre passam a enxergar o SBo:

| Comando | Com o slackdep |
|---|---|
| `slackpkg install termcolor` | compila o pacote e todas as dependências, na ordem |
| `slackpkg install current:termcolor` | força a árvore `current` (como o `repo:pacote` do slackpkg+) |
| `slackpkg install 15.0:termcolor` | força a árvore `15.0` |
| `slackpkg install sbo:rclone` | força o SBo mesmo havendo binário em algum repositório |
| `slackpkg reinstall rclone` | recompila um pacote do SBo |
| `slackpkg upgrade rclone` | atualiza um pacote do SBo |
| `slackpkg upgrade-all` | binários primeiro; se algum foi atualizado, confere bibliotecas ausentes (`check-libs`); depois os SlackBuilds desatualizados |
| `slackpkg remove termcolor` | avisa dependentes e oferece remover órfãos |
| `slackpkg search rclone` | resultados do slackpkg + seção "SlackBuilds encontrados" |
| `slackpkg info termcolor` | para pacote só do SBo: `.info`, dependências e README |
| `slackpkg download termcolor` | prepara SlackBuild + fontes em `/tmp/slackdep/termcolor` |
| `slackpkg update` | atualiza também as árvores do SBo já baixadas |
| `slackpkg check-updates` | inclui os SlackBuilds desatualizados (sai com 100), com as entradas do ChangeLog, e avisa de versão nova do slackdep |
| `slackpkg generate-template nome` | inclui os SlackBuilds instalados no template |
| `slackpkg install-template nome` | depois dos binários, instala os SlackBuilds do template |
| `slackpkg remove-template nome` | depois dos binários, remove os SlackBuilds do template |

### Quem atende cada argumento

O plugin decide argumento a argumento. Numa mesma linha pode haver os dois
tipos (`slackpkg install termcolor alsa`): o slackdep atende a parte do SBo e o
slackpkg continua com o resto.

| Comando | Vai para o slackdep quando... |
|---|---|
| `install`, `download`, `info` | é o **nome exato** de um SlackBuild e **não** existe em nenhum repositório binário |
| `upgrade`, `reinstall`, `remove` | é o nome exato de um pacote instalado vindo do SBo (tag `_SBo` ou registrado) |
| qualquer comando | tem prefixo `árvore:` ou `sbo:` |

Todo o resto fica com o slackpkg/slackpkg+ exatamente como antes: padrões
(`slackpkg install alsa`), nomes de repositório, `file:`, `dir:`, URLs.
Quando um nome existe tanto num repositório binário quanto no SBo, vale o
binário, que é a prioridade normal do slackpkg; use `sbo:nome` para inverter.

### Como o plugin se encaixa

- Carrega **antes** do `slackpkgplus.sh` (daí o `00`), para separar os
  SlackBuilds dos argumentos antes que o slackpkg+ os processe.
- O trabalho roda no `/usr/sbin/slackdep`, em **processo separado**: slackpkg
  e slackdep têm funções e variáveis com o mesmo nome (`cleanup`, `WORKDIR`,
  `CONF`) e não podem dividir o mesmo shell. O plugin ainda remove essas
  variáveis do ambiente antes de chamar o slackdep.
- `search`, `update`, `check-updates`, `upgrade-all` e os três comandos
  `*-template` são encerrados pelo próprio slackpkg/slackpkg+. A parte do SBo
  entra no final, por `trap EXIT`.
  O Ctrl+C não dispara essa parte, e recusar a lista de binários no
  `upgrade-all` cancela também a parte do SBo.
- Quando o slackdep instala dependências binárias, ele chama o slackpkg com
  `SLACKDEP_NESTED=1`, e o plugin não interfere nessa chamada.
- `-batch=on` e `-default_answer` do slackpkg são repassados ao slackdep.

Para desativar sem desinstalar, use a convenção do slackpkg para
`functions.d`:

```bash
chmod -x /usr/libexec/slackpkg/functions.d/00slackdep.sh
```

> **clean-system:** pacotes `_SBo` não existem em nenhum repositório binário,
> então o `slackpkg clean-system` os oferece para remoção, como sempre fez.
> Para protegê-los, descomente `[0-9]+_SBo` em `/etc/slackpkg/blacklist`.
> Essa entrada não atrapalha o slackdep: ele só respeita entradas da
> blacklist que casam com o **nome** de um pacote (veja "Configurações do
> slackpkg").

---

## Templates do slackpkg

O `slackpkg generate-template` só grava no template os pacotes que constam
na lista de pacotes do slackpkg; os SlackBuilds ficam de fora. Com o plugin:

| Comando do slackpkg | O que o slackdep acrescenta |
|---|---|
| `slackpkg generate-template nome` | ao final, inclui no mesmo arquivo os SlackBuilds instalados (SBo e repositório local) que não são dependência |
| `slackpkg install-template nome` | depois dos binários, compila e instala os SlackBuilds do template, com as dependências |
| `slackpkg remove-template nome` | depois dos binários, remove os SlackBuilds do template (com os avisos e órfãos do `remove`) |

Os nomes ficam no próprio `/etc/slackpkg/templates/nome.template`, abaixo de
uma linha `# slackdep:`; o slackpkg ignora o que não conhece. `#include` é
seguido. Pacotes registrados como dependência não entram: são resolvidos na
instalação. Os mesmos comandos existem direto no `slackdep`.

---

## Configurações do slackpkg

O slackdep lê as configurações do slackpkg (`/etc/slackpkg`) a cada execução
e segue o mesmo ambiente. `slackdep config` mostra o que foi lido.

| De onde | O que o slackdep usa |
|---|---|
| `mirrors` | mirror ativo; a versão do Slackware que ele aponta não decide mais a árvore (ela vem de `/etc/slackware-version`) |
| `slackpkg.conf` | `WGETFLAGS` (em todos os downloads), `CHECKMD5`, `CHECKGPG`, `BATCH`, `DEFAULT_ANSWER` e `WORKDIR` (lista de pacotes) como padrão, enquanto não definidos no `slackdep.conf` |
| `blacklist` | pacote cujo **nome** casa com uma entrada não é instalado, atualizado nem recompilado; aparece em `check-updates` como "retido" |
| `slackpkgplus.conf` | repositórios (`MIRRORPLUS`) para os binários e para os arquivos `.dep` |
| lista de pacotes (`pkglist`) | binários disponíveis e a **versão do próprio slackdep**, se ele estiver publicado em algum repositório |

Entradas da blacklist por tag, como `[0-9]+_SBo` (usada para o slackpkg não
mexer nos pacotes do SBo), não casam com nome nenhum e não bloqueiam o
slackdep. Para reter um pacote: acrescente o nome dele em
`/etc/slackpkg/blacklist`.

A checagem de versão do slackdep olha primeiro os repositórios do slackpkg
(sem usar a rede): se houver um pacote `slackdep` mais novo, o aviso indica
`slackpkg upgrade slackdep`. Depois, consulta `SELF_URL`.

O `slackpkg.conf` é lido em subshell, sem alterar nada do slackpkg.
`USE_SLACKPKG_CONF=off` no ambiente desliga a leitura e
`SLACKPKG_CONFDIR` aponta para outro diretório.

---

## Comando slackdep

Tudo o que o plugin faz também está disponível direto, além dos comandos que
o slackpkg não tem:

| Comando | O que faz |
|---|---|
| `update [árvore\|all]` | clona/atualiza a árvore e refaz o índice |
| `trees` | lista as árvores, ramo, commit e quantidade de SlackBuilds |
| `search padrão` | procura no nome e na descrição, com a situação de cada um |
| `info pacote` | situação, dependências, `.info` e README |
| `deps pacote` | árvore de dependências e ordem de instalação |
| `rdeps pacote` | quais SlackBuilds dependem diretamente do pacote |
| `install pacote...` | resolve, compila e instala com as dependências |
| `reinstall pacote...` | recompila e reinstala |
| `upgrade pacote...` | atualiza pacotes `_SBo` instalados |
| `upgrade-all` | atualiza os `_SBo` desatualizados; antes da confirmação, você escolhe quais (Enter = todos, `n` = nenhum, números ou nomes) |
| `check-updates` | lista atualizações, inclusive os apps flatpak do sistema (sai com código 100 se houver, como o slackpkg) e avisa de versão nova do próprio slackdep |
| `check-libs [pacote...\|all]` | roda o `ldd` nos pacotes `_SBo` e aponta bibliotecas ausentes |
| `depcheck [pacote...]` | confere as dependências dos pacotes que têm arquivo `.dep` |
| `depfix [pacote...]` | instala as dependências ausentes apontadas pelos `.dep` |
| `resume` | continua um plano interrompido por falha de compilação |
| `generate-template nome` | acrescenta os SlackBuilds instalados ao template do slackpkg |
| `install-template nome` | instala, com dependências, os SlackBuilds de um template |
| `remove-template nome` | remove os SlackBuilds de um template |
| `remove pacote...` | remove, avisa dependentes e oferece remover órfãos |
| `orphans` | dependências instaladas pelo slackdep que ninguém mais usa |
| `download pacote...` | prepara SlackBuild + fontes sem compilar |
| `mark dep\|explicit pacote...` | ajusta o motivo registrado de um pacote |
| `clean-cache [old]` | apaga o cache inteiro; com `old`, só o que não serve mais |
| `history [N\|pacote]` | últimas transações, ou as de um pacote |
| `undo` | desfaz a última transação |
| `check-upstream [pacote...\|all]` | compara instalado, SlackBuild e a versão publicada pelo autor |
| `bump pacote [versão]` | leva um SlackBuild local para a versão nova |
| `self-updating [list\|on\|off\|add pacote...\|remove pacote...]` | gerencia `SELF_UPDATING`: apps que se atualizam sozinhos (`add`/`remove` exigem root) |
| `flatpak search\|info\|install\|remove\|update\|list\|apply` | apps do Flathub no flatpak do sistema (veja [Apps flatpak](#apps-flatpak-flathub)) |
| `version` | versão instalada e se há versão nova publicada |
| `config` | configurações em uso e o que foi lido do slackpkg |

### Opções

Ficam no formato do slackpkg (`-opção=valor`) e podem vir em qualquer posição.

| Opção | Efeito |
|---|---|
| `-tree=NOME` | árvore a usar |
| `-binary=on\|off` | usar binários do slackpkg para dependências |
| `-deep=on\|off` | em `deps`, descer também nas dependências já instaladas |
| `-force=on\|off` | remover mesmo com dependentes instalados |
| `-dry_run=on\|off` (ou `--dry-run`) | só mostra o plano; nada é alterado e não precisa de root |
| `-rebuild_rdeps=ask\|on\|off` | recompilar quem depende do que foi atualizado |
| `-checkmd5=on\|off` | conferir o MD5 dos fontes |
| `-checkgpg=on\|off` | exigir assinatura GPG nas árvores marcadas em `SBOGPG` |
| `-keep_build=on\|off` | manter o diretório de compilação |
| `-jobs=N` | `MAKEFLAGS=-jN` |
| `-batch=on\|off` / `-default_answer=s\|n` | modo não interativo |
| `-color=auto\|on\|off` | cores |

Comandos de consulta (`search`, `info`, `deps`, `rdeps`, `check-updates`,
`check-libs`, `depcheck`, `orphans`, `trees`, `version`) funcionam como
usuário comum depois do primeiro `update`.

### Simulação (`-dry_run=on`)

`install`, `reinstall`, `upgrade`, `upgrade-all`, `remove` e `depfix` aceitam
`-dry_run=on` (ou `--dry-run`): o plano é montado e mostrado normalmente, mas
nada é baixado, compilado, instalado ou removido. Nesse modo não é preciso
ser root nem a trava é usada.

```bash
slackdep --dry-run install qgis
slackdep -dry_run=on upgrade-all
```

---

## Árvores: -current e 15.0

Duas árvores vêm configuradas em `/etc/slackdep/slackdep.conf`:

| Árvore    | Origem                                       | Para quem          |
|-----------|----------------------------------------------|--------------------|
| `current` | github.com/Ponce/slackbuilds, ramo `current` | Slackware -current |
| `15.0`    | github.com/SlackBuildsOrg/slackbuilds, `15.0`| Slackware 15.0     |

A árvore é escolhida pela **versão do Slackware** em `/etc/slackware-version`,
sem perguntar:

- `15.0+` (o `+` indica -current) → `current`;
- `15.0` → `15.0`.

- `TREE=ask` ou `TREE=auto` (padrão): usa a árvore da versão do Slackware.
  Se não houver árvore para essa versão, o slackdep para e pede `-tree=NOME`.
- Pelo slackpkg, `current:pacote` ou `15.0:pacote`; no `slackdep`,
  `-tree=current` ou `-tree=15.0`.
- Variável de ambiente, nos dois casos: `TREE=15.0 slackpkg install pacote`.
- `TREE=current` no `.conf`: fixa uma árvore padrão.

Para acrescentar outra árvore (um fork seu, por exemplo):

```bash
SBOREPO['meu']=https://exemplo.org/meus-slackbuilds.git
SBOBRANCH['meu']=main
```

### Repositório local

`LOCALREPO` aponta para um ou mais diretórios (separados por `:`) com
SlackBuilds próprios, no formato `nome/nome.SlackBuild` (ou
`categoria/nome/nome.SlackBuild`):

```bash
LOCALREPO=/home/usuario/.slackbuilds
```

- Tem **prioridade** sobre a árvore do SBo: um SlackBuild local substitui o de
  mesmo nome da árvore, em qualquer árvore escolhida.
- É lido a cada execução; não depende de `slackdep update`.
- A versão vem do próprio SlackBuild (`VERSION=${VERSION:-x}`), que é o que de
  fato compila. O `.info` é opcional e fornece `REQUIRES`, `DOWNLOAD` e
  `MD5SUM`. SlackBuild que só descobre a versão ao compilar (lendo um `.deb`,
  por exemplo) aparece com versão `?` e nunca é dado como desatualizado.
- Fontes que já estão ao lado do SlackBuild são usados direto; o diretório é
  espelhado com links simbólicos, sem copiar arquivos grandes.
- A tag do SlackBuild local é respeitada (não é forçada para `_SBo`), e o
  pacote instalado é tratado como gerenciado mesmo com outra tag.
- Aparece em `trees`, `search` e `info` marcado como `(local)`, e os nomes
  locais também são atendidos pelos comandos do slackpkg.

---

## Assinatura GPG da árvore

Com `CHECKGPG=on` (padrão: o `CHECKGPG` do `slackpkg.conf`), as árvores
marcadas em `SBOGPG` só são atualizadas se o commit baixado tiver assinatura
GPG válida, de uma chave presente no chaveiro do root. A conferência é feita
antes de a árvore local mudar; se falhar, a árvore fica como estava.

```bash
SBOGPG['15.0']=on      # árvore oficial: commits assinados
```

A árvore do Ponce (`current`) **não é assinada**, por isso não vem marcada.
Na primeira vez, importe a chave indicada na mensagem
(`gpg --recv-keys CHAVE`). Os códigos-fonte continuam conferidos por MD5,
que é o que o `.info` oferece.

---

## Como a resolução funciona

1. O índice (`/var/lib/slackdep/index/<árvore>`) traz, para cada SlackBuild:
   versão, `BUILD`, local, `REQUIRES`, URLs e MD5 (inclusive `_x86_64`) e a
   descrição do `slack-desc`.
2. Uma busca em profundidade gera a ordem de compilação: dependências sempre
   antes de quem depende delas. Dependências circulares são detectadas.
3. Para cada dependência, a decisão é:

   | Situação | Ação |
   |---|---|
   | já instalada (de qualquer origem) | nada; não desce nas dependências dela |
   | existe num repositório do slackpkg e `USE_BINARY=on` | `slackpkg install nome,` |
   | existe na árvore do SBo | compilar |
   | nenhum dos casos | erro: dependência faltando |

   O pacote pedido explicitamente é sempre compilado do SBo.
4. Os binários são instalados primeiro, de uma vez (sintaxe `nome,` do
   slackpkg+ para casar o nome exato). Depois vêm as compilações na ordem. Se
   uma compilação falhar, o processo para e lista o que não foi feito.
5. `%README%` no `REQUIRES` gera um aviso no final do plano: há dependências
   opcionais a conferir com `slackdep info`.

### Aliases de dependências

A árvore do Ponce ainda declara várias dependências com os nomes do SBo 15.0,
que no -current viraram pacotes oficiais com outro nome (`python3-numpy` →
`python-numpy`, `protobuf3` → `protobuf`, `kwindowsystem6` → `kwindowsystem`).
O slackdep troca o nome automaticamente quando o nome real existe (instalado,
num repositório ou na árvore):

- `python3-X` → `python-X` (com `_`/`-` normalizados), sufixo `-opt` removido
- diferença de maiúsculas (`AppStream` → `appstream`, `Sphinx` → `sphinx`)
- sufixo `6` do KF6 e número de versão no fim (`nodejs22` → `nodejs`)
- casos especiais em `/etc/slackdep/aliases` (`nome-no-SBo nome-real`)

No `deps`, a troca aparece como `python-numpy (no SBo: python3-numpy)`.
Na árvore -current de 31/10/2026, isso reduziu as dependências sem resolução
de 27 para 5, que são lacunas reais da árvore.

### Versões

Atualização só é proposta quando a versão da árvore é **maior** que a instalada
(`sort -V`) ou, na mesma versão, quando o `BUILD` do SlackBuild subiu (rebuild
por mudança de soname, comum no -current). Pacotes compilados em versão mais
nova que a árvore aparecem em `check-updates` como "mantidos" e nunca são
rebaixados. No `check-updates`, cada atualização vem com as últimas entradas
do `ChangeLog.txt` da árvore para aquele pacote (`CHANGELOG=off` desliga).
Só pacotes com tag `_SBo` (ou vindos do repositório local) entram
nas atualizações.

Quando vários alvos são atualizados juntos e um é dependência do outro, os
dois são atualizados, na ordem certa.

### Apps que se atualizam sozinhos

Alguns programas (o Obsidian, por exemplo) se atualizam pelo próprio app. A
versão nova fica no diretório do usuário, em
`~/.config/<pacote>/<pacote>-X.Y.Z.asar`, e o pacote instalado continua
antigo. Sem tratamento, o slackdep ofereceria "atualizar" para a versão da
árvore mesmo quando o app já roda uma versão mais nova (um downgrade).

O slackdep procura essa versão nas homes de todos os usuários (`/home/*`) e
na home atual. Se o app já estiver em versão igual ou maior que a da árvore,
a atualização não é oferecida.

`SELF_UPDATING` no `slackdep.conf` controla a detecção:

| Valor | Efeito |
|---|---|
| `on` (padrão) | detecta para todos os pacotes |
| `off` | desliga |
| `"obsidian rclone"` | detecta só para os pacotes da lista |

O comando `self-updating` altera essa lista no arquivo de configuração em uso
(`add` e `remove` exigem root):

```bash
slackdep self-updating list            # configuração atual
sudo slackdep self-updating add obsidian
sudo slackdep self-updating remove obsidian
sudo slackdep self-updating off
```

`add` com `SELF_UPDATING=on` não faz nada, porque a detecção já vale para
todos. Para usar uma lista, rode `off` e depois `add`.

A detecção cobre o padrão `.asar` dos apps Electron. Um app que se atualiza
de outro jeito precisa de `SELF_UPDATING=off` (ou de uma regra nova). Um
`.asar` antigo que sobrou pode esconder uma atualização real do pacote;
apagar o arquivo antigo resolve.

## Escolher o que atualizar

Antes de confirmar, `install`, `reinstall`, `upgrade` e `upgrade-all` listam
os pacotes que seriam **atualizados** e perguntam quais:

```
Pacotes a atualizar:
  1) obsidian
  2) rclone
Quais atualizar? (Enter = todos, n = nenhum, ex.: 1 3)
```

- Enter: todos.
- `n`: nenhum.
- Números (`1 3`) ou nomes (`rclone`): só os escolhidos.

Só as ações **atualizar** podem ser desmarcadas. Dependências novas
(`compilar`, `binário`) e recompilações continuam no plano, porque o pacote
pedido depende delas. Com `-dry_run=on`, a seleção não aparece: a simulação
mostra o plano completo.

### Dependentes de um pacote atualizado

Ao atualizar ou reinstalar um pacote, o slackdep lista os pacotes `_SBo`
instalados que dependem **diretamente** dele e oferece recompilá-los (uma
biblioteca nova pode mudar de soname). Eles entram no plano como
`[recompilar]`, depois da dependência, e o motivo registrado não muda.

`REBUILD_RDEPS=ask` (padrão, resposta padrão **não**), `on` ou `off`; na linha
de comando, `-rebuild_rdeps=`.

---

## Opções de compilação por pacote

`/etc/slackdep/buildopts` guarda as variáveis que cada SlackBuild aceita
(as do README), uma linha por pacote:

```
ffmpeg   X264=yes X265=yes OPUS=yes
qemu     TARGETS="x86_64-softmmu aarch64-softmmu"
```

Elas são exportadas só na compilação daquele pacote (install, upgrade,
reinstall e recompilações de dependentes) e aparecem no plano e no `info`.

---

## Retomar um plano interrompido

Se uma compilação falha ou é interrompida no meio de um plano, o que faltou
fica em `/var/lib/slackdep/resume`. Depois de corrigir o problema:

```bash
slackdep resume
```

O plano é refeito só com o pendente; o que já foi instalado não é compilado
de novo. O arquivo some quando o plano termina.

---

## Remoção e órfãos

O registro `/var/lib/slackdep/registry` guarda, para cada pacote instalado
pelo slackdep, se ele foi pedido (`explicit`) ou entrou como dependência
(`dep`), além da árvore e da data.

- `remove` avisa quando outro pacote instalado ainda depende do que vai sair e
  pede confirmação (padrão: **não**). `-force=on` pula a pergunta.
- Em seguida, calcula os órfãos em cadeia e oferece removê-los junto.
- Pacotes que **não** estão no registro (instalados antes do slackdep, ou à
  mão) contam como explícitos e nunca são removidos como órfãos. Use
  `slackdep mark dep pacote` para mudar isso.

> As dependências de pacotes **binários** só são conhecidas quando existe um
> arquivo `.dep` para eles (veja "Arquivos .dep"). Antes de remover um órfão,
> vale conferir se algum binário de terceiros sem `.dep` precisa dele.

---

## Histórico e `undo`

Cada execução que altera o sistema é uma transação gravada em
`/var/lib/slackdep/history`.

```bash
slackdep history           # últimas 10 transações
slackdep history 30        # últimas 30
slackdep history rclone    # só as que envolvem o rclone
slackdep undo              # desfaz a última
```

O `undo` remove o que a transação instalou, volta atualizações para o pacote
anterior e reinstala o que foi removido, usando os pacotes guardados em
`/var/cache/slackdep/packages`. Onde o pacote anterior não está mais no
cache, aquele item é mostrado como "impossível" e o resto segue. Repetir o
`undo` desfaz a transação anterior. A confirmação tem padrão **não**.

---

## Limpeza do cache

`slackdep clean-cache` apaga tudo (fontes, pacotes gerados, restos de
compilação). `slackdep clean-cache old` apaga só o que não serve mais:

- pacotes gerados que não correspondem a nada instalado, preservando os que
  o `undo` da última transação ainda usaria;
- fontes de pacotes desinstalados e de versões que não são mais as da árvore;
- diretórios de compilação que sobraram.

A lista é mostrada com os tamanhos antes da confirmação; com `--dry-run`,
só a lista.

---

## Versão upstream e `bump`

`slackdep check-upstream` mostra, lado a lado, a versão instalada, a do
SlackBuild e a que o autor do programa já publicou:

```
PACOTE                   INSTALADO        SLACKBUILD       UPSTREAM         ORIGEM
obsidian                 1.9.14           1.13.7           1.15.0           github obsidianmd/obsidian-releases
vscodium                 1.143.17232      1.140.06880      1.143.17232      (local) github VSCodium/vscodium
```

Sem argumentos consulta os SlackBuilds do repositório local e o que estiver
em `/etc/slackdep/upstream`; aceita nomes de pacotes ou `all` (todos os
instalados gerenciados). Sai com código 100 se houver versão mais nova que a
instalada.

A origem de cada pacote vem de `/etc/slackdep/upstream`:

| Tipo | Linha | Como a versão é obtida |
|---|---|---|
| `github` | `pacote github DONO/REPO` | release mais recente (ou a maior tag) |
| `git` | `pacote git URL` | maior tag `vX.Y.Z` |
| `apt` | `pacote apt URL_Packages nome-deb` | maior versão no repositório apt |
| `url` | `pacote url URL 'REGEX'` | maior versão capturada pelo 1º grupo da expressão |
| `none` | `pacote none` | não consulta |

Quem não está no arquivo é detectado sozinho quando o `DOWNLOAD` do `.info`
aponta para o GitHub.

`slackdep bump pacote [versão]` atualiza um SlackBuild **local**: baixa o
fonte novo para o lado do SlackBuild (ou aproveita o que já estiver lá),
troca `VERSION` no SlackBuild (e volta `BUILD` a 1) e ajusta `VERSION`,
`DOWNLOAD` e `MD5SUM` no `.info`. Sem a versão, usa a upstream. Nada é
alterado se o download falhar; `--dry-run` mostra o que seria feito. Depois:
`slackdep upgrade pacote`.

---

## Arquivos .dep

Pacotes binários de terceiros (os do alienBOB, por exemplo) podem vir com um
arquivo `nome-versão-arch-build.dep` listando as dependências, uma por linha
(ou separadas por vírgula; `a|b` indica alternativas). O slackdep procura
esses arquivos em:

- `DEPDIRS` (diretórios separados por `:`);
- repositórios locais do slackpkg+ (`file://` e `dir:/` em `MIRRORPLUS`);
- `/var/lib/slackdep/deps/`, onde o `slackdep update` guarda os `.dep` dos
  pacotes **instalados** que vieram de repositórios http do slackpkg+
  (`FETCH_DEPS=off` desliga).

```bash
slackdep depcheck              # todos os instalados que têm .dep
slackdep depcheck wine         # um pacote, instalado ou não
slackdep depfix wine           # instala o que falta (binário ou SBo)
```

O `depfix` usa a mesma resolução do `install`: binário pelo slackpkg quando
existe, senão compila do SBo. Para pacotes que não vêm do SBo, o `.dep` passa
a valer como `REQUIRES`, então eles também aparecem em `rdeps`, protegem suas
dependências em `orphans` e geram o aviso de dependentes no `remove`.

---

## Bibliotecas ausentes (`check-libs`)

`slackdep check-libs` roda o `ldd` nos executáveis e bibliotecas ELF de cada
pacote `_SBo` (ou dos pacotes informados; `all` = todos os pacotes do sistema)
e lista o que ficou `not found`. Bibliotecas que o próprio pacote traz são
ignoradas. Sai com código 100 se achar algo. O plugin roda essa checagem
depois de um `slackpkg upgrade-all` que tenha atualizado binários.

Recompilar só resolve quando a biblioteca existia ao compilar o pacote. Por
isso cada biblioteca ausente é classificada pelos registros de
`/var/log/packages` e `/var/log/removed_packages`:

| Situação | O que o `check-libs` sugere |
|---|---|
| saiu do sistema depois que o pacote foi instalado (soname novo, dependência removida) | `slackdep reinstall pacote` |
| o pacote foi instalado quando ela já não existia, ou ela nunca esteve no sistema | nada a recompilar: em geral é plugin opcional ou binário pronto empacotado pelo SlackBuild; instale quem fornece a biblioteca se precisar do recurso |
| está instalada, mas fora do caminho do ldconfig | conferir `/etc/ld.so.conf` e rodar `ldconfig` |

Quando recompilar não resolve, o `check-libs` procura quem pode fornecer a
biblioteca e mostra o comando de instalação:

1. **Binário** nas listas de arquivos que o `slackpkg update` baixa
   (`/var/lib/slackpkg/*-filelist.gz`): repositório oficial primeiro, depois
   os do slackpkg+, e `testing` por último → `slackpkg install pacote`.
2. **SBo** pelo nome da biblioteca (`libwebkit2gtk-4.1.so.0` →
   `webkit2gtk-4.1`, `webkit2gtk4.1`, ...) → `slackdep install pacote`. É um
   palpite, porque o SBo não publica lista de arquivos: confira com
   `slackdep info`.

Nada é instalado automaticamente: em geral a biblioteca só serve a um recurso
opcional, e o pacote que a fornece pode ser grande (o `webkit2gtk4.1`, por
exemplo, leva horas para compilar).

Avisos sem solução podem ser silenciados com `CHECKLIBS_IGNORE` no
`slackdep.conf`: itens `pacote`, `biblioteca` ou `pacote:biblioteca`,
separados por espaço e aceitando globs:

```bash
CHECKLIBS_IGNORE="vscodium obs-studio:libluajit-5.1.so.2"
```

---

## Apps flatpak (Flathub)

O slackdep também gerencia apps do Flathub instalados no flatpak do sistema
(`/var/lib/flatpak`), como o Steam. Ele **não resolve dependências desses
apps**: o próprio flatpak instala os runtimes. O comando só repassa as ações
para o `flatpak`, garante o remote `flathub` e registra cada ação em
`/var/lib/slackdep/logs/flatpak.log`. Essas ações não entram no `history`, então
o `undo` continua desfazendo só pacotes Slackware.

| Comando | O que faz |
|---|---|
| `flatpak search termo` | procura no Flathub |
| `flatpak info app` | versão, download e runtime no remote |
| `flatpak install app...` | instala no sistema; adiciona o remote `flathub` se faltar |
| `flatpak remove app...` | remove do sistema |
| `flatpak update [app...]` | atualiza os apps do sistema |
| `flatpak list` | apps instalados no sistema |
| `flatpak apply` | instala os apps de `/etc/slackdep/flatpak.list` que faltam |

`install`, `remove`, `update` e `apply` exigem root, exceto na simulação
(`-dry_run=on`), que só mostra o plano:

```bash
slackdep flatpak install com.valvesoftware.Steam -dry_run=on
sudo slackdep flatpak install com.valvesoftware.Steam
slackdep flatpak update -dry_run=on
```

Para reproduzir a configuração em outra máquina, liste os IDs em
`/etc/slackdep/flatpak.list`, um por linha (`#` comenta):

```
# apps do sistema
com.valvesoftware.Steam
```

e rode `sudo slackdep flatpak apply`.

O `check-updates` lista os apps flatpak com atualização pendente depois dos
SlackBuilds, com a versão instalada e a disponível.

---

## Versão do próprio slackdep

`slackdep version` e `slackdep check-updates` avisam quando existe versão
mais nova publicada. `SELF_URL` diz onde ler:

| `SELF_URL` | Como a versão é lida |
|---|---|
| `https://.../slackdep` | linha `VERSION=` do arquivo bruto (repositório público) |
| `ssh://...`, `git@...`, `....git` | maior tag `vX.Y.Z` (`git ls-remote`) |
| `/caminho/slackdep` | linha `VERSION=` de um arquivo local |

`SELFCHECK=off` desliga. Sem resposta em poucos segundos, a checagem é
ignorada em silêncio no `check-updates`.

---

## Arquivos

| Caminho | Conteúdo |
|---|---|
| `/etc/slackdep/slackdep.conf` | configuração |
| `/etc/slackdep/aliases` | aliases de dependências |
| `/etc/slackdep/upstream` | origem da versão upstream de cada pacote |
| `/etc/slackdep/buildopts` | opções de compilação por pacote |
| `/etc/slackdep/flatpak.list` | apps flatpak que `flatpak apply` instala |
| `/var/lib/slackdep/logs/flatpak.log` | ações feitas com `flatpak install/remove/update/apply` |
| `/var/lib/slackdep/resume` | plano pendente após uma falha |
| `/var/lib/slackdep/history` | histórico de transações |
| `/var/lib/slackdep/trees/<árvore>/` | clone raso da árvore |
| `/var/lib/slackdep/index/<árvore>` | índice (campos separados por `\037`) |
| `/var/lib/slackdep/registry` | `nome\|motivo\|árvore\|data` |
| `/var/lib/slackdep/deps/` | arquivos `.dep` baixados dos repositórios do slackpkg+ |
| `/var/lib/slackdep/logs/<pacote>.log` | log da última compilação |
| `/var/cache/slackdep/sources/<pacote>/` | fontes baixados (reaproveitados se o MD5 confere) |
| `/var/cache/slackdep/packages/` | pacotes gerados (`OUTPUT`) |
| `/tmp/slackdep/` | diretórios de compilação |

Toda variável do `.conf` pode ser sobrescrita pelo ambiente, e
`SLACKDEP_CONF` aponta para outro diretório de configuração. O nome não é
`CONF` porque o slackpkg usa essa variável. Exemplo de teste sem tocar no
sistema, como usuário comum:

```bash
WORKDIR=~/.cache/slackdep CACHEDIR=~/.cache/slackdep/cache ./slackdep update
```

---

## Estrutura do código

| Arquivo | Papel |
|---|---|
| `slackdep` | linha de comando e despacho (`/usr/sbin`) |
| `00slackdep.sh` | plugin do slackpkg (`/usr/libexec/slackpkg/functions.d`) |
| `core-functions.sh` | toda a lógica (`/usr/libexec/slackdep`) |
| `flatpak-functions.sh` | comando `flatpak` e checagem de atualizações flatpak (`/usr/libexec/slackdep`) |
| `index.awk` | gera o índice a partir dos `.info`, `slack-desc` e `BUILD=` |
| `slackdep.conf` | configuração padrão |
| `aliases` | nomes de dependências que diferem entre o SBo e o Slackware |
| `upstream` | origem da versão upstream de cada pacote (`check-upstream`) |
| `buildopts` | opções de compilação por pacote |
| `README.md`, `CHANGELOG.md` | documentação (vão para `/usr/doc/slackdep-<versão>`) |
| `slackdep.SlackBuild`, `slack-desc`, `doinst.sh` | empacotamento |

O `core-functions.sh` é dividido como o do slackpkg: utilitários e config
(incluindo a leitura do `/etc/slackpkg`) → árvores, índice e repositório
local → estado do sistema e arquivos `.dep` → resolução → compilação →
comandos → integração com o slackpkg.

---

## Limitações conhecidas

- Desmarcar uma atualização na escolha não recalcula os dependentes: um
  dependente pode ainda ser listado para recompilação mesmo sem a dependência
  ser atualizada.
- A detecção de apps que se atualizam sozinhos cobre só o padrão `.asar`
  (Electron). Outros casos usam `SELF_UPDATING=off` ou a lista.
- `check-libs` só enxerga o que o `ldd` enxerga: bibliotecas carregadas em
  tempo de execução (`dlopen`) e módulos de linguagens interpretadas ficam de
  fora.
- A recompilação de dependentes considera só dependentes diretos.
- `REQUIRES` é a única fonte de dependências; dependências só de runtime não
  declaradas pelo mantenedor do SlackBuild não são vistas.
- Apps flatpak ficam fora da resolução de dependências do slackdep: quem
  resolve os runtimes é o próprio flatpak.
- O template do slackpkg não guarda a árvore do SBo: o `install-template`
  usa a árvore configurada no momento.

---

## Licença

GPL versão 2 ou posterior. Veja [LICENSE](LICENSE).
