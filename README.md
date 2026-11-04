# slackdep

Gerenciador de dependências para **SlackBuilds** no Slackware, no espírito do
`slackpkg` e do `slackpkg+`.

Ele lê as árvores do [SlackBuilds.org](https://slackbuilds.org), resolve o
`REQUIRES` dos arquivos `.info`, compila tudo na ordem certa, instala e
remove. Também registra o que entrou só como dependência, para poder limpar
órfãos depois.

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
  não tem (`deps`, `rdeps`, `orphans`, `trees`, `mark`). O slackpkg valida o
  comando antes de carregar os plugins, então nenhum plugin consegue criar
  comandos novos; o slackpkg+ tem a mesma limitação.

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
| `slackpkg upgrade-all` | binários primeiro, depois os SlackBuilds desatualizados |
| `slackpkg remove termcolor` | avisa dependentes e oferece remover órfãos |
| `slackpkg search rclone` | resultados do slackpkg + seção "SlackBuilds encontrados" |
| `slackpkg info termcolor` | para pacote só do SBo: `.info`, dependências e README |
| `slackpkg download termcolor` | prepara SlackBuild + fontes em `/tmp/slackdep/termcolor` |
| `slackpkg update` | atualiza também as árvores do SBo já baixadas |
| `slackpkg check-updates` | inclui os SlackBuilds desatualizados (sai com 100) |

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
- `search`, `update`, `check-updates` e `upgrade-all` são encerrados pelo
  próprio slackpkg/slackpkg+. A parte do SBo entra no final, por `trap EXIT`.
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

Os arquivos de configuração entram como `.new` e são tratados pelo `doinst.sh`
(o mesmo esquema de `slackpkg new-config`). Se você alterou o seu
`/etc/slackdep/slackdep.conf` ou o `aliases`, a versão nova fica ao lado como
`.new`, para você comparar.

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
slackdep trees                     # árvores configuradas e situação
sudo slackdep update               # pergunta qual árvore e baixa
sudo slackdep update all           # baixa/atualiza todas
slackpkg search rclone             # resultados do slackpkg + do SBo
slackpkg info termcolor            # .info, dependências e README
slackdep deps qgis                 # árvore de dependências + ordem (só consulta)
slackpkg check-updates             # inclui SlackBuilds desatualizados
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

## Árvores: -current e 15.0

Duas árvores vêm configuradas em `/etc/slackdep/slackdep.conf`:

| Árvore    | Origem                                       | Para quem          |
|-----------|----------------------------------------------|--------------------|
| `current` | github.com/Ponce/slackbuilds, ramo `current` | Slackware -current |
| `15.0`    | github.com/SlackBuildsOrg/slackbuilds, `15.0`| Slackware 15.0     |

A escolha é feita **no momento do uso**:

- `TREE=ask` (padrão): pergunta a cada ação (instalar, atualizar, remover) e
  sugere a árvore que combina com `/etc/slackware-version`.
- `TREE=auto`: usa a sugestão sem perguntar. As consultas feitas pelo
  slackpkg (`search`, `info`, `check-updates`) sempre usam `auto`.
- Pelo slackpkg, `current:pacote` ou `15.0:pacote`; no `slackdep`,
  `-tree=current` ou `-tree=15.0`.
- Variável de ambiente, nos dois casos: `TREE=15.0 slackpkg install pacote`.
- `TREE=current` no `.conf`: fixa uma padrão.

No modo `-batch=on` ou sem terminal, usa a sugestão automática e avisa.

Para acrescentar outra árvore (um fork seu, por exemplo):

```bash
SBOREPO['meu']=https://exemplo.org/meus-slackbuilds.git
SBOBRANCH['meu']=main
```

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
| `upgrade-all` | atualiza todos os `_SBo` desatualizados |
| `check-updates` | lista atualizações (sai com código 100 se houver, como o slackpkg) |
| `remove pacote...` | remove, avisa dependentes e oferece remover órfãos |
| `orphans` | dependências instaladas pelo slackdep que ninguém mais usa |
| `download pacote...` | prepara SlackBuild + fontes sem compilar |
| `mark dep\|explicit pacote...` | ajusta o motivo registrado de um pacote |
| `clean-cache` | apaga fontes, pacotes gerados e diretórios de build |

### Opções

Ficam no formato do slackpkg (`-opção=valor`) e podem vir em qualquer posição.

| Opção | Efeito |
|---|---|
| `-tree=NOME` | árvore a usar |
| `-binary=on\|off` | usar binários do slackpkg para dependências |
| `-deep=on\|off` | em `deps`, descer também nas dependências já instaladas |
| `-force=on\|off` | remover mesmo com dependentes instalados |
| `-checkmd5=on\|off` | conferir o MD5 dos fontes |
| `-keep_build=on\|off` | manter o diretório de compilação |
| `-jobs=N` | `MAKEFLAGS=-jN` |
| `-batch=on\|off` / `-default_answer=s\|n` | modo não interativo |
| `-color=auto\|on\|off` | cores |

Comandos de consulta (`search`, `info`, `deps`, `rdeps`, `check-updates`,
`orphans`, `trees`) funcionam como usuário comum depois do primeiro `update`.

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
rebaixados. Só pacotes com tag `_SBo` entram nas atualizações.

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

> As dependências de pacotes **binários** (alienbob, oficiais) não são
> conhecidas pelo slackdep. Antes de remover um órfão, vale conferir se algum
> binário de terceiros precisa dele.

---

## Arquivos

| Caminho | Conteúdo |
|---|---|
| `/etc/slackdep/slackdep.conf` | configuração |
| `/etc/slackdep/aliases` | aliases de dependências |
| `/var/lib/slackdep/trees/<árvore>/` | clone raso da árvore |
| `/var/lib/slackdep/index/<árvore>` | índice (campos separados por `\037`) |
| `/var/lib/slackdep/registry` | `nome\|motivo\|árvore\|data` |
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
| `index.awk` | gera o índice a partir dos `.info`, `slack-desc` e `BUILD=` |
| `slackdep.conf`, `aliases` | configuração padrão |
| `slackdep.SlackBuild`, `slack-desc`, `doinst.sh` | empacotamento |

O `core-functions.sh` é dividido como o do slackpkg: utilitários e config →
árvores e índice → estado do sistema → resolução → compilação → comandos.

---

## Limitações conhecidas

- Não lê os arquivos `.dep` que alguns repositórios binários publicam.
- `REQUIRES` é a única fonte de dependências; dependências só de runtime não
  declaradas pelo mantenedor do SlackBuild não são vistas.
- Opções de compilação (variáveis que o README de cada SlackBuild aceita) ainda
  não são configuráveis por pacote; passe-as pelo ambiente no `install`.

## Licença

GPL versão 2 ou posterior. Veja [LICENSE](LICENSE).
