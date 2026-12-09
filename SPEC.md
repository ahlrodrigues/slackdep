# Política de pacotes do slackdep

## Regras do SlackBuilds.org que o slackdep segue
- O SBo não distribui binários pré-compilados. Scripts que baixam ou empacotam binários prontos ficam fora do repositório do slackdep (ver `CHANGELOG.md`, 0.6.0).
- O campo `DOWNLOAD` do `.info` aponta para tarball de código-fonte.
- A submissão não inclui código-fonte.

## Núcleo e módulos (decidido em 2026-11-27)

### Princípio
- **Núcleo:** tudo o que é preciso para gerenciar pacotes SlackBuilds: resolução de dependências pelos arquivos `.dep`, instalar, atualizar, remover, simulação, atualizações seletivas, recompilação de dependentes, verificação de bibliotecas quebradas e exportação/importação com templates do slackpkg. O núcleo é a única parte enviada ao SlackBuilds.org.
- **Módulos:** recursos opcionais, instalados explicitamente com `slackdep module install <nome>`. Um módulo é distribuído separadamente do núcleo. Sem esse comando, o módulo não baixa nada e nenhum código dele roda.

### Fontes de pacotes
- **Ponce** e **Alien Bob** são árvores de SlackBuilds, tratadas do mesmo jeito que a do SBo: entram pela configuração e não são módulos. O SlackBuilds.org continua como padrão.
- Ainda não confirmado: se os scripts do Alien Bob (ex.: `flatpak.SlackBuild`) trazem `.info` e `.dep` no formato do SlackBuilds.org. Se não trouxerem, será preciso um adaptador para essa fonte.
- A submissão ao SlackBuilds.org não é afetada: o slackdep consome esses scripts, não os submete.

### Flatpak
- **Status:** removido do código na 0.6.0. As regras do SlackBuilds.org não aceitam que o script distribua ou instale binários pré-compilados como parte do pacote, e o Flathub entrega exatamente isso.
- **Retorno:** só como módulo (`slackdep module install flatpak`), quando a distribuição de módulos existir. Enquanto isso, o núcleo não gerencia apps flatpak.
- **Instalar o próprio Flatpak** continua sendo responsabilidade do núcleo, pela resolução normal de `.dep` do SlackBuilds.org. Nome e `REQUIRES` precisam ser conferidos no repositório antes de depender disso.

### Distribuição dos módulos
- Antes de instalar ou atualizar um módulo, o slackdep deve:
  - fixar o módulo em uma tag ou commit, nunca em um branch móvel;
  - verificar a assinatura da tag ou commit, ou um checksum publicado, quando a fonte fornecer;
  - mostrar ao usuário nome, fonte e versão do módulo, e pedir confirmação antes de instalar.

### Por que módulos
- As diretrizes do SlackBuilds.org não proíbem explicitamente binários pré-compilados nem passos de download. Exigem que o campo `DOWNLOAD` aponte para tarballs de código-fonte e rejeitam submissões que incluam código-fonte. Manter os recursos com binários fora do núcleo é uma precaução, não uma regra confirmada.

### Questões em aberto
- Qual método de assinatura ou checksum cada fonte fornece (tags, commits assinados ou arquivos de checksum).
- Formato dos scripts do Alien Bob (`.info` e `.dep`) e o adaptador necessário.
- Se a distribuição dos módulos precisa de repositório próprio ou de um SlackBuild.
