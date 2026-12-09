# Histórico de mudanças

## Não lançado

- Versão upstream mais nova que a do SlackBuilds.org: `install`, `reinstall`,
  `upgrade` e `upgrade-all` perguntam, para cada pacote que será compilado do
  SBo, se você quer a versão upstream. O padrão (Enter) é manter a versão do
  SlackBuilds.org. Se escolher a upstream, o SlackBuild é copiado para
  `$WORKDIR/local` (ou `LOCALREPO`) e levado à versão nova com `bump`
  (baixa o fonte e calcula o MD5). Com `-dry_run=on`, só mostra a diferença.
- Antes de "Concluído.", o slackdep mostra um resumo do que foi feito: binários
  instalados pelo slackpkg, pacotes compilados e instalados (com a origem,
  SlackBuild local ou SBo, e se foram pedidos ou são dependências) e pacotes
  recompilados.
- Módulo flatpak 0.1.7: `search` e `info` verificam a idade do catálogo (appstream) do
  flathub. Se tiver mais de um dia, como root o módulo o atualiza; sem root, avisa como
  atualizar. O limite é ajustável por `FLATPAK_CATALOG_MAX_AGE` (segundos).
- Módulo flatpak 0.1.6: `slackdep flatpak menu` (como usuário) copia os apps do flatpak
  para ~/.local/share/applications, para aparecerem no menu do KDE (que não lia os
  links em /var/lib/flatpak/exports). Depois de install, remove e update, o módulo
  lembra de rodar o comando.
- Módulo flatpak 0.1.5: nome dos apps em ciano nos resultados de `search` (sem cor
  quando a saída não é colorida ou com `-color=off`).
- Módulo flatpak 0.1.4: os resultados de `search` aparecem em blocos (nome e versão,
  ID, descrição), cada linha limitada à largura do terminal, em vez de colunas que
  se desalinhavam com IDs longos.
- Módulo flatpak 0.1.3: `search` procura só no nome e no ID do app; `--all`
  inclui a descrição (a busca do flatpak trazia muitos resultados sem relação).
- Módulo flatpak 0.1.2: `search` e `info` adicionam o remote `flathub` sozinhos
  quando rodados como root (sem root, mostram como fazer); `list` avisa quando não
  há apps instalados.
- Corrigido: `$WORKDIR/local` passa a ser lido pelo repositório local mesmo com
  `LOCALREPO` vazio.
- Após `module install`, o slackdep mostra o comando para instalar as
  dependências do módulo (`REQUIRES` no `module.info`) que ainda não estão no
  sistema. Ex.: `slackdep install flatpak`.
- Checagem de versão do próprio slackdep passa a consultar o GitHub
  (`SELF_URL`), que é público. O endereço do Forgejo exige login.

### Novos comandos

| Comando | Para quê |
|---|---|
| `module list` | mostra os módulos instalados e os configurados em `modules.conf` |
| `module install NOME...` | baixa um módulo (tag fixa), confere o SHA256, mostra os dados e instala depois de confirmar (exige root; com `-dry_run=on` só verifica) |
| `module remove NOME...` | remove um módulo instalado, com confirmação (exige root) |

- Configuração nova `/etc/slackdep/modules.conf` (`NOME URL TAG SHA256`). Nenhum
  módulo vem configurado por padrão.
- `module install NOME` usa o catálogo oficial (`modules.catalog`, instalado
  com o pacote) quando o módulo não está em `modules.conf`. Mostra a linha,
  pede confirmação, e só depois de instalar grava a linha em `modules.conf`.
- Um módulo instalado cria o comando `slackdep NOME`, que chama a função
  `module_NOME_run` do `module.sh`. Os comandos de módulo só existem depois de
  `module install` e somem com `module remove`.
- Corrigido: um comando inválido (ex.: `slackdep naoexiste`) apagava o
  `TMPDIR` herdado do ambiente, porque `cleanup` removia esse diretório antes
  de o slackdep criar o seu. Agora só é apagado o diretório `/tmp/slackdep.*`
  criado pelo próprio slackdep.

## 0.6.0 — 2026-12-09

### Remoções

- **Apps flatpak (Flathub) saem do slackdep.** As regras do SlackBuilds.org não
  aceitam scripts que distribuem ou instalam binários pré-compilados como
  parte do pacote, então o comando `flatpak`, a checagem de atualizações
  flatpak no `check-updates` e o `flatpak-functions.sh` foram removidos. A
  integração volta como módulo, quando a distribuição de módulos existir (ver
  `SPEC.md`). `/etc/slackdep/flatpak.list` continua sendo a lista de apps e
  será lido pelo módulo.
- **Espelho local do Docker** (`sync-docker-mirror.sh`, `rc.docker`,
  `remove-docker.sh`) removido do repositório. O histórico do git mantém os
  arquivos.

### Ao atualizar da 0.5.0

- `slackdep flatpak ...` deixa de existir: o comando agora responde
  `Comando desconhecido`.
- O `check-updates` não lista mais apps flatpak e não sai com código 100 por
  causa deles.

## 0.5.0 — 2026-11-25

### Novos comandos

| Comando | Para quê |
|---|---|
| `flatpak search\|info\|install\|remove\|update\|list\|apply` | apps do Flathub no flatpak do sistema (`/var/lib/flatpak`); `install` adiciona o remote `flathub` se faltar; `apply` instala os apps de `/etc/slackdep/flatpak.list` que faltam |

- `check-updates` lista também os apps flatpak do sistema com atualização
  pendente, e sai com código 100 quando há qualquer atualização.

### Correções

- Uma dependência que o slackpkg já tinha como binário, mas mais antigo que o
  SBo, era instalada do binário. Agora o binário só vale se não estiver atrás
  da árvore; senão o slackdep compila do SBo.
- Pacotes de terceiros (com tag, como `1alien`) instalados numa versão anterior
  à da árvore apareciam como `[instalado]`. Agora a versão é comparada e eles
  aparecem como `atualizar`.
- O plano mostra as dependências já satisfeitas como `[instalado]`, com o
  pacote que as satisfaz. Antes elas sumiam do plano.
- Atualizações que você não escolhe em `upgrade-all`/`install` aparecem como
  `[mantido]`, não como `[instalado]`, e não contam como ação.

## 0.4.1 — 2026-11-24

### Correções

- **`check-libs` sugeria recompilar sem que isso resolvesse:** quando o
  pacote já foi compilado sem a biblioteca (plugin opcional, ou binário pronto
  que o SlackBuild só reempacota, como o `vscodium`), o `slackdep reinstall`
  gerava o mesmo pacote e o aviso continuava. Agora cada biblioteca ausente é
  classificada pelos registros de `/var/log/packages` e
  `/var/log/removed_packages`:
  - saiu do sistema **depois** da instalação do pacote (soname novo,
    dependência removida) → sugere `slackdep reinstall`;
  - o pacote foi instalado quando ela já não existia, ou ela nunca esteve no
    sistema → avisa que recompilar não resolve;
  - está instalada, mas fora do caminho do ldconfig → aponta o pacote dono.
- `check-libs` indica quem pode fornecer a biblioteca que falta: um binário
  nas listas de arquivos do slackpkg/slackpkg+ (`slackpkg install`) ou, por
  palpite pelo nome, um SlackBuild do SBo (`slackdep install`).
- Nova opção `CHECKLIBS_IGNORE` (`pacote`, `biblioteca` ou
  `pacote:biblioteca`, com globs) para silenciar avisos que não têm solução.

## 0.4.0 — 2026-11-17

### Novos comandos

| Comando | Para quê |
|---|---|
| `self-updating [list\|on\|off\|add pacote...\|remove pacote...]` | gerencia `SELF_UPDATING` no arquivo de configuração em uso (`add`/`remove` exigem root) |

### Mudanças de comportamento

- **Árvore pela versão do Slackware:** a árvore do SBo sai de
  `/etc/slackware-version` (`15.0+` → `current`; `15.0` → `15.0`). A pergunta
  "Qual árvore do SBo usar?" foi removida. `-tree=NOME` continua valendo.
- **Escolha de pacotes para atualizar:** antes de "Prosseguir", `install`,
  `upgrade`, `upgrade-all` e os demais comandos que montam plano listam os
  pacotes que seriam atualizados e deixam escolher (Enter = todos, `n` =
  nenhum, números ou nomes, como `1 3`). Dependências novas e recompilações
  continuam no plano.
- Se o plano só tiver ações já satisfeitas, o slackdep diz "Nada a fazer" em
  vez de perguntar "Prosseguir com 0 ação(ões)?".
- O slackpkg `mirrors` não define mais a árvore. `SP_SLACKVER` continua lido
  para `slackdep config`, mas não é usado na escolha.

### Correções

- **Downgrade de apps que se atualizam sozinhos:** o Obsidian, por exemplo,
  grava a versão nova em `~/.config/obsidian/obsidian-X.Y.Z.asar`. O slackdep
  comparava só o pacote instalado, então oferecia voltar para a versão da
  árvore (1.13.7) enquanto o app rodava 1.15.1. Agora a versão maior gravada
  pelo app conta como instalada, e a atualização não é oferecida se ela já
  for igual ou maior que a da árvore.

### Configuração nova

- `SELF_UPDATING` no `slackdep.conf`: `on` (padrão, detecta para todos os
  pacotes), `off` (desliga) ou uma lista de pacotes (`"obsidian rclone"`).
  Pelo comando `slackdep self-updating add|remove`.

### Ao atualizar da 0.3.0

- Compare `/etc/slackdep/slackdep.conf` com o `.conf.new`: há `SELF_UPDATING`.
- Com `TREE=ask` (padrão), o slackdep não pergunta mais a árvore; use
  `-tree=NOME` ou `TREE=NOME` para forçar outra.

## 0.3.0 — 2026-11-10

### Novos comandos

| Comando | Para quê |
|---|---|
| `config` | mostra as configurações em uso e o que foi lido do slackpkg |
| `check-libs [pacote...\|all]` | bibliotecas ausentes (`ldd`) nos pacotes `_SBo` |
| `depcheck [pacote...]`, `depfix [pacote...]` | dependências declaradas em arquivos `.dep` |
| `check-upstream [pacote...\|all]` | instalado x SlackBuild x versão publicada pelo autor |
| `bump pacote [versão]` | atualiza um SlackBuild local (`VERSION`, `.info`, MD5) |
| `resume` | continua um plano interrompido por falha de compilação |
| `history [N\|pacote]`, `undo` | histórico de transações e desfazer a última |
| `generate-template`, `install-template`, `remove-template` | SlackBuilds nos templates do slackpkg |
| `clean-cache old` | limpa só o que não serve mais |
| `version` | passa a avisar de versão nova do slackdep |

### Novas opções

- `-dry_run=on` / `--dry-run`: mostra o plano de `install`, `reinstall`,
  `upgrade`, `upgrade-all`, `remove`, `depfix`, `resume`, `undo`, `bump`,
  `clean-cache old` e dos templates, sem root e sem alterar nada.
- `-rebuild_rdeps=ask|on|off`: recompilar quem depende do que foi atualizado.
- `-checkgpg=on|off`: exigir assinatura GPG nas árvores marcadas em `SBOGPG`.

### Integração com o slackpkg

- Lê `/etc/slackpkg` a cada execução: o mirror decide a árvore do SBo
  sugerida; `WGETFLAGS` vale em todos os downloads; `CHECKMD5`, `CHECKGPG`,
  `BATCH`, `DEFAULT_ANSWER` e a lista de pacotes viram padrão.
- Respeita a blacklist do slackpkg para entradas que casam com o nome do
  pacote ("retidos" no `check-updates`).
- A versão do próprio slackdep é conferida primeiro nos repositórios do
  slackpkg e depois em `SELF_URL`.
- O plugin trata `generate-template`, `install-template` e `remove-template`
  e roda o `check-libs` depois de um `upgrade-all` que atualize binários.

### Outras novidades

- `LOCALREPO`: repositório local de SlackBuilds, com prioridade sobre o SBo;
  respeita a tag de cada SlackBuild e aceita versão calculada na compilação.
- Arquivos `.dep`: lidos de `DEPDIRS`, dos repositórios locais do slackpkg+ e
  baixados no `update` para os pacotes instalados de repositórios http.
- `/etc/slackdep/buildopts`: opções de compilação por pacote.
- `/etc/slackdep/upstream`: origem da versão upstream (`github`, `git`, `apt`,
  `url`); o GitHub é detectado pelo `DOWNLOAD` do `.info`.
- `check-updates` mostra as entradas do `ChangeLog.txt` da árvore para cada
  atualização.
- `SBOGPG` + `CHECKGPG`: o `update` só aceita commit assinado nas árvores
  marcadas (a 15.0 oficial).

### Correções

- No `upgrade-all`, um pacote desatualizado que também era dependência de
  outro desatualizado podia ficar sem atualizar.

### Ao atualizar da 0.2.0

- Compare `/etc/slackdep/slackdep.conf` com o `.conf.new`: há variáveis novas.
- Entram os arquivos `/etc/slackdep/upstream` e `/etc/slackdep/buildopts`.
- O histórico (`history`) começa vazio.

## 0.2.0 — 2026-11-04

- Integração com os comandos do slackpkg por plugin (`00slackdep.sh`).

## 0.1.0 — 2026-11-04

- Primeira versão: árvores do SBo (-current e 15.0), resolução de
  dependências, compilação, remoção e órfãos.
