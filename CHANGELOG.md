# Histórico de mudanças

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
