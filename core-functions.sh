# core-functions.sh — funções do slackdep
#
# Organização (mesma ideia do core-functions.sh do slackpkg):
#   1. Utilitários, configuração e setup
#        (inclui a leitura de /etc/slackpkg: mirror, blacklist, WGETFLAGS)
#   2. Árvores do SBo, índice e repositório local (LOCALREPO)
#   3. Estado do sistema (instalados, binários do slackpkg, registro,
#        arquivos .dep, aliases e opções de compilação)
#   4. Resolução de dependências (plano, dependentes a recompilar)
#   5. Download, compilação e instalação
#   6. Comandos, em blocos: consulta e instalação; depcheck/depfix;
#        check-libs; histórico e undo; clean-cache; assinatura GPG;
#        templates; resume; ChangeLog; check-upstream/bump; versão
#   7. Integração com o slackpkg (roteamento usado pelo plugin)

# Árvores (preenchidas pelo slackdep.conf)
declare -A SBOREPO SBOBRANCH SBOGPG

# Índice da árvore escolhida
declare -A I_VER I_BLD I_LOC I_REQ I_DL I_MD5 I_DL64 I_MD564 I_DESC

# Estado do sistema
declare -A INST        # nome -> nome completo do pacote instalado
declare -A BIN         # nome -> repositório do slackpkg que tem o binário
declare -A BIN_VER     # nome -> versão do binário no slackpkg (pkglist)
declare -A REG_REASON  # nome -> explicit | dep
declare -A REG_TREE    # nome -> árvore usada na compilação

# Repositório local e arquivos .dep
declare -A LOCAL_SB    # nome -> caminho do SlackBuild no repositório local
declare -A I_SRC       # nome -> diretório do SlackBuild local (vazio = árvore do SBo)
declare -A D_REQ       # nome -> dependências declaradas no arquivo .dep
declare -A D_FILE      # nome -> arquivo .dep usado
declare -A LIBGONE_T LIBGONE_P LIBHERE LIB_PROV  # check-libs: origem e fornecedor de cada biblioteca
declare -A I_DEPFILE   # nome -> .dep que originou o I_REQ (pacotes binários)
declare -A DEP_MISSING # dependência ausente -> quem a requer (depcheck)

# Resolução
declare -A STATE ACTION IS_TARGET
declare -A FORCE_REBUILD REBUILD_WHY
ORDER=()
MISSING=()
README_NOTE=()

ARCH=$(uname -m)
DEEP=${DEEP:-off}
FORCE=${FORCE:-off}
DRY_RUN=${DRY_RUN:-off}
UNKNOWN_VER="?"        # versão que só o SlackBuild descobre na hora de compilar
EXIT_CODE=0

#========================================================================
# 1. UTILITÁRIOS, CONFIGURAÇÃO E SETUP
#========================================================================

setup_colors() {
	c_red= c_grn= c_yel= c_blu= c_cyn= c_gry= c_bld= c_off=
	if [ "$COLOR" = on ] || { [ "$COLOR" != off ] && [ -t 1 ]; }; then
		c_red=$'\e[1;31m'; c_grn=$'\e[1;32m'; c_yel=$'\e[1;33m'
		c_blu=$'\e[1;34m'; c_cyn=$'\e[1;36m'; c_gry=$'\e[90m'
		c_bld=$'\e[1m';    c_off=$'\e[0m'
	fi
}

info() { printf '%s==>%s %s\n' "$c_grn" "$c_off" "$*"; }
warn() { printf '%sAVISO:%s %s\n' "$c_yel" "$c_off" "$*" >&2; }
die()  { printf '%sERRO:%s %s\n' "$c_red" "$c_off" "$*" >&2; cleanup 1; }

cleanup() {
	# Só apaga o diretório criado por system_setup. Um TMPDIR herdado do
	# ambiente nunca é apagado (um die antes do setup o alcançaria).
	case "$TMPDIR" in
		/tmp/slackdep.*) [ -d "$TMPDIR" ] && rm -rf "$TMPDIR" ;;
	esac
	exit "${1:-0}"
}

# Pergunta s/n. $1 = pergunta, $2 = padrão (s|n). Retorna 0 para sim.
ask() {
	local q=$1 def=${2:-s} ans hint
	[ "$def" = s ] && hint="S/n" || hint="s/N"
	if [ "$BATCH" = on ]; then
		ans=$DEFAULT_ANSWER
		printf '%s (%s) %s\n' "$q" "$hint" "$ans"
	else
		printf '%s (%s) ' "$q" "$hint"
		read -r ans
	fi
	ans=${ans,,}
	[ -z "$ans" ] && ans=$def
	case "$ans" in s|sim|y|yes) return 0 ;; *) return 1 ;; esac
}

need_args() {
	[ ${#ARGS[@]} -ge "$1" ] || die "O comando '$CMD' precisa de argumento(s). Veja: slackdep help"
}

need_root() {
	[ "$(id -u)" = 0 ] && return 0
	case "$CMD" in
		install|reinstall|upgrade|upgrade-all|remove|depfix|resume|install-template|remove-template|undo)
			die "O comando '$CMD' precisa ser executado como root (para só simular: -dry_run=on)." ;;
	esac
	die "O comando '$CMD' precisa ser executado como root."
}

# Fim de uma simulação: nada foi alterado
dry_run_end() {
	echo
	echo "${c_yel}Simulação (-dry_run=on):${c_off} nada foi baixado, compilado, instalado ou removido."
}

# Trava para impedir duas instâncias alterando o sistema ao mesmo tempo
take_lock() {
	mkdir -p "$WORKDIR" 2>/dev/null
	exec 9>"$WORKDIR/.lock" || die "Sem permissão de escrita em $WORKDIR"
	flock -n 9 || die "Outra instância do slackdep está em execução."
}

# Lê as configurações do slackpkg para o slackdep seguir o mesmo ambiente:
#   slackpkg.conf  -> SP_WORKDIR, SP_WGETFLAGS, SP_CHECKMD5, SP_BATCH,
#                     SP_DEFAULT_ANSWER (padrões usados pelo slackdep.conf)
#   mirrors        -> SP_MIRROR e SP_SLACKVER (versão do Slackware: "current",
#                     "15.0"...), que decide a árvore do SBo sugerida
#   blacklist      -> SP_BLACKLIST (pacotes que o slackdep também não toca)
# O slackpkg.conf é lido em subshell: nenhuma variável dele vaza para cá.
# USE_SLACKPKG_CONF=off (ambiente) desliga tudo isso.
load_slackpkg_conf() {
	local k v line
	SP_CONFDIR=${SLACKPKG_CONFDIR:-/etc/slackpkg}
	SP_WORKDIR="" SP_WGETFLAGS="" SP_CHECKMD5="" SP_CHECKGPG="" SP_BATCH="" SP_DEFAULT_ANSWER=""
	SP_MIRROR="" SP_SLACKVER="" SP_BLACKLIST=""
	WGET_OPTS=()
	BL_PATTERNS=()
	[ "${USE_SLACKPKG_CONF:-on}" = on ] || return 0
	if [ -r "$SP_CONFDIR/slackpkg.conf" ]; then
		while IFS='=' read -r k v; do
			case "$k" in
				WORKDIR|WGETFLAGS|CHECKMD5|CHECKGPG|BATCH|DEFAULT_ANSWER) printf -v "SP_$k" '%s' "$v" ;;
			esac
		done < <(
			unset WORKDIR WGETFLAGS CHECKMD5 CHECKGPG BATCH DEFAULT_ANSWER
			. "$SP_CONFDIR/slackpkg.conf" >/dev/null 2>&1
			for k in WORKDIR WGETFLAGS CHECKMD5 CHECKGPG BATCH DEFAULT_ANSWER; do
				printf '%s=%s\n' "$k" "${!k}"
			done
		)
	fi
	case "$SP_DEFAULT_ANSWER" in y|yes) SP_DEFAULT_ANSWER=y ;; n|no) SP_DEFAULT_ANSWER=n ;; *) SP_DEFAULT_ANSWER="" ;; esac
	case "$SP_BATCH" in on|off) ;; *) SP_BATCH="" ;; esac
	case "$SP_CHECKMD5" in on|off) ;; *) SP_CHECKMD5="" ;; esac
	case "$SP_CHECKGPG" in on|off) ;; *) SP_CHECKGPG="" ;; esac
	[ -n "$SP_WGETFLAGS" ] && read -ra WGET_OPTS <<<"$SP_WGETFLAGS"
	# Mirror ativo: primeira linha não comentada, como o slackpkg faz
	if [ -r "$SP_CONFDIR/mirrors" ]; then
		while read -r line; do
			case "$line" in ''|\#*) continue ;; esac
			SP_MIRROR=$line
			break
		done < "$SP_CONFDIR/mirrors"
	fi
	if [[ $SP_MIRROR =~ slackware[a-z0-9]*-(current|[0-9]+\.[0-9]+) ]]; then
		SP_SLACKVER=${BASH_REMATCH[1]}
	fi
	if [ -r "$SP_CONFDIR/blacklist" ]; then
		SP_BLACKLIST=$SP_CONFDIR/blacklist
		while read -r line; do
			case "$line" in ''|\#*) continue ;; esac
			BL_PATTERNS+=("$line")
		done < "$SP_BLACKLIST"
	fi
}

# O pacote está na blacklist do slackpkg? Vale a entrada que casa com o
# NOME inteiro do pacote (nome exato ou expressão regular). Entradas por
# tag, como "[0-9]+_SBo" (usada para o slackpkg não mexer nos pacotes do
# SBo), não casam com nome nenhum e por isso não bloqueiam o slackdep.
is_held() {
	local pat
	for pat in "${BL_PATTERNS[@]}"; do
		[[ $1 =~ ^($pat)$ ]] && return 0
	done
	return 1
}

load_config() {
	local f
	load_slackpkg_conf
	for f in "$CONF/slackdep.conf" "$SELFDIR/slackdep.conf"; do
		if [ -r "$f" ]; then
			. "$f"
			CONFFILE=$f
			break
		fi
	done
	[ -n "$CONFFILE" ] || { echo "ERRO: slackdep.conf não encontrado em $CONF" >&2; exit 1; }
	: "${WORKDIR:=/var/lib/slackdep}" "${LOGDIR:=$WORKDIR/logs}"
	: "${CACHEDIR:=/var/cache/slackdep}" "${OUTPUT:=$CACHEDIR/packages}"
	: "${BUILDROOT:=/tmp/slackdep}" "${JOBS:=1}" "${TREE:=ask}"
	: "${SLACKPKG_PKGLIST:=${SP_WORKDIR:-/var/lib/slackpkg}/pkglist}"
	: "${SLACKPKGPLUS_CONF:=/etc/slackpkg/slackpkgplus.conf}"
	: "${REBUILD_RDEPS:=ask}" "${FETCH_DEPS:=on}" "${SELFCHECK:=on}"
	: "${CHECKGPG:=${SP_CHECKGPG:-on}}"
}

system_setup() {
	TMPDIR=$(mktemp -d /tmp/slackdep.XXXXXX) || { echo "ERRO: mktemp falhou" >&2; exit 1; }
	trap 'echo; [ -n "$EXECUTING" ] && save_resume; cleanup 130' INT
	trap 'cleanup 143' TERM

	# Com -dry_run=on os comandos que alteram o sistema só mostram o plano:
	# não precisam de root nem da trava.
	case "$CMD" in
		install|reinstall|upgrade|upgrade-all|remove|depfix|resume|install-template|remove-template|undo)
			[ "$DRY_RUN" = on ] || { need_root; take_lock; } ;;
		module)
			[ "${ARGS[0]:-list}" = list ] || [ "$DRY_RUN" = on ] || { need_root; take_lock; } ;;
		clean-cache)
			[ "$DRY_RUN" = on ] && [ "${ARGS[0]}" = old ] || { need_root; take_lock; } ;;
		mark)
			need_root; take_lock ;;
		update)
			take_lock ;;
	esac
}

usage() {
	usage_body
	echo
	echo 'Use "slackdep help" para ver as opções.'
	cleanup 0
}

usage_body() {
	cat <<EOF
slackdep $VERSION - dependências de SlackBuilds para o Slackware

Uso: slackdep [opções] comando [argumentos]

Comandos:
  update [árvore|all]    baixa/atualiza a árvore do SBo e refaz o índice
  trees                  lista as árvores configuradas
  search padrão          procura SlackBuilds pelo nome ou descrição
  info pacote            mostra o .info, as dependências e o README
  deps pacote            árvore de dependências e ordem de instalação
  rdeps pacote           quem depende do pacote
  install pacote...      resolve, compila e instala com as dependências
  reinstall pacote...    recompila e reinstala
  upgrade pacote...      atualiza pacotes _SBo instalados
  upgrade-all            atualiza todos os pacotes _SBo desatualizados
  check-updates          lista pacotes _SBo com nova versão na árvore
  check-libs [p...|all]  procura bibliotecas ausentes (ldd) nos pacotes _SBo
  depcheck [pacote...]   confere as dependências dos pacotes com arquivo .dep
  depfix [pacote...]     instala as dependências ausentes apontadas pelos .dep
  check-upstream [p...|all]
                         versão publicada pelo autor x SlackBuild x instalada
  bump pacote [versão]   leva um SlackBuild local para a versão nova
  resume                 continua um plano interrompido por falha de compilação
  generate-template nome acrescenta os SlackBuilds ao template do slackpkg
  install-template nome  instala os SlackBuilds de um template do slackpkg
  remove-template nome   remove os SlackBuilds de um template do slackpkg
  remove pacote...       remove, avisa dependentes e oferece remover órfãos
  orphans                lista dependências que ninguém mais usa
  download pacote...     prepara SlackBuild + fontes sem compilar
  mark dep|explicit p... marca como instalado por dependência ou explícito
  clean-cache [old]      apaga o cache inteiro; "old" só o que não serve mais
  history [N|pacote]     últimas transações (ou as de um pacote)
  undo                   desfaz a última transação
  version                versão instalada e se há versão nova do slackdep
  config                 configurações em uso e o que foi lido do slackpkg
  self-updating [list|on|off|add p...|remove p...]
                         apps que se atualizam sozinhos (SELF_UPDATING)
  module list|install|remove nome...
                         módulos opcionais, listados em modules.conf
  help                   ajuda completa
EOF
}

full_usage() {
	usage_body
	cat <<EOF

Opções (podem vir em qualquer posição):
  -tree=NOME             árvore do SBo a usar (ex.: current, 15.0)
  -binary=on|off         usar binários do slackpkg para dependências
  -deep=on|off           em "deps", descer também nas dependências já instaladas
  -force=on|off          remover mesmo com dependentes instalados
  -dry_run=on|off        só mostrar o plano, sem alterar nada (dispensa root);
                         também aceito como --dry-run
  -rebuild_rdeps=ask|on|off
                         recompilar quem depende do que foi atualizado
  -checkmd5=on|off       conferir MD5 dos códigos-fonte
  -checkgpg=on|off       exigir assinatura GPG nas árvores marcadas em SBOGPG
  -keep_build=on|off     manter o diretório de compilação
  -jobs=N                compilação paralela (MAKEFLAGS=-jN)
  -batch=on|off          não perguntar; usar -default_answer
  -default_answer=s|n    resposta usada no modo batch
  -color=auto|on|off     cores na saída

Arquivos:
  $CONFFILE
  $WORKDIR/trees/   árvores clonadas
  $WORKDIR/index/   índices
  $WORKDIR/registry pacotes instalados pelo slackdep (explícito/dependência)
  $WORKDIR/deps/    arquivos .dep baixados dos repositórios do slackpkg+
  $WORKDIR/history  histórico de transações (history, undo)
  $LOGDIR/    logs de compilação
  $CONF/modules.conf   módulos disponíveis (NOME URL TAG SHA256)
  $CACHEDIR/  fontes e pacotes gerados
EOF
}

# Funções de nome de pacote (sem subshell nos laços: usam variáveis globais)
#   nome-versão-arch-build[tag][.txz]
pkg_split() {
	local b=${1%.t[gblx]z}
	P_NAME=${b%-*-*-*}
	local rest=${b#"$P_NAME"-}
	P_VER=${rest%%-*}
	rest=${rest#*-}
	P_ARCH=${rest%%-*}
	P_BUILDTAG=${rest#*-}
	P_BUILD=${P_BUILDTAG%%[!0-9]*}
	P_TAG=${P_BUILDTAG#"$P_BUILD"}
}

#========================================================================
# 2. ÁRVORES DO SBO E ÍNDICE
#========================================================================

tree_names() { printf '%s\n' "${!SBOREPO[@]}" | sort; }

# Árvore do SBo para a versão do Slackware instalada (/etc/slackware-version):
#   "Slackware 15.0+"  -> current   (o "+" indica -current)
#   "Slackware 15.0"   -> 15.0
slackware_tree() {
	local line=""
	[ -r /etc/slackware-version ] && IFS= read -r line < /etc/slackware-version
	if [[ $line == *+* ]]; then
		echo current
	elif [[ $line =~ ([0-9]+\.[0-9]+) ]]; then
		echo "${BASH_REMATCH[1]}"
	fi
}

# Define TREE, TREEDIR e INDEX. Sem -tree=NOME (ou TREE=ask/auto), a árvore
# é a que corresponde à versão do Slackware; não há mais pergunta.
choose_tree() {
	local trees=() def
	mapfile -t trees < <(tree_names)
	[ ${#trees[@]} -gt 0 ] || die "Nenhuma árvore definida em SBOREPO ($CONFFILE)."

	if [ -z "$TREE" ] || [ "$TREE" = ask ] || [ "$TREE" = auto ]; then
		def=$(slackware_tree)
		[ -n "$def" ] && [ -n "${SBOREPO[$def]}" ] ||
			die "Não há árvore do SBo para a versão do Slackware ($(head -n1 /etc/slackware-version 2>/dev/null)). Use -tree=NOME."
		TREE=$def
	fi
	[ -n "${SBOREPO[$TREE]}" ] || die "Árvore desconhecida: '$TREE'. Disponíveis: $(tree_names | tr '\n' ' ')"
	TREEDIR=$WORKDIR/trees/$TREE
	INDEX=$WORKDIR/index/$TREE
}

tree_status() {
	local t=$1 idx=$WORKDIR/index/$1
	if [ -r "$idx" ]; then
		printf '%s SlackBuilds, commit %s' "$(wc -l < "$idx")" "$(cat "$idx.rev" 2>/dev/null)"
	else
		printf 'não baixada'
	fi
}

update_tree() {
	local t=$1 dir=$WORKDIR/trees/$1 url=${SBOREPO[$1]} br=${SBOBRANCH[$1]:-master}
	mkdir -p "$WORKDIR/trees" "$WORKDIR/index" || die "Sem permissão de escrita em $WORKDIR"
	info "Atualizando a árvore '$t' ($url, ramo $br)"
	if [ -d "$dir/.git" ]; then
		git -C "$dir" fetch -q --depth 1 origin "$br" || { warn "Falha ao atualizar '$t'."; return 1; }
		# A assinatura é conferida ANTES de a árvore local mudar
		tree_gpg_ok "$t" "$dir" FETCH_HEAD || { warn "Árvore '$t' mantida como estava."; return 1; }
		git -C "$dir" reset -q --hard FETCH_HEAD &&
		git -C "$dir" clean -qfdx || { warn "Falha ao atualizar '$t'."; return 1; }
		# Mantém o clone raso enxuto
		git -C "$dir" reflog expire --expire=now --all 2>/dev/null
		git -C "$dir" gc -q --prune=now 2>/dev/null
	else
		rm -rf "$dir"
		git clone -q --depth 1 --single-branch --branch "$br" "$url" "$dir" ||
			{ warn "Falha ao clonar '$t'."; rm -rf "$dir"; return 1; }
		tree_gpg_ok "$t" "$dir" HEAD || { warn "Árvore '$t' descartada."; rm -rf "$dir"; return 1; }
	fi
	build_index "$t"
}

build_index() {
	local t=$1 dir=$WORKDIR/trees/$1 out=$WORKDIR/index/$1
	echo "    Gerando o índice..."
	( cd "$dir" && find . -mindepth 3 -maxdepth 3 -name '*.info' -print0 |
		sort -z | xargs -0 awk -f "$LIBDIR/index.awk" ) > "$out.tmp" &&
		mv "$out.tmp" "$out" || { rm -f "$out.tmp"; warn "Falha ao gerar o índice de '$t'."; return 1; }
	git -C "$dir" log -1 --format='%h de %cd' --date=short > "$out.rev" 2>/dev/null
	echo "    $(wc -l < "$out") SlackBuilds indexados (commit $(cat "$out.rev"))."
}

load_index() {
	local n v b l r d m d6 m6 s
	if [ ! -r "$INDEX" ]; then
		# Consulta vinda do plugin do slackpkg: só avisa, sem erro
		if [ -n "$SLACKDEP_NESTED" ] && [[ $CMD =~ ^(search|info|check-updates|upgrade-all)$ ]]; then
			echo "slackdep: a árvore '$TREE' do SBo ainda não foi baixada (slackdep -tree=$TREE update)."
			cleanup 0
		fi
		die "A árvore '$TREE' ainda não foi baixada. Rode: slackdep -tree=$TREE update"
	fi
	while IFS=$'\037' read -r n v b l r d m d6 m6 s; do
		I_VER[$n]=$v;  I_BLD[$n]=$b;   I_LOC[$n]=$l;  I_REQ[$n]=$r
		I_DL[$n]=$d;   I_MD5[$n]=$m;   I_DL64[$n]=$d6; I_MD564[$n]=$m6
		I_DESC[$n]=$s
	done < "$INDEX"
}

#------------------------------------------------------------------------
# Repositório local de SlackBuilds (LOCALREPO)
#
# Um ou mais diretórios (separados por ":") com SlackBuilds próprios, no
# formato nome/nome.SlackBuild ou categoria/nome/nome.SlackBuild. Eles têm
# PRIORIDADE sobre a árvore do SBo: um SlackBuild local com o mesmo nome
# substitui o da árvore. O índice local é lido a cada execução (são poucos
# arquivos), então não depende de "slackdep update".
#
# A versão vem do próprio SlackBuild (VERSION=${VERSION:-x}), que é o que de
# fato compila; o .info, se existir, fornece REQUIRES, DOWNLOAD e MD5SUM.
# SlackBuild que só descobre a versão ao compilar fica com versão "?" e
# nunca é dado como desatualizado.

# Preenche LOCAL_SB (barato: só percorre os diretórios)
local_scan() {
	local repos=() repo sb dir n
	LOCAL_SB=()
	# Sem LOCALREPO, usa $WORKDIR/local (criado pela escolha de versão upstream)
	IFS=: read -ra repos <<<"${LOCALREPO:-$WORKDIR/local}"
	for repo in "${repos[@]}"; do
		[ -d "$repo" ] || continue
		for sb in "$repo"/*/*.SlackBuild "$repo"/*/*/*.SlackBuild; do
			[ -f "$sb" ] || continue
			dir=${sb%/*}
			n=${sb##*/}
			n=${n%.SlackBuild}
			[ "${dir##*/}" = "$n" ] || continue
			[ -n "${LOCAL_SB[$n]}" ] || LOCAL_SB[$n]=$sb
		done
	done
}

# Sobrepõe o índice da árvore com os SlackBuilds locais
load_local() {
	local n sb dir v b l r d m d6 m6 s sv sbld
	local_scan
	for n in "${!LOCAL_SB[@]}"; do
		sb=${LOCAL_SB[$n]}
		dir=${sb%/*}
		v="" b="" r="" d="" m="" d6="" m6="" s=""
		if [ -r "$dir/$n.info" ]; then
			IFS=$'\037' read -r _ v b l r d m d6 m6 s < <(awk -f "$LIBDIR/index.awk" "$dir/$n.info")
		else
			s=$(sed -n 's/^[^#[:space:]][^:]*:[[:space:]]*[^(]*(\(.*\))[[:space:]]*$/\1/p' "$dir/slack-desc" 2>/dev/null | head -n1)
		fi
		sv=$(sed -n -e 's/^VERSION=\${VERSION:-\([^}$`]*\)}.*/\1/p' \
			-e 's/^VERSION="\{0,1\}\([A-Za-z0-9._+]\{1,\}\)"\{0,1\}[[:space:]]*$/\1/p' "$sb" | head -n1)
		if [ -n "$sv" ]; then
			v=$sv
		elif grep -q '^VERSION=' "$sb"; then
			v=$UNKNOWN_VER       # calculada pelo SlackBuild (ex.: lida de um .deb)
		fi
		sbld=$(sed -n 's/^BUILD=\${BUILD:-\([0-9]\{1,\}\)}.*/\1/p' "$sb" | head -n1)
		[ -n "$sbld" ] && b=$sbld
		I_VER[$n]=${v:-$UNKNOWN_VER}; I_BLD[$n]=${b:-1}; I_LOC[$n]=${dir##*/}
		I_REQ[$n]=$r;  I_DL[$n]=$d;   I_MD5[$n]=$m
		I_DL64[$n]=$d6; I_MD564[$n]=$m6; I_DESC[$n]=$s
		I_SRC[$n]=$dir
	done
}

# Diretório do SlackBuild de um pacote: repositório local ou árvore do SBo
pkg_dir() {
	if [ -n "${I_SRC[$1]}" ]; then
		PKG_DIR=${I_SRC[$1]}
	else
		PKG_DIR=$TREEDIR/${I_LOC[$1]}
	fi
}

# "nome-versão" para exibição; a origem local aparece entre parênteses
pkg_label() {
	PKG_LABEL="$1-${I_VER[$1]}"
	[ -n "${I_SRC[$1]}" ] && PKG_LABEL+=" ${c_gry}(local)${c_off}"
}

#========================================================================
# 3. ESTADO DO SISTEMA
#========================================================================

load_installed() {
	local f b
	INST=()
	for f in "$ROOT"/var/log/packages/*; do
		[ -f "$f" ] || continue
		b=${f##*/}
		case "$b" in *-upgraded-*) continue ;; esac
		INST[${b%-*-*-*}]=$b
	done
}

# Pacotes disponíveis como binário nos repositórios do slackpkg/slackpkg+
load_binaries() {
	local repo n ver rest
	BIN=(); BIN_VER=()
	[ "$USE_BINARY" = on ] && [ -r "$SLACKPKG_PKGLIST" ] || return 0
	# Formato do pkglist: repositório nome versão arquitetura build ...
	while read -r repo n ver rest; do
		case "$repo" in SBO_*|local) continue ;; esac
		[ -n "${BIN[$n]}" ] && continue
		BIN[$n]=${repo#SLACKPKGPLUS_}
		BIN_VER[$n]=$ver
	done < "$SLACKPKG_PKGLIST"
}

# Registro: nome|motivo|árvore|data — o que o slackdep instalou e por quê
REGFILE() { echo "$WORKDIR/registry"; }

load_registry() {
	local n r t d
	REG_REASON=(); REG_TREE=()
	[ -r "$(REGFILE)" ] || return 0
	while IFS='|' read -r n r t d; do
		[ -n "$n" ] || continue
		REG_REASON[$n]=$r
		REG_TREE[$n]=$t
	done < "$(REGFILE)"
}

# reg_set nome motivo — "explicit" nunca é rebaixado para "dep"
reg_set() {
	local n=$1 r=$2 f
	f=$(REGFILE)
	[ "${REG_REASON[$n]}" = explicit ] && [ "$r" = dep ] && r=explicit
	mkdir -p "$WORKDIR"
	touch "$f"
	awk -F'|' -v n="$n" '$1 != n' "$f" > "$f.tmp"
	printf '%s|%s|%s|%s\n' "$n" "$r" "$TREE" "$(date +%F)" >> "$f.tmp"
	mv "$f.tmp" "$f"
	REG_REASON[$n]=$r
	REG_TREE[$n]=$TREE
}

reg_del() {
	local n=$1 f
	f=$(REGFILE)
	[ -f "$f" ] || return 0
	awk -F'|' -v n="$n" '$1 != n' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
	unset 'REG_REASON[$n]' 'REG_TREE[$n]'
}

#------------------------------------------------------------------------
# Arquivos .dep
#
# Pacotes binários de terceiros (alienBOB e outros) podem vir acompanhados
# de um arquivo nome-versão-arch-build.dep com uma dependência por linha
# (ou separadas por vírgula; "a|b" = alternativas). O slackdep procura
# esses arquivos em:
#   * DEPDIRS (lista separada por ":")
#   * $WORKDIR/deps  (baixados dos repositórios http do slackpkg+ pelo
#                     "slackdep update", só para os pacotes instalados)
#   * repositórios locais (file:// e dir:/) configurados no slackpkg+
#
# Para pacotes que não vêm do SBo, o conteúdo do .dep passa a valer como
# REQUIRES: entra em rdeps, remove, orphans, depcheck e depfix.

# Imprime "repositório URL" para cada MIRRORPLUS do slackpkgplus.conf
plus_mirrors() {
	[ -r "$SLACKPKGPLUS_CONF" ] || return 0
	(
		declare -A MIRRORPLUS
		. "$SLACKPKGPLUS_CONF" >/dev/null 2>&1
		for k in "${!MIRRORPLUS[@]}"; do
			printf '%s %s\n' "$k" "${MIRRORPLUS[$k]}"
		done
	)
}

# Preenche DEP_DIRS com os diretórios onde procurar arquivos .dep
dep_dirs() {
	local repo url
	DEP_DIRS=()
	[ -n "$DEPDIRS" ] && IFS=: read -ra DEP_DIRS <<<"$DEPDIRS"
	DEP_DIRS+=("$WORKDIR/deps")
	while read -r repo url; do
		case "$url" in
			dir:/*)   DEP_DIRS+=("${url#dir:}") ;;
			file:/*)  DEP_DIRS+=("${url#file:/}") ;;   # file://home/x = /home/x
		esac
	done < <(plus_mirrors)
}

# Lê um arquivo .dep; resultado em DEP_LIST (nomes separados por espaço)
read_depfile() {
	local line item alt pick
	DEP_LIST=""
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%%#*}
		line=${line//,/ }
		for item in $line; do
			# Alternativas a|b: fica a que já estiver instalada, senão a primeira
			pick=${item%%|*}
			if [[ $item == *"|"* ]]; then
				for alt in ${item//|/ }; do
					[ -n "${INST[$alt]}" ] && { pick=$alt; break; }
				done
			fi
			[ -n "$pick" ] && DEP_LIST+="${DEP_LIST:+ }$pick"
		done
	done < "$1"
}

# Preenche D_REQ / D_FILE. Havendo mais de um .dep para o mesmo pacote,
# vale o da versão instalada; senão, o primeiro encontrado.
load_depfiles() {
	local dir f b n
	D_REQ=(); D_FILE=()
	dep_dirs
	for dir in "${DEP_DIRS[@]}"; do
		[ -d "$dir" ] || continue
		while IFS= read -r f; do
			b=${f##*/}
			b=${b%.dep}
			pkg_split "$b"
			n=$P_NAME
			if [ -n "${D_FILE[$n]}" ]; then
				[ "$b" = "${INST[$n]}" ] || continue
				[ "${D_FILE[$n]##*/}" = "$b.dep" ] && continue
			fi
			read_depfile "$f"
			D_REQ[$n]=$DEP_LIST
			D_FILE[$n]=$f
		done < <(find "$dir" -maxdepth 5 -type f -name '*.dep' 2>/dev/null | sort)
	done
}

# O .dep vira o REQUIRES dos pacotes que não são compilados do SBo
apply_depfiles() {
	local n
	for n in "${!D_REQ[@]}"; do
		if [ -n "${INST[$n]}" ]; then
			pkg_split "${INST[$n]}"
			is_managed "$n" && continue
		elif [ -n "${I_VER[$n]}" ]; then
			continue
		fi
		I_REQ[$n]=${D_REQ[$n]}
		I_DEPFILE[$n]=${D_FILE[$n]}
	done
}

# Baixa os .dep dos pacotes instalados que vieram de repositórios http do
# slackpkg+ (um arquivo pequeno por pacote; quem não tem .dep fica marcado
# para não ser consultado de novo).
fetch_depfiles() {
	local repo n ver arch bld full path ext url dir=$WORKDIR/deps got=0 f rc
	local -A mirror keep
	[ "$FETCH_DEPS" = on ] && [ -r "$SLACKPKG_PKGLIST" ] || return 0
	while read -r repo url; do
		case "$url" in http://*|https://*|ftp://*) mirror[$repo]=${url%/} ;; esac
	done < <(plus_mirrors)
	[ ${#mirror[@]} -gt 0 ] || return 0
	mkdir -p "$dir" 2>/dev/null || return 0
	load_installed
	info "Conferindo arquivos .dep dos pacotes de: ${!mirror[*]}"
	while read -r repo n ver arch bld full path ext; do
		repo=${repo#SLACKPKGPLUS_}
		[ -n "${mirror[$repo]}" ] && [ "${INST[$n]}" = "$full" ] || continue
		keep[$full]=1
		[ -e "$dir/$full.dep" ] || [ -e "$dir/$full.nodep" ] && continue
		path=${path#./SLACKPKGPLUS_$repo}
		wget -q --timeout=10 --tries=1 "${WGET_OPTS[@]}" -O "$dir/$full.dep.part" "${mirror[$repo]}$path/$full.dep" 2>/dev/null
		rc=$?
		if [ "$rc" = 0 ] && [ -s "$dir/$full.dep.part" ] && ! grep -qi '<html' "$dir/$full.dep.part"; then
			mv "$dir/$full.dep.part" "$dir/$full.dep"
			echo "    $full.dep"
			got=$((got + 1))
		else
			rm -f "$dir/$full.dep.part"
			# 8 = o servidor respondeu que não existe; falha de rede tenta de novo depois
			[ "$rc" = 8 ] && : > "$dir/$full.nodep"
		fi
	done < "$SLACKPKG_PKGLIST"
	# Limpa o que não corresponde mais a um pacote instalado
	for f in "$dir"/*.dep "$dir"/*.nodep; do
		[ -e "$f" ] || continue
		full=${f##*/}
		full=${full%.dep}
		full=${full%.nodep}
		[ -n "${keep[$full]}" ] || rm -f "$f"
	done
	echo "    $got arquivo(s) .dep novo(s)."
}

load_state() {
	load_index
	load_local
	load_installed
	load_binaries
	load_registry
	load_depfiles
	apply_depfiles
	load_buildopts
	canonicalize_requires
}

#------------------------------------------------------------------------
# Aliases de dependências
#
# A árvore do SBo (inclusive a do Ponce para o -current) às vezes declara
# dependências com nomes que, no Slackware, existem com outro nome:
#   python3-numpy -> python-numpy    protobuf3 -> protobuf
# Regras automáticas + arquivo $CONF/aliases ("nome-no-sbo nome-real").
#
declare -A ALIASES CANON ALIAS_FROM

# Opções de compilação por pacote ($CONF/buildopts: "pacote VAR=valor ...")
declare -A BUILDOPTS
load_buildopts() {
	local f n rest
	BUILDOPTS=()
	for f in "$CONF/buildopts" "$SELFDIR/buildopts"; do
		[ -r "$f" ] || continue
		while read -r n rest; do
			case "$n" in ''|\#*) continue ;; esac
			[ -n "$rest" ] && BUILDOPTS[$n]=$rest
		done < "$f"
		break
	done
}

load_aliases() {
	local f a b
	for f in "$CONF/aliases" "$SELFDIR/aliases"; do
		[ -r "$f" ] || continue
		while read -r a b _; do
			case "$a" in ''|\#*) continue ;; esac
			[ -n "$b" ] && ALIASES[$a]=$b
		done < "$f"
		break
	done
}

pkg_known() { [ -n "${I_VER[$1]}" ] || [ -n "${INST[$1]}" ] || [ -n "${BIN[$1]}" ]; }

# Nome canônico de uma dependência (resultado em CANON[nome])
canon_dep() {
	local d=$1 c cands=()
	[ -n "${CANON[$d]}" ] && return 0
	if [ "$d" = "%README%" ] || pkg_known "$d"; then
		CANON[$d]=$d
		return 0
	fi
	[ -n "${ALIASES[$d]}" ] && cands+=("${ALIASES[$d]}")
	# Regras em ordem de confiança; só vale o candidato que existir de fato
	local b
	for b in "$d" "${d%-opt}"; do
		case "$b" in
			python3-*) b=python-${b#python3-} ;;
		esac
		cands+=("$b" "${b//_/-}" "${b//-/_}" "${b,,}" "${b,,//_/-}")
		case "$b" in
			python-*|perl-*|lua-*|rubygem-*) ;;
			*) cands+=("python-${b,,}" "python-${b,,//-/_}") ;;  # Sphinx, html5lib, pybind11
		esac
		cands+=("${b%6}" "${b%-qt6}-qt")                             # KF6: kwindowsystem6
		cands+=("${b%%[0-9]*}")                                       # nodejs22 -> nodejs
	done
	for c in "${cands[@]}"; do
		[ -n "$c" ] && [ "$c" != "$d" ] || continue
		if pkg_known "$c"; then
			CANON[$d]=$c
			ALIAS_FROM[$c]=$d
			return 0
		fi
	done
	CANON[$d]=$d
}

# Reescreve I_REQ com os nomes canônicos (uma vez, logo após carregar tudo)
canonicalize_requires() {
	local n d new
	load_aliases
	for n in "${!I_REQ[@]}"; do
		[ -n "${I_REQ[$n]}" ] || continue
		new=""
		for d in ${I_REQ[$n]}; do
			canon_dep "$d"
			new+="${new:+ }${CANON[$d]}"
		done
		I_REQ[$n]=$new
	done
}

# Verdadeiro se a versão $1 é maior que $2 (ordenação natural, sort -V)
ver_gt() {
	[ "$1" != "$2" ] || return 1
	[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

# Depois de um pkg_split: o pacote é gerenciado pelo slackdep? Vale a tag
# _SBo ou, para SlackBuilds do repositório local, qualquer tag (cada um
# pode usar a sua).
is_managed() {
	[ "$P_TAG" = _SBo ] || [ -n "${I_SRC[$1]}" ]
}

# Apps que se atualizam sozinhos (Electron, como o Obsidian) guardam a versão
# baixada em ~/.config/<pacote>/<pacote>-X.Y.Z.asar. Procura a maior versão
# nas homes de todos os usuários (o slackdep roda como root). Vazio = nada.
self_update_ver() {
	local n=$1 d f v best=""
	for d in /home/*/.config/"$n" "${HOME:-/nonexistent}/.config/$n"; do
		for f in "$d/$n"-*.asar; do
			[ -f "$f" ] || continue
			v=${f##*/}; v=${v#"$n"-}; v=${v%.asar}
			[[ $v =~ ^[0-9][0-9.]*$ ]] || continue
			best=$(printf '%s\n%s\n' "$best" "$v" | sed '/^$/d' | sort -V | tail -n1)
		done
	done
	printf '%s' "$best"
}

# Detecção de self-update ligada para o pacote? SELF_UPDATING=on (todos),
# off (nenhum) ou uma lista de pacotes separados por espaço.
self_updating_on() {
	case "$SELF_UPDATING" in
		off) return 1 ;;
		on | "") return 0 ;;
		*) [[ " $SELF_UPDATING " == *" $1 "* ]] ;;
	esac
}

# O pacote instalado é _SBo e está ATRÁS da árvore (versão ou BUILD)?
# Instalado mais novo que a árvore NÃO é desatualizado (veja is_ahead).
is_outdated() {
	local n=$1
	[ -n "${INST[$n]}" ] && [ -n "${I_VER[$n]}" ] || return 1
	[ "${I_VER[$n]}" != "$UNKNOWN_VER" ] || return 1
	pkg_split "${INST[$n]}"
	# Pacote _SBo, ou de terceiros (tag, como 1alien): comparar a versão com a
	# árvore. Pacote oficial do Slackware (sem tag) não é comparado.
	is_managed "$n" || [ -n "$P_TAG" ] || return 1
	# App que se atualiza sozinho já está mais novo que a árvore: não é "atrás"
	if self_updating_on "$n"; then
		local sv
		sv=$(self_update_ver "$n")
		if [ -n "$sv" ] && ! ver_gt "${I_VER[$n]}" "$sv"; then
			return 1
		fi
	fi
	if [ "$P_VER" = "${I_VER[$n]}" ]; then
		[ -n "$P_BUILD" ] && [ "$P_BUILD" -lt "${I_BLD[$n]:-1}" ] 2>/dev/null
		return
	fi
	ver_gt "${I_VER[$n]}" "$P_VER"
}

# O pacote instalado é mais novo que a versão da árvore?
is_ahead() {
	local n=$1
	[ -n "${INST[$n]}" ] && [ -n "${I_VER[$n]}" ] || return 1
	[ "${I_VER[$n]}" != "$UNKNOWN_VER" ] || return 1
	pkg_split "${INST[$n]}"
	ver_gt "$P_VER" "${I_VER[$n]}"
}

# Situação de um pacote: preenche ST_TXT (texto puro) e ST_CLR (cor)
set_status() {
	local n=$1
	if [ -n "${INST[$n]}" ]; then
		if is_outdated "$n"; then
			ST_TXT="atualizar"; ST_CLR=$c_red
		else
			ST_TXT="instalado"; ST_CLR=$c_grn
		fi
	elif [ "$USE_BINARY" = on ] && [ -n "${BIN[$n]}" ]; then
		ST_TXT="binário"; ST_CLR=$c_cyn
	elif [ -n "${I_VER[$n]}" ]; then
		ST_TXT="não instal."; ST_CLR=$c_blu
	else
		ST_TXT="inexistente"; ST_CLR=$c_red
	fi
}

# "[ rótulo ]" com largura fixa, mesmo com cores
status_box() {
	set_status "$1"
	printf '[%s%-11s%s]' "$ST_CLR" "$ST_TXT" "$c_off"
}

#========================================================================
# 4. RESOLUÇÃO DE DEPENDÊNCIAS
#========================================================================
#
# ACTION[nome]:
#   build      compilar do SBo e instalar
#   upgrade    pacote _SBo instalado e desatualizado (só alvos)
#   reinstall  recompilar e reinstalar (comando reinstall)
#   rebuild    recompilar porque uma dependência foi atualizada (FORCE_REBUILD)
#   bin        dependência disponível como binário no slackpkg
#   ok         já satisfeito, nada a fazer (aparece no plano como [instalado])
#   skip       atualização disponível que o usuário não escolheu (select_upgrades)
#   missing    não existe na árvore nem nos repositórios binários
#
# "Alvo" é o que foi pedido na linha de comando (IS_TARGET). Vale o
# IS_TARGET, e não a forma como a resolução chegou ao pacote: um alvo que
# também é dependência de outro alvo continua sendo atualizado.

# O binário do slackpkg serve se não estiver atrás da árvore do SBo. Sem versão
# do SBo (ou sem versão no pkglist), confia no binário, como antes.
bin_usable() {
	local n=$1
	[ -n "${BIN[$n]}" ] || return 1
	[ -n "${I_VER[$n]}" ] && [ "${I_VER[$n]}" != "$UNKNOWN_VER" ] || return 0
	[ -n "${BIN_VER[$n]}" ] || return 0
	! ver_gt "${I_VER[$n]}" "${BIN_VER[$n]}"
}

plan_action() {
	local n=$1 t=0
	[ -n "${IS_TARGET[$n]}" ] && t=1
	if [ -n "${INST[$n]}" ]; then
		if [ "$t" = 1 ] && [ "$CMD" = reinstall ] && [ -n "${I_VER[$n]}" ]; then
			ACTION[$n]=reinstall
		elif [ "$t" = 1 ] && is_outdated "$n"; then
			ACTION[$n]=upgrade
		elif [ -n "${FORCE_REBUILD[$n]}" ] && [ -n "${I_VER[$n]}" ]; then
			ACTION[$n]=rebuild
		else
			ACTION[$n]=ok
		fi
	elif [ -n "${I_VER[$n]}" ] && { [ "$t" = 1 ] || [ "$USE_BINARY" != on ] || ! bin_usable "$n"; }; then
		ACTION[$n]=build
	elif [ "$USE_BINARY" = on ] && [ -n "${BIN[$n]}" ]; then
		ACTION[$n]=bin
	else
		ACTION[$n]=missing
	fi
}

# resolve nome alvo(0|1) pai — busca em profundidade; ORDER sai em
# pós-ordem, ou seja, dependências sempre antes de quem depende delas.
resolve() {
	local n=$1 t=${2:-0} parent=$3 d
	case "${STATE[$n]}" in
		done)
			[ "$t" = 1 ] && IS_TARGET[$n]=1
			return 0 ;;
		visiting)
			die "Dependência circular envolvendo '$n' (requerido por '$parent')." ;;
	esac
	[ "$t" = 1 ] && IS_TARGET[$n]=1
	plan_action "$n"
	STATE[$n]=visiting
	case "${ACTION[$n]}" in
		build|upgrade|reinstall|rebuild)
			for d in ${I_REQ[$n]}; do
				if [ "$d" = "%README%" ]; then
					README_NOTE+=("$n")
					continue
				fi
				resolve "$d" 0 "$n"
			done
		;;
		missing)
			MISSING+=("$n${parent:+ (requerido por $parent)}")
		;;
	esac
	STATE[$n]=done
	ORDER+=("$n")
}

# Resolve vários alvos: todos são marcados ANTES, para que um alvo
# alcançado primeiro como dependência de outro não perca a atualização.
resolve_targets() {
	local n
	for n in "$@"; do IS_TARGET[$n]=1; done
	for n in "$@"; do resolve "$n" 1; done
}

# Refaz o plano do zero mantendo os alvos (usado após marcar FORCE_REBUILD)
replan() {
	local targets=("${!IS_TARGET[@]}") n
	STATE=(); ACTION=(); IS_TARGET=(); ORDER=(); MISSING=(); README_NOTE=()
	resolve_targets $(printf '%s\n' "${targets[@]}" | sort)
	for n in $(printf '%s\n' "${!FORCE_REBUILD[@]}" | sort); do
		resolve "$n" 0
	done
}

# Depois de montar o plano: quem, entre os pacotes _SBo instalados, depende
# diretamente de algo que será atualizado/reinstalado? Esses podem quebrar
# (soname novo, ABI) e a recompilação é oferecida conforme REBUILD_RDEPS.
offer_rebuild_rdeps() {
	local n p d why changed=() cands=()
	[ "$REBUILD_RDEPS" != off ] || return 0
	for n in "${ORDER[@]}"; do
		case "${ACTION[$n]}" in upgrade|reinstall) changed+=("$n") ;; esac
	done
	[ ${#changed[@]} -gt 0 ] || return 0
	for p in $(printf '%s\n' "${!INST[@]}" | sort); do
		[ -n "${I_VER[$p]}" ] && [ -n "${I_REQ[$p]}" ] || continue
		case "${ACTION[$p]}" in build|upgrade|reinstall|rebuild) continue ;; esac
		pkg_split "${INST[$p]}"
		is_managed "$p" || continue
		is_held "$p" && continue
		why=""
		for d in ${I_REQ[$p]}; do
			for n in "${changed[@]}"; do
				[ "$d" = "$n" ] && why+="${why:+, }$n"
			done
		done
		[ -n "$why" ] || continue
		cands+=("$p")
		REBUILD_WHY[$p]=$why
	done
	[ ${#cands[@]} -gt 0 ] || return 0
	echo "Pacotes _SBo instalados que dependem do que será atualizado:"
	for p in "${cands[@]}"; do
		printf '  %-30s %s(depende de %s)%s\n' "$p" "$c_gry" "${REBUILD_WHY[$p]}" "$c_off"
	done
	if [ "$REBUILD_RDEPS" = on ] || ask "Recompilar também esses dependentes?" n; then
		for p in "${cands[@]}"; do FORCE_REBUILD[$p]=1; done
		replan
	fi
	echo
}

#------------------------------------------------------------------------
# slackdep self-updating: gerencia SELF_UPDATING no arquivo de configuração
#   list                     mostra a configuração atual
#   on | off                 todos os pacotes | nenhum
#   add pacote...            acrescenta à lista (vira lista se estava off)
#   remove pacote...         tira da lista (sem pacotes restantes vira off)

# Grava SELF_UPDATING no arquivo de configuração em uso ($CONFFILE)
set_self_updating() {
	local v=$1 tmp
	[ -w "$CONFFILE" ] || die "Sem permissão de escrita em $CONFFILE (rode como root)."
	tmp=$(mktemp "$TMPDIR/conf.XXXXXX") || die "mktemp falhou"
	awk -v v="$v" '
		/^SELF_UPDATING=/ { print "SELF_UPDATING=${SELF_UPDATING:-\"" v "\"}"; done = 1; next }
		{ print }
		END { if (!done) print "SELF_UPDATING=${SELF_UPDATING:-\"" v "\"}" }
	' "$CONFFILE" > "$tmp" && cat "$tmp" > "$CONFFILE" || die "Falha ao gravar $CONFFILE"
	rm -f "$tmp"
	SELF_UPDATING=$v
	info "SELF_UPDATING=\"$v\" gravado em $CONFFILE"
}

cmd_self_updating() {
	local sub=${ARGS[0]:-list} item list=() kept=()
	case "$sub" in
		list)
			echo "SELF_UPDATING=${SELF_UPDATING:-on} (arquivo: $CONFFILE)"
			case "${SELF_UPDATING:-on}" in
				on)  echo "  detecção para todos os pacotes" ;;
				off) echo "  detecção desligada" ;;
				*)   for item in $SELF_UPDATING; do echo "  $item"; done ;;
			esac
			;;
		on|off)
			need_root
			set_self_updating "$sub"
			;;
		add)
			need_root
			need_args 2
			if [ "${SELF_UPDATING:-on}" = on ]; then
				echo "A detecção já vale para todos os pacotes (SELF_UPDATING=on)."
				return 0
			fi
			[ "${SELF_UPDATING:-on}" = off ] || list=($SELF_UPDATING)
			for item in "${ARGS[@]:1}"; do
				compgen -G "$ROOT/var/log/packages/$item-*" >/dev/null ||
					warn "$item não está instalado; adicionado mesmo assim."
				[[ " ${list[*]} " == *" $item "* ]] || list+=("$item")
			done
			set_self_updating "${list[*]}"
			;;
		remove)
			need_root
			need_args 2
			if [ "${SELF_UPDATING:-on}" = on ]; then
				die "SELF_UPDATING=on vale para todos. Use: slackdep self-updating off, depois add."
			fi
			[ "${SELF_UPDATING:-on}" = off ] && { echo "A lista já está vazia (SELF_UPDATING=off)."; return 0; }
			for item in $SELF_UPDATING; do
				for pkg in "${ARGS[@]:1}"; do
					[ "$item" = "$pkg" ] && continue 2
				done
				kept+=("$item")
			done
			[ ${#kept[@]} -eq $(wc -w <<<"$SELF_UPDATING") ] && warn "Nenhum desses pacotes estava na lista."
			set_self_updating "${kept[*]:-off}"
			;;
		*)
			die "Uso: slackdep self-updating [list|on|off|add pacote...|remove pacote...]"
			;;
	esac
}

# Escolha de quais pacotes ATUALIZAR. Só mexe nas ações "upgrade" (pacotes
# instalados que estão atrás da árvore): dependências novas (build/bin) e
# recompilações continuam no plano, porque o alvo depende delas.
# Resposta: Enter = todos; n = nenhum; números (ex.: "1 3") ou nomes.
select_upgrades() {
	local n i pick ans cands=()
	[ "$BATCH" = on ] || [ "$DRY_RUN" = on ] || ! [ -t 0 ] && return 0
	for n in "${ORDER[@]}"; do
		[ "${ACTION[$n]}" = upgrade ] && cands+=("$n")
	done
	[ ${#cands[@]} -gt 0 ] || return 0
	echo "Pacotes a atualizar:"
	for i in "${!cands[@]}"; do
		printf '  %d) %s\n' $((i + 1)) "${cands[$i]}"
	done
	printf 'Quais atualizar? (Enter = todos, n = nenhum, ex.: 1 3) '
	read -r ans
	ans=${ans,,}
	case "$ans" in
		"" | todos | all | s | sim | y | yes) return 0 ;;
	esac
	for n in "${cands[@]}"; do ACTION[$n]=skip; done
	if [ "$ans" != n ] && [ "$ans" != nenhum ] && [ "$ans" != none ] && [ "$ans" != no ]; then
		for pick in $ans; do
			if [[ $pick =~ ^[0-9]+$ ]]; then
				[ "$pick" -ge 1 ] && [ "$pick" -le ${#cands[@]} ] || die "Opção inválida: $pick"
				n=${cands[$((pick - 1))]}
			else
				[[ " ${cands[*]} " == *" $pick "* ]] || die "'$pick' não está na lista de atualizações."
				n=$pick
			fi
			ACTION[$n]=upgrade
		done
	fi
	echo
	show_plan
}

# Mostra o plano; PLAN_COUNT recebe o número de ações
show_plan() {
	local n txt clr detail role
	PLAN_COUNT=0
	for n in "${ORDER[@]}"; do
		pkg_label "$n"
		case "${ACTION[$n]}" in
			build)     txt="compilar";  clr=$c_blu; detail=$PKG_LABEL ;;
			upgrade)   txt="atualizar"; clr=$c_red
			           pkg_split "${INST[$n]}"
			           detail="$n  $P_VER-$P_BUILD -> ${I_VER[$n]}-${I_BLD[$n]}"
			           [ -n "${I_SRC[$n]}" ] && detail+=" ${c_gry}(local)${c_off}" ;;
			reinstall) txt="reinstalar"; clr=$c_yel; detail=$PKG_LABEL ;;
			rebuild)   txt="recompilar"; clr=$c_yel
			           detail="$PKG_LABEL  ${c_gry}(depende de ${REBUILD_WHY[$n]})${c_off}" ;;
			bin)       txt="binario";   clr=$c_cyn; detail="$n  (repositório ${BIN[$n]}, via slackpkg)" ;;
			ok)        txt="instalado"; clr=$c_grn
			           detail="$n  ${c_gry}(já instalado: ${INST[$n]}${ALIAS_FROM[$n]:+; pedido como ${ALIAS_FROM[$n]}})${c_off}" ;;
			skip)      txt="mantido";   clr=$c_gry
			           detail="$n  ${c_gry}(${INST[$n]}; atualização disponível não escolhida)${c_off}" ;;
			*) continue ;;
		esac
		role=""
		[ -n "${IS_TARGET[$n]}" ] || [ "${ACTION[$n]}" = rebuild ] || role="  ${c_gry}(dependência)${c_off}"
		case "${ACTION[$n]}" in bin|ok|skip) ;; *) [ -n "${BUILDOPTS[$n]}" ] && role+="  ${c_gry}[${BUILDOPTS[$n]}]${c_off}" ;; esac
		printf '  [%s%-10s%s] %s%s\n' "$clr" "$txt" "$c_off" "$detail" "$role"
		# "instalado" e "mantido" não são ações: não entram na contagem
		case "${ACTION[$n]}" in ok|skip) ;; *) PLAN_COUNT=$((PLAN_COUNT + 1)) ;; esac
	done
}

show_readme_notes() {
	[ ${#README_NOTE[@]} -gt 0 ] || return 0
	echo
	warn "Dependências opcionais ou instruções especiais no README de:"
	printf '         %s\n' $(printf '%s\n' "${README_NOTE[@]}" | sort -u)
	echo "         Confira com: slackdep info PACOTE"
}

check_missing() {
	[ ${#MISSING[@]} -gt 0 ] || return 0
	printf '%sERRO:%s dependências não encontradas na árvore %s nem nos repositórios do slackpkg:\n' \
		"$c_red" "$c_off" "$TREE" >&2
	printf '  %s\n' "${MISSING[@]}" >&2
	cleanup 1
}

#========================================================================
# 5. DOWNLOAD, COMPILAÇÃO E INSTALAÇÃO
#========================================================================

# Escolhe URLs e MD5 conforme a arquitetura (SRC_URLS / SRC_MD5S)
select_sources() {
	local n=$1 dl=${I_DL[$n]} md=${I_MD5[$n]}
	SRC_URLS=(); SRC_MD5S=()
	if [ "$ARCH" = x86_64 ] && [ -n "${I_DL64[$n]}" ]; then
		case "${I_DL64[$n]}" in
			UNSUPPORTED) warn "$n não é suportado em x86_64."; return 1 ;;
			UNTESTED)    warn "$n não foi testado em x86_64 pelo mantenedor." ;;
			*)           dl=${I_DL64[$n]}; md=${I_MD564[$n]} ;;
		esac
	elif [ "$dl" = UNSUPPORTED ]; then
		warn "$n não é suportado em $ARCH."
		return 1
	fi
	read -ra SRC_URLS <<<"$dl"
	read -ra SRC_MD5S <<<"$md"
}

md5_ok() {
	local sum
	[ "$CHECKMD5" = on ] || return 0
	[ -n "$2" ] || return 0      # .info local sem MD5SUM: nada a conferir
	read -r sum _ < <(md5sum "$1")
	[ "$sum" = "$2" ]
}

# Copia o SlackBuild para $BUILDROOT/nome e baixa os fontes (com cache)
prepare_build() {
	local n=$1 src i url file cache
	pkg_dir "$n"
	src=$PKG_DIR
	[ -d "$src" ] || { warn "SlackBuild não encontrado: $src"; return 1; }
	BDIR=$BUILDROOT/$n
	mkdir -p "$BUILDROOT" "$CACHEDIR/sources/$n" ||
		{ warn "Sem permissão de escrita em $BUILDROOT ou $CACHEDIR"; return 1; }
	rm -rf "$BDIR"
	if [ -n "${I_SRC[$n]}" ]; then
		# Repositório local: links simbólicos, para não duplicar fontes
		# grandes que já estão ao lado do SlackBuild
		cp -as "$src" "$BDIR" || return 1
	else
		cp -a "$src" "$BDIR" || return 1
	fi
	if [ -n "${I_SRC[$n]}" ] && [ -z "${I_DL[$n]}${I_DL64[$n]}" ]; then
		return 0       # sem .info: o SlackBuild local cuida dos próprios fontes
	fi
	select_sources "$n" || return 1
	for i in "${!SRC_URLS[@]}"; do
		url=${SRC_URLS[$i]}
		file=${url%%\?*}
		file=${file##*/}
		cache=$CACHEDIR/sources/$n/$file
		if [ -n "${I_SRC[$n]}" ] && [ -e "$BDIR/$file" ]; then
			echo "    Fonte local: $file"
			continue
		fi
		if [ -f "$cache" ] && md5_ok "$cache" "${SRC_MD5S[$i]}"; then
			echo "    Fonte em cache: $file"
		else
			echo "    Baixando $file"
			rm -f "$cache"
			local wopts=(-nv)
			[ -t 1 ] && wopts=(-q --show-progress)
			if ! wget "${wopts[@]}" --tries=3 --timeout=30 "${WGET_OPTS[@]}" -O "$cache.part" "$url"; then
				rm -f "$cache.part"
				warn "Falha ao baixar $url"
				if [ -n "${I_SRC[$n]}" ]; then
					# .info local desatualizado é comum; o SlackBuild pode
					# já ter os fontes ao lado dele
					warn "$n é local: seguindo com os arquivos de ${I_SRC[$n]}"
					continue
				fi
				return 1
			fi
			mv "$cache.part" "$cache"
			if ! md5_ok "$cache" "${SRC_MD5S[$i]}"; then
				mv "$cache" "$cache.bad"
				warn "MD5 não confere para $file (esperado ${SRC_MD5S[$i]}). Arquivo guardado como $cache.bad"
				return 1
			fi
		fi
		ln -sf "$cache" "$BDIR/$file"
	done
}

# Compila; em caso de sucesso BUILT_PKG recebe o caminho do pacote
build_pkg() {
	local n=$1 log marker rc f
	BUILT_PKG=""
	prepare_build "$n" || return 1
	mkdir -p "$OUTPUT" "$LOGDIR" || return 1
	log=$LOGDIR/$n.log
	marker=$TMPDIR/marker-$n
	touch "$marker"
	info "Compilando $n-${I_VER[$n]}  (log: $log)"
	[ -n "${BUILDOPTS[$n]}" ] && echo "    Opções (buildopts): ${BUILDOPTS[$n]}"
	(
		cd "$BDIR" || exit 1
		if [ -n "${BUILDOPTS[$n]}" ]; then
			# Mesmo nível de confiança do slackdep.conf: arquivo do root
			declare -a bopts="(${BUILDOPTS[$n]})"
			export "${bopts[@]}"
		fi
		export OUTPUT MAKEFLAGS="-j$JOBS" TMP="$BUILDROOT/tmp-$n"
		# SlackBuild local mantém a própria tag; os do SBo saem como _SBo
		[ -n "${I_SRC[$n]}" ] || export TAG=_SBo
		bash "./$n.SlackBuild"
	) 2>&1 | tee "$log"
	rc=${PIPESTATUS[0]}
	while read -r f; do
		pkg_split "${f##*/}"
		if [ "$P_NAME" = "$n" ]; then
			BUILT_PKG=$f
			break
		fi
	done < <(find "$OUTPUT" -maxdepth 1 -newer "$marker" -name "$n-*.t?z" -printf '%T@ %p\n' 2>/dev/null |
		sort -rn | cut -d' ' -f2-)
	[ "$KEEP_BUILD" = on ] || rm -rf "$BDIR" "$BUILDROOT/tmp-$n"
	if [ "$rc" -ne 0 ] || [ -z "$BUILT_PKG" ]; then
		warn "Falha ao compilar $n (código $rc). Veja $log"
		return 1
	fi
}

install_built() {
	local n=$1 b old=${INST[$1]} act=${ACTION[$1]}
	if [ -n "${INST[$n]}" ]; then
		upgradepkg --reinstall "$BUILT_PKG" || return 1
	else
		installpkg "$BUILT_PKG" || return 1
		act=install
	fi
	b=${BUILT_PKG##*/}
	INST[$n]=${b%.t[gblx]z}
	[ "$act" = build ] && act=upgrade
	hist_add "$act" "$n" "$old" "${INST[$n]}"
}

execute_plan() {
	local n bins=() reason left built=() rebuilt=() origin tgt
	EXECUTING=1
	hist_begin
	for n in "${ORDER[@]}"; do
		[ "${ACTION[$n]}" = bin ] && bins+=("$n")
	done

	# 1) Binários primeiro: não dependem de nada que vamos compilar
	if [ ${#bins[@]} -gt 0 ]; then
		info "Instalando binários via slackpkg: ${bins[*]}"
		# "nome," = nome exato no slackpkg+ (sem pegar nome-qualquer-coisa)
		# SLACKDEP_NESTED impede o plugin de rotear de novo para o slackdep
		SLACKDEP_NESTED=1 slackpkg -batch=on -default_answer=y install "${bins[@]/%/,}"
		load_installed
		for n in "${bins[@]}"; do
			if [ -z "${INST[$n]}" ]; then
				save_resume
				die "O slackpkg não instalou '$n'. Nada foi compilado. Depois de resolver: slackdep resume"
			fi
			reg_set "$n" dep
			hist_add bin "$n" "" "${INST[$n]}"
			ACTION[$n]=done
		done
	fi

	# 2) Compilações na ordem resolvida
	for n in "${ORDER[@]}"; do
		case "${ACTION[$n]}" in
			build|upgrade|reinstall|rebuild) ;;
			*) continue ;;
		esac
		if build_pkg "$n" && install_built "$n"; then
			# "rebuild" só recompila: o motivo registrado não muda
			if [ "${ACTION[$n]}" != rebuild ]; then
				if [ -n "${IS_TARGET[$n]}" ]; then reason=explicit; else reason=dep; fi
				reg_set "$n" "$reason"
				built+=("$n")
			else
				rebuilt+=("$n")
			fi
			ACTION[$n]=done
		else
			EXIT_CODE=1
			left=()
			for n in "${ORDER[@]}"; do
				case "${ACTION[$n]}" in build|upgrade|reinstall|rebuild) left+=("$n") ;; esac
			done
			warn "Interrompido. Não processados: ${left[*]}"
			save_resume
			EXECUTING=""
			echo "         Depois de corrigir o problema, continue com: slackdep resume"
			return 1
		fi
	done
	EXECUTING=""
	rm -f "$(RESUMEFILE)"
	execute_summary "${bins[@]}" -- "${built[@]}" -- "${rebuilt[@]}"
	echo
	info "Concluído."
}

# Resumo do que foi feito (antes de "Concluído."). Recebe: binários, --,
# instalados, --, recompilados.
execute_summary() {
	local -a bins=() built=() rebuilt=()
	local sec=0 x n origin total
	for x in "$@"; do
		if [ "$x" = -- ]; then sec=$((sec + 1)); continue; fi
		case $sec in 0) bins+=("$x") ;; 1) built+=("$x") ;; 2) rebuilt+=("$x") ;; esac
	done
	total=$(( ${#bins[@]} + ${#built[@]} + ${#rebuilt[@]} ))
	echo
	echo "Resumo:"
	if [ "$total" -eq 0 ]; then
		echo "  Nenhuma ação executada."
		return 0
	fi
	[ ${#bins[@]} -gt 0 ] && echo "  Instalados como binário (slackpkg): ${bins[*]}"
	for n in "${built[@]}"; do
		origin=""; [ -n "${LOCAL_SB[$n]}" ] && origin=" (SlackBuild local)"
		if [ -n "${IS_TARGET[$n]}" ]; then tgt="pedido"; else tgt="dependência"; fi
		printf '  Compilado e instalado: %s %s%s, %s\n' "$n" "${I_VER[$n]}" "$origin" "$tgt"
	done
	for n in "${rebuilt[@]}"; do
		printf '  Recompilado: %s %s\n' "$n" "${I_VER[$n]}"
	done
}

#========================================================================
# 6. COMANDOS
#========================================================================

cmd_trees() {
	local t mark
	for t in $(tree_names); do
		mark=" "
		[ "$t" = "$TREE" ] && mark="*"
		printf '%s %s%-10s%s ramo %-10s %s\n' "$mark" "$c_bld" "$t" "$c_off" "${SBOBRANCH[$t]:-master}" "${SBOREPO[$t]}"
		printf '             %s%s%s\n' "$c_gry" "$(tree_status "$t")" "$c_off"
		if [ "${SBOGPG[$t]}" = on ]; then
			if [ "$CHECKGPG" = on ]; then
				printf '             %sassinatura GPG exigida a cada update%s\n' "$c_gry" "$c_off"
			else
				printf '             %sassinatura GPG não conferida (CHECKGPG=off)%s\n' "$c_gry" "$c_off"
			fi
		fi
	done
	[ "$TREE" = ask ] && echo "(TREE=ask: a árvore é perguntada a cada uso)"
	if [ -n "$LOCALREPO" ]; then
		local_scan
		printf '+ %s%-10s%s %s\n' "$c_bld" "local" "$c_off" "$LOCALREPO"
		printf '             %s%s SlackBuilds, com prioridade sobre a árvore do SBo%s\n' \
			"$c_gry" "${#LOCAL_SB[@]}" "$c_off"
	fi
}

cmd_update() {
	local t list=()
	if [ "$1" = all ]; then
		mapfile -t list < <(tree_names)
	elif [ "$1" = downloaded ]; then
		# Só as árvores já baixadas (usado pelo "slackpkg update")
		for t in $(tree_names); do
			[ -d "$WORKDIR/trees/$t/.git" ] && list+=("$t")
		done
		if [ ${#list[@]} -eq 0 ]; then
			echo "Nenhuma árvore do SBo baixada ainda. Para baixar: slackdep update"
			return
		fi
	else
		[ -n "$1" ] && TREE=$1
		choose_tree
		list=("$TREE")
	fi
	for t in "${list[@]}"; do
		update_tree "$t" || EXIT_CODE=1
	done
	fetch_depfiles
}

cmd_search() {
	local p=${1,,} n found=()
	choose_tree
	load_state
	for n in "${!I_VER[@]}"; do
		if [[ ${n,,} == *"$p"* || ${I_DESC[$n],,} == *"$p"* ]]; then
			found+=("$n")
		fi
	done
	if [ ${#found[@]} -eq 0 ]; then
		echo "Nenhum SlackBuild encontrado para \"$1\" na árvore $TREE."
		EXIT_CODE=20
		return
	fi
	echo "SlackBuilds encontrados para \"$1\" (árvore $TREE):"
	echo
	while read -r n; do
		printf '%s %-34s %s%s%s%s\n' "$(status_box "$n")" "$n-${I_VER[$n]}" "$c_gry" \
			"${I_SRC[$n]:+(local) }" "${I_DESC[$n]}" "$c_off"
	done < <(printf '%s\n' "${found[@]}" | sort)
	echo
	echo "Total: ${#found[@]}"
}

cmd_info() {
	local n dir d
	choose_tree
	load_state
	for n in "$@"; do
		if [ -z "${I_VER[$n]}" ]; then
			if [ -n "${I_DEPFILE[$n]}" ] || [ -n "${D_FILE[$n]}" ]; then
				echo "'$n' não é um SlackBuild, mas tem arquivo .dep:"
				depcheck_one "$n"
				continue
			fi
			warn "'$n' não existe na árvore $TREE. Tente: slackdep search $n"
			EXIT_CODE=20
			continue
		fi
		pkg_dir "$n"
		dir=$PKG_DIR
		echo "${c_bld}$n${c_off} ${I_VER[$n]} (BUILD ${I_BLD[$n]}) — ${I_DESC[$n]}"
		if [ -n "${I_SRC[$n]}" ]; then
			echo "Local:      ${I_SRC[$n]}  (repositório local)"
		else
			echo "Local:      ${I_LOC[$n]}  (árvore $TREE)"
		fi
		printf 'Situação:   %s' "$(status_box "$n")"
		[ -n "${INST[$n]}" ] && printf '  %s' "${INST[$n]}"
		[ -n "${REG_REASON[$n]}" ] && printf '  (slackdep: %s)' "${REG_REASON[$n]}"
		echo
		[ -n "${BUILDOPTS[$n]}" ] && echo "Opções:     ${BUILDOPTS[$n]}  (buildopts)"
		if [ -n "${I_REQ[$n]}" ]; then
			echo "Requer:"
			for d in ${I_REQ[$n]}; do
				if [ "$d" = "%README%" ]; then
					echo "  %README%    (veja o README abaixo)"
				else
					printf '  %s %s\n' "$(status_box "$d")" "$d"
				fi
			done
		else
			echo "Requer:     nada além da instalação completa do Slackware"
		fi
		if [ -r "$dir/$n.info" ]; then
			echo
			echo "${c_bld}--- $n.info ---${c_off}"
			cat "$dir/$n.info"
		fi
		if [ -r "$dir/README" ]; then
			echo
			echo "${c_bld}--- README ---${c_off}"
			cat "$dir/README"
		fi
		echo
	done
}

declare -A TSEEN
print_tree() {
	local n=$1 pre=$2 deps=() d i br next
	read -ra deps <<<"${I_REQ[$n]}"
	for i in "${!deps[@]}"; do
		d=${deps[$i]}
		if [ "$i" -eq $(( ${#deps[@]} - 1 )) ]; then
			br='└── '; next="$pre    "
		else
			br='├── '; next="$pre│   "
		fi
		if [ "$d" = "%README%" ]; then
			printf '%s%s%s%%README%% (opcionais: veja slackdep info %s)%s\n' "$pre" "$br" "$c_gry" "$n" "$c_off"
			continue
		fi
		set_status "$d"
		printf '%s%s%s %s' "$pre" "$br" "$(status_box "$d")" "$d"
		[ -n "${I_VER[$d]}" ] && printf ' %s%s%s' "$c_gry" "${I_VER[$d]}" "$c_off"
		[ -n "${ALIAS_FROM[$d]}" ] && printf ' %s(no SBo: %s)%s' "$c_gry" "${ALIAS_FROM[$d]}" "$c_off"
		[ "$ST_TXT" = binário ] && printf ' %s(%s)%s' "$c_cyn" "${BIN[$d]}" "$c_off"
		if [ -n "${TSEEN[$d]}" ] && [ -n "${I_REQ[$d]}" ]; then
			printf ' %s(ver acima)%s\n' "$c_gry" "$c_off"
			continue
		fi
		echo
		TSEEN[$d]=1
		[ -n "${I_VER[$d]}" ] || continue
		if [ "$DEEP" = on ] || { [ -z "${INST[$d]}" ] && { [ "$USE_BINARY" != on ] || [ -z "${BIN[$d]}" ]; }; }; then
			print_tree "$d" "$next"
		fi
	done
}

cmd_deps() {
	local n=$1
	choose_tree
	load_state
	[ -n "${I_VER[$n]}" ] || die "'$n' não existe na árvore $TREE. Tente: slackdep search $n"
	printf '%s %s%s%s %s\n' "$(status_box "$n")" "$c_bld" "$n" "$c_off" "${I_VER[$n]}"
	if [ -z "${I_REQ[$n]}" ]; then
		echo "    (sem dependências fora da instalação completa do Slackware)"
	else
		print_tree "$n" ""
	fi
	resolve "$n" 1
	echo
	if [ ${#MISSING[@]} -gt 0 ]; then
		warn "Dependências inexistentes na árvore $TREE: ${MISSING[*]}"
	fi
	echo "Ordem de instalação (árvore $TREE):"
	show_plan
	[ "$PLAN_COUNT" -eq 0 ] && echo "  nada a fazer — tudo já está instalado."
	show_readme_notes
}

cmd_rdeps() {
	local n=$1 p d found=()
	choose_tree
	load_state
	for p in "${!I_REQ[@]}"; do
		for d in ${I_REQ[$p]}; do
			[ "$d" = "$n" ] && { found+=("$p"); break; }
		done
	done
	if [ ${#found[@]} -eq 0 ]; then
		echo "Nenhum SlackBuild da árvore $TREE (nem arquivo .dep) depende de '$n'."
		return
	fi
	echo "Dependem diretamente de '$n' (árvore $TREE e arquivos .dep):"
	while read -r p; do
		printf '  %s %s\n' "$(status_box "$p")" "$p"
	done < <(printf '%s\n' "${found[@]}" | sort)
}

cmd_install() {
	local n targets=()
	[ -n "$STATE_LOADED" ] || { choose_tree; load_state; }
	for n in "$@"; do
		if [ "$CMD" != install ] && [ -z "${INST[$n]}" ]; then
			warn "'$n' não está instalado; use: slackdep install $n"
			continue
		fi
		if [ -z "${I_VER[$n]}" ]; then
			if [ -n "${BIN[$n]}" ]; then
				warn "'$n' não está no SBo, mas existe no repositório ${BIN[$n]}: use slackpkg install $n"
			else
				warn "'$n' não existe na árvore $TREE. Tente: slackdep search $n"
			fi
			EXIT_CODE=20
			continue
		fi
		if is_held "$n"; then
			warn "'$n' está na blacklist do slackpkg ($SP_BLACKLIST): ignorado."
			continue
		fi
		targets+=("$n")
	done
	resolve_targets "${targets[@]}"
	check_missing
	upstream_offer
	offer_rebuild_rdeps
	check_missing
	echo "Plano (árvore $TREE):"
	show_plan
	if [ "$PLAN_COUNT" -eq 0 ]; then
		echo "  nada a fazer."
		for n in "$@"; do
			[ "${ACTION[$n]}" = ok ] && echo "  $n já está instalado (${INST[$n]}). Para recompilar: slackdep reinstall $n"
		done
		return
	fi
	show_readme_notes
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	select_upgrades
	echo
	[ "$PLAN_COUNT" -gt 0 ] || { echo "Nada a fazer."; cleanup 0; }
	ask "Prosseguir com $PLAN_COUNT ação(ões)?" s || cleanup 0
	execute_plan
}

# Pacotes _SBo desatualizados (OUTDATED) e fora da árvore (NOTINTREE)
collect_outdated() {
	local n
	OUTDATED=(); NOTINTREE=(); AHEAD=(); HELD=()
	for n in $(printf '%s\n' "${!INST[@]}" | sort); do
		pkg_split "${INST[$n]}"
		is_managed "$n" || continue
		if [ -z "${I_VER[$n]}" ]; then
			NOTINTREE+=("$n")
		elif is_outdated "$n"; then
			if is_held "$n"; then HELD+=("$n"); else OUTDATED+=("$n"); fi
		elif is_ahead "$n"; then
			AHEAD+=("$n")
		fi
	done
}

cmd_check_updates() {
	local n src
	choose_tree
	load_state
	collect_outdated
	if [ ${#OUTDATED[@]} -eq 0 ]; then
		echo "Todos os pacotes _SBo estão em dia com a árvore $TREE ($(cat "$INDEX.rev" 2>/dev/null))."
	else
		echo "Atualizações disponíveis (árvore $TREE):"
		for n in "${OUTDATED[@]}"; do
			pkg_split "${INST[$n]}"
			printf '  %-30s %s-%s -> %s%s-%s%s\n' "$n" "$P_VER" "$P_BUILD" "$c_red" "${I_VER[$n]}" "${I_BLD[$n]}" "$c_off"
			if [ "${CHANGELOG:-on}" = on ]; then
				while IFS= read -r src; do
					printf '      %s%s%s\n' "$c_gry" "$src" "$c_off"
				done < <(pkg_changelog "$n" 5)
			fi
		done
		EXIT_CODE=100
	fi
	if [ ${#HELD[@]} -gt 0 ]; then
		echo
		echo "Retidos pela blacklist do slackpkg ($SP_BLACKLIST):"
		for n in "${HELD[@]}"; do
			pkg_split "${INST[$n]}"
			printf '  %-30s %s-%s  (disponível: %s-%s)\n' "$n" "$P_VER" "$P_BUILD" "${I_VER[$n]}" "${I_BLD[$n]}"
		done
	fi
	if [ ${#AHEAD[@]} -gt 0 ]; then
		echo
		echo "Instalados em versão mais nova que a árvore $TREE (mantidos):"
		for n in "${AHEAD[@]}"; do
			pkg_split "${INST[$n]}"
			src=árvore
			[ -n "${I_SRC[$n]}" ] && src="repositório local"
			printf '  %-30s %s-%s  (%s: %s-%s)\n' "$n" "$P_VER" "$P_BUILD" "$src" "${I_VER[$n]}" "${I_BLD[$n]}"
		done
	fi
	if [ ${#NOTINTREE[@]} -gt 0 ]; then
		echo
		echo "Pacotes _SBo instalados que não existem na árvore $TREE:"
		for n in "${NOTINTREE[@]}"; do
			if [ -n "${BIN[$n]}" ]; then
				printf '  %-30s (agora existe no repositório %s)\n' "$n" "${BIN[$n]}"
			else
				printf '  %s\n' "$n"
			fi
		done
	fi
	self_check quiet
}

cmd_upgrade_all() {
	local n
	choose_tree
	load_state
	collect_outdated
	if [ ${#OUTDATED[@]} -eq 0 ]; then
		echo "Nada a atualizar: pacotes _SBo em dia com a árvore $TREE."
		return
	fi
	resolve_targets "${OUTDATED[@]}"
	check_missing
	upstream_offer
	offer_rebuild_rdeps
	check_missing
	echo "Plano (árvore $TREE):"
	show_plan
	show_readme_notes
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	select_upgrades
	echo
	[ "$PLAN_COUNT" -gt 0 ] || { echo "Nada a fazer."; cleanup 0; }
	ask "Prosseguir com $PLAN_COUNT ação(ões)?" s || cleanup 0
	execute_plan
}

# Marca em RM os órfãos: instalados como dependência pelo slackdep e que
# nenhum pacote instalado (fora de RM) requer. Repete até estabilizar.
declare -A RM
compute_orphans() {
	local changed=1 n p d
	local -A need
	ORPH=()
	while [ "$changed" = 1 ]; do
		changed=0
		need=()
		for p in "${!INST[@]}"; do
			[ -n "${RM[$p]}" ] && continue
			for d in ${I_REQ[$p]}; do need[$d]=1; done
		done
		for n in "${!REG_REASON[@]}"; do
			[ "${REG_REASON[$n]}" = dep ] || continue
			[ -n "${INST[$n]}" ] || continue
			[ -n "${RM[$n]}" ] && continue
			[ -n "${need[$n]}" ] && continue
			RM[$n]=1
			ORPH+=("$n")
			changed=1
		done
	done
}

cmd_remove() {
	local n p d targets=() dependents blocked=0 final=()
	[ -n "$STATE_LOADED" ] || { choose_tree; load_state; }
	for n in "$@"; do
		if [ -z "${INST[$n]}" ]; then
			warn "'$n' não está instalado."
			continue
		fi
		RM[$n]=1
		targets+=("$n")
	done
	if [ ${#targets[@]} -eq 0 ]; then
		EXIT_CODE=20
		return
	fi

	# Quem ainda depende do que vai sair?
	for n in "${targets[@]}"; do
		dependents=()
		for p in "${!INST[@]}"; do
			[ -n "${RM[$p]}" ] && continue
			for d in ${I_REQ[$p]}; do
				[ "$d" = "$n" ] && { dependents+=("$p"); break; }
			done
		done
		if [ ${#dependents[@]} -gt 0 ]; then
			warn "'$n' é dependência de pacotes instalados: ${dependents[*]}"
			blocked=1
		fi
	done
	if [ "$blocked" = 1 ] && [ "$FORCE" != on ] && [ "$DRY_RUN" != on ]; then
		ask "Remover mesmo assim? Esses pacotes podem parar de funcionar." n || cleanup 0
	fi

	echo "Pacotes a remover:"
	for n in "${targets[@]}"; do printf '  %s\n' "${INST[$n]}"; done
	final=("${targets[@]}")

	compute_orphans
	if [ ${#ORPH[@]} -gt 0 ]; then
		echo
		echo "Dependências que ficariam órfãs (instaladas pelo slackdep, ninguém mais usa):"
		for n in "${ORPH[@]}"; do printf '  %s\n' "${INST[$n]}"; done
		if [ "$DRY_RUN" = on ]; then
			echo "(na execução real, a remoção das órfãs é perguntada)"
		elif ask "Remover também as órfãs?" s; then
			final+=("${ORPH[@]}")
		fi
	fi
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	echo
	ask "Remover ${#final[@]} pacote(s)?" s || cleanup 0
	hist_begin
	for n in "${final[@]}"; do
		info "Removendo ${INST[$n]}"
		if removepkg "${INST[$n]}"; then
			hist_add remove "$n" "${INST[$n]}" "" "${REG_REASON[$n]}"
			reg_del "$n"
		else
			EXIT_CODE=1
		fi
	done
}

cmd_orphans() {
	local n
	choose_tree
	load_state
	compute_orphans
	if [ ${#ORPH[@]} -eq 0 ]; then
		echo "Nenhum pacote órfão."
		return
	fi
	echo "Instalados como dependência pelo slackdep e que nenhum pacote instalado requer:"
	for n in $(printf '%s\n' "${ORPH[@]}" | sort); do
		printf '  %s\n' "${INST[$n]}"
	done
	echo
	echo "Para remover: slackdep remove ${ORPH[*]}"
	echo "Atenção: dependências de pacotes binários (fora do SBo) não são conhecidas pelo slackdep."
}

cmd_download() {
	local n
	choose_tree
	load_state
	for n in "$@"; do
		if [ -z "${I_VER[$n]}" ]; then
			warn "'$n' não existe na árvore $TREE."
			EXIT_CODE=20
			continue
		fi
		info "Preparando $n-${I_VER[$n]}"
		if prepare_build "$n"; then
			echo "    Pronto em $BDIR  (rode: cd $BDIR && sh ./$n.SlackBuild)"
		else
			EXIT_CODE=1
		fi
	done
}

cmd_mark() {
	local reason=$1 n
	shift
	case "$reason" in
		dep|dependencia|dependência) reason=dep ;;
		explicit|explicito|explícito) reason=explicit ;;
		*) die "Use: slackdep mark dep|explicit pacote..." ;;
	esac
	load_installed
	load_registry
	for n in "$@"; do
		[ -n "${INST[$n]}" ] || { warn "'$n' não está instalado."; continue; }
		TREE=${REG_TREE[$n]:--}
		unset 'REG_REASON[$n]'
		reg_set "$n" "$reason"
		echo "  $n -> $reason"
	done
}

cmd_clean_cache() {
	local d
	if [ "$1" = old ]; then
		clean_cache_old
		return
	fi
	echo "Espaço ocupado:"
	for d in "$CACHEDIR/sources" "$OUTPUT" "$BUILDROOT"; do
		[ -e "$d" ] && du -sh "$d"
	done
	ask "Apagar fontes baixadas, pacotes gerados e diretórios de build?" n || cleanup 0
	rm -rf "$CACHEDIR/sources" "$BUILDROOT"
	[ -d "$OUTPUT" ] && find "$OUTPUT" -maxdepth 1 -name '*.t?z' -delete
	info "Cache limpo."
}

#------------------------------------------------------------------------
# depcheck / depfix — dependências declaradas em arquivos .dep
#

# Mostra as dependências do .dep de um pacote; ausentes vão para DEP_MISSING
depcheck_one() {
	local n=$1 d f=${I_DEPFILE[$1]:-${D_FILE[$1]}}
	printf '%s%s%s' "$c_bld" "${INST[$n]:-$n}" "$c_off"
	[ -n "${INST[$n]}" ] || printf '  %s(não instalado)%s' "$c_gry" "$c_off"
	printf '\n  %s%s%s\n' "$c_gry" "$f" "$c_off"
	if [ -z "${D_REQ[$n]}" ]; then
		echo "  (arquivo .dep vazio)"
		return 0
	fi
	for d in ${D_REQ[$n]}; do
		canon_dep "$d"
		d=${CANON[$d]}
		printf '  %s %s' "$(status_box "$d")" "$d"
		[ -n "${ALIAS_FROM[$d]}" ] && printf ' %s(no .dep: %s)%s' "$c_gry" "${ALIAS_FROM[$d]}" "$c_off"
		if [ -z "${INST[$d]}" ]; then
			if [ "$USE_BINARY" = on ] && [ -n "${BIN[$d]}" ]; then
				printf ' %s(repositório %s)%s' "$c_cyn" "${BIN[$d]}" "$c_off"
			elif [ -n "${I_VER[$d]}" ]; then
				printf ' %s(SBo %s)%s' "$c_gry" "${I_VER[$d]}" "$c_off"
			fi
			DEP_MISSING[$d]+="${DEP_MISSING[$d]:+, }$n"
		fi
		echo
	done
}

# Lista de pacotes a conferir: os pedidos, ou todos os instalados com .dep
depcheck_list() {
	local n
	DEP_PKGS=()
	if [ $# -gt 0 ]; then
		for n in "$@"; do
			if [ -z "${D_FILE[$n]}" ]; then
				warn "Nenhum arquivo .dep encontrado para '$n'."
				EXIT_CODE=20
				continue
			fi
			DEP_PKGS+=("$n")
		done
	else
		for n in $(printf '%s\n' "${!D_FILE[@]}" | sort); do
			[ -n "${INST[$n]}" ] && DEP_PKGS+=("$n")
		done
	fi
}

depcheck_report() {
	local n
	DEP_MISSING=()
	depcheck_list "$@"
	if [ ${#DEP_PKGS[@]} -eq 0 ]; then
		[ $# -gt 0 ] && return 0
		echo "Nenhum pacote instalado tem arquivo .dep. Procurei em:"
		printf '  %s\n' "${DEP_DIRS[@]}"
		echo "Defina DEPDIRS em $CONFFILE ou rode \"slackdep update\" para baixar os"
		echo ".dep dos repositórios do slackpkg+."
		return 0
	fi
	for n in "${DEP_PKGS[@]}"; do
		depcheck_one "$n"
		echo
	done
}

cmd_depcheck() {
	local d
	choose_tree
	load_state
	depcheck_report "$@"
	[ ${#DEP_PKGS[@]} -gt 0 ] || return 0
	if [ ${#DEP_MISSING[@]} -eq 0 ]; then
		echo "Todas as dependências declaradas nos .dep estão instaladas."
		return
	fi
	echo "Dependências ausentes:"
	for d in $(printf '%s\n' "${!DEP_MISSING[@]}" | sort); do
		printf '  %-30s %s(requerido por %s)%s\n' "$d" "$c_gry" "${DEP_MISSING[$d]}" "$c_off"
	done
	echo
	echo "Para instalar: slackdep depfix${*:+ $*}"
	EXIT_CODE=100
}

cmd_depfix() {
	local d
	choose_tree
	load_state
	depcheck_report "$@" > /dev/null
	if [ ${#DEP_MISSING[@]} -eq 0 ]; then
		echo "Nada a fazer: nenhuma dependência de arquivo .dep está ausente."
		return
	fi
	for d in $(printf '%s\n' "${!DEP_MISSING[@]}" | sort); do
		resolve "$d" 0 "${DEP_MISSING[$d]}"
	done
	check_missing
	echo "Plano (dependências de arquivos .dep, árvore $TREE):"
	show_plan
	show_readme_notes
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	select_upgrades
	echo
	[ "$PLAN_COUNT" -gt 0 ] || { echo "Nada a fazer."; cleanup 0; }
	ask "Prosseguir com $PLAN_COUNT ação(ões)?" s || cleanup 0
	execute_plan
}

#------------------------------------------------------------------------
# check-libs — bibliotecas compartilhadas ausentes
#
# Depois de um "slackpkg upgrade-all" (principalmente no -current) uma
# biblioteca do sistema pode mudar de soname e deixar pacotes compilados
# do SBo apontando para um arquivo que não existe mais. Este comando roda
# o ldd nos executáveis e bibliotecas de cada pacote e aponta o que ficou
# "not found".

# Imprime "arquivo<TAB>biblioteca" para cada dependência não resolvida
pkg_broken_libs() {
	local log=$ROOT/var/log/packages/$1 f magic lib cands=()
	local -A own
	while IFS= read -r f; do
		case "$f" in */|install/*|./) continue ;; esac
		own[${f##*/}]=1
		case "/$f" in
			*/bin/*|*/sbin/*|*/lib/*|*/lib64/*|*/libexec/*|/opt/*) ;;
			*) continue ;;
		esac
		f=$ROOT/$f
		[ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ] || continue
		[ -x "$f" ] || [[ ${f##*/} == *.so* ]] || continue
		cands+=("$f")
	done < <(sed '1,/^FILE LIST:/d' "$log")
	for f in "${cands[@]}"; do
		# Só ELF: os 4 primeiros bytes são \177ELF
		magic=""
		IFS= read -r -N4 magic < "$f" 2>/dev/null
		[ "$magic" = $'\177ELF' ] || continue
		while read -r lib; do
			# Biblioteca que o próprio pacote traz (achada por wrapper/rpath)
			[ -n "${own[$lib]}" ] && continue
			printf '%s\t%s\n' "$f" "$lib"
		done < <(ldd "$f" 2>/dev/null | awk '/=> not found/ { print $1 }' | sort -u)
	done
}

# Lista os registros de pacote (em $1, um diretório de logs) que trazem a
# biblioteca $2: o próprio arquivo ou um nome que comece por "$2." — o link
# do soname (libfoo.so.1) costuma ser criado pelo doinst.sh e não aparece
# no FILE LIST, só o arquivo real (libfoo.so.1.2.3).
logs_with_lib() {
	local dir=$1 lib=$2 f
	[ -d "$dir" ] || return 0
	grep -rlF -- "/$lib" "$dir/" 2>/dev/null | while IFS= read -r f; do
		awk -v lib="$lib" '
			{ n = split($0, p, "/"); b = p[n] }
			b == lib || index(b, lib ".") == 1 { found = 1; exit }
			END { exit !found }' "$f" && echo "$f"
	done
}

# Classifica a biblioteca ausente $2 do pacote instalado $1 (nome completo).
# Preenche LIB_CLASS e LIB_NOTE:
#   rebuild  a biblioteca saiu do sistema depois que o pacote foi instalado
#            (mudou de soname ou a dependência foi removida): recompilar resolve
#   stays    o pacote já foi compilado/instalado quando ela não existia mais
#            (ou nunca existiu aqui): recompilar não muda nada. Em geral é um
#            plugin opcional ou um binário pronto empacotado pelo SlackBuild
#   path     ela está instalada, mas fora do caminho do ldconfig
lib_classify() {
	local pkg=$1 lib=$2 f t best=0 bp="" b inst
	if [ -z "${LIBHERE[$lib]+x}" ]; then
		f=$(logs_with_lib "$ROOT/var/log/packages" "$lib" | head -n1)
		LIBHERE[$lib]=${f##*/}
		while IFS= read -r f; do
			t=$(stat -c %Y "$f" 2>/dev/null) || continue
			[ "$t" -gt "$best" ] && { best=$t; bp=${f##*/}; }
		done < <(logs_with_lib "$ROOT/var/log/removed_packages" "$lib")
		LIBGONE_T[$lib]=$best LIBGONE_P[$lib]=$bp
	fi
	if [ -n "${LIBHERE[$lib]}" ]; then
		LIB_CLASS=path
		LIB_NOTE="existe em ${LIBHERE[$lib]}, fora do caminho do ldconfig"
		return
	fi
	inst=$(stat -c %Y "$ROOT/var/log/packages/$pkg" 2>/dev/null || echo 0)
	if [ "${LIBGONE_T[$lib]}" -gt "$inst" ]; then
		LIB_CLASS=rebuild
		b=${LIBGONE_P[$lib]}; b=${b%-upgraded-*}; b=${b%-removed-*}
		if [ -n "${INST[${b%-*-*-*}]}" ]; then
			LIB_NOTE="${b%-*-*-*} mudou de versão (era $b)"
		else
			LIB_NOTE="vinha de $b, que foi removido"
		fi
	else
		LIB_CLASS=stays
		if [ -n "${LIBGONE_P[$lib]}" ]; then
			b=${LIBGONE_P[$lib]}; b=${b%-upgraded-*}; b=${b%-removed-*}
			LIB_NOTE="instalado depois que $b saiu: recompilar não resolve"
		else
			LIB_NOTE="nunca esteve no sistema: opcional ou binário pronto"
		fi
	fi
}

# CHECKLIBS_IGNORE: "pacote", "biblioteca" ou "pacote:biblioteca" (globs)
lib_ignored() {
	local e
	for e in $CHECKLIBS_IGNORE; do
		if [[ $e == *:* ]]; then
			# shellcheck disable=SC2053
			[[ $1 == ${e%%:*} && $2 == ${e#*:} ]] && return 0
		else
			# shellcheck disable=SC2053
			[[ $1 == $e || $2 == $e ]] && return 0
		fi
	done
	return 1
}

# Procura quem pode fornecer cada biblioteca ausente ($@). Preenche LIB_PROV:
#   "bin REPO NOME"  pacote binário de um repositório do slackpkg/slackpkg+,
#                    achado nas listas de arquivos do "slackpkg update"
#   "sbo NOME"       SlackBuild cujo nome bate com o da biblioteca (palpite:
#                    o SBo não publica lista de arquivos)
lib_providers() {
	local libs lib f repo out stem s c
	local dir=${SP_WORKDIR:-/var/lib/slackpkg} files=()
	[ $# -gt 0 ] || return 0
	libs=$(printf '%s\n' "$@")
	# Oficial primeiro (slackware64, patches, extra), depois slackpkg+; testing por último
	for f in "$dir"/*-filelist.gz; do
		case "${f##*/}" in SLACKPKGPLUS_*|testing-*) ;; *) [ -r "$f" ] && files+=("$f") ;; esac
	done
	for f in "$dir"/SLACKPKGPLUS_*-filelist.gz "$dir"/testing-filelist.gz; do
		[ -r "$f" ] && files+=("$f")
	done
	for f in "${files[@]}"; do
		repo=${f##*/}; repo=${repo%-filelist.gz}; repo=${repo#SLACKPKGPLUS_}
		# Cada linha: ./caminho/pacote.txz arquivo1 arquivo2 ...
		out=$(zcat "$f" 2>/dev/null | awk -v libs="$libs" '
			BEGIN { n = split(libs, L, "\n") }
			{
				for (i = 2; i <= NF; i++) {
					k = split($i, p, "/"); b = p[k]
					if (b !~ /\.so/) continue
					for (j = 1; j <= n; j++)
						if (!(L[j] in done) && (b == L[j] || index(b, L[j] ".") == 1)) {
							k = split($1, q, "/"); pk = q[k]
							sub(/\.t[gblx]z$/, "", pk); sub(/-[^-]*-[^-]*-[^-]*$/, "", pk)
							print L[j] "\t" pk; done[L[j]] = 1
						}
				}
			}')
		while IFS=$'\t' read -r lib s; do
			[ -n "$lib" ] && [ -z "${LIB_PROV[$lib]}" ] && LIB_PROV[$lib]="bin $repo $s"
		done <<<"$out"
	done
	# Palpite no SBo pelo nome: libwebkit2gtk-4.1.so.0 -> webkit2gtk-4.1,
	# webkit2gtk4.1, libwebkit2gtk-4.1, webkit2gtk
	sbo_index_quiet || return 0
	for lib in "$@"; do
		[ -z "${LIB_PROV[$lib]}" ] || continue
		stem=${lib%%.so*}; s=${stem#lib}
		for c in "$s" "${s//-/}" "$stem" "${s%-[0-9]*}" "${s,,}" "${s//_/-}"; do
			[ -n "$c" ] || continue
			if [ -n "${I_VER[$c]}" ] || [ -n "${LOCAL_SB[$c]}" ]; then
				LIB_PROV[$lib]="sbo $c"
				break
			fi
		done
	done
}

# Carrega o índice do SBo, se já baixado, sem morrer nem perguntar
sbo_index_quiet() {
	local t=$TREE
	[ -n "$t" ] && [ "$t" != ask ] && [ "$t" != auto ] || t=$(slackware_tree)
	[ -n "$t" ] && [ -r "$WORKDIR/index/$t" ] || return 1
	TREE=$t TREEDIR=$WORKDIR/trees/$t INDEX=$WORKDIR/index/$t
	[ ${#I_VER[@]} -gt 0 ] || load_index
}

cmd_check_libs() {
	local n out f lib list=() i=0 shown ignored=0 found=0
	local rebuild=() rebuild_bin=() stays=() path=() p bins=() sbos=() noprov=()
	local -A has stays_libs
	load_installed
	load_registry
	local_scan
	if [ "$1" = all ]; then
		mapfile -t list < <(printf '%s\n' "${!INST[@]}" | sort)
	elif [ $# -gt 0 ]; then
		for n in "$@"; do
			[ -n "${INST[$n]}" ] && list+=("$n") || { warn "'$n' não está instalado."; EXIT_CODE=20; }
		done
	else
		for n in $(printf '%s\n' "${!INST[@]}" | sort); do
			is_sbo_installed "$n" && list+=("$n")
		done
	fi
	[ ${#list[@]} -gt 0 ] || { echo "Nenhum pacote a verificar."; return; }
	echo "Verificando bibliotecas de ${#list[@]} pacote(s)..."
	for n in "${list[@]}"; do
		i=$((i + 1))
		[ -t 2 ] && printf '\r\e[K  %d/%d %s' "$i" "${#list[@]}" "$n" >&2
		out=$(pkg_broken_libs "${INST[$n]}")
		[ -n "$out" ] || continue
		shown=""
		has=()
		while IFS=$'\t' read -r f lib; do
			if lib_ignored "$n" "$lib"; then
				ignored=$((ignored + 1))
				continue
			fi
			lib_classify "${INST[$n]}" "$lib"
			has[$LIB_CLASS]=1
			[ "$LIB_CLASS" = stays ] && [[ " ${stays_libs[$lib]} " != *" $n "* ]] &&
				stays_libs[$lib]+="${stays_libs[$lib]:+ }$n"
			if [ -z "$shown" ]; then
				[ -t 2 ] && printf '\r\e[K' >&2
				echo "${c_bld}${INST[$n]}${c_off}"
				shown=1
			fi
			printf '  %s  %s->%s %s%s%s  %s(%s)%s\n' "$f" "$c_gry" "$c_off" \
				"$c_red" "$lib" "$c_off" "$c_gry" "$LIB_NOTE" "$c_off"
		done <<<"$out"
		[ -n "$shown" ] || continue
		found=1
		if [ -n "${has[rebuild]}" ]; then
			is_sbo_installed "$n" && rebuild+=("$n") || rebuild_bin+=("$n")
		fi
		[ -n "${has[stays]}" ] && stays+=("$n")
		[ -n "${has[path]}" ] && path+=("$n")
	done
	[ -t 2 ] && printf '\r\e[K' >&2
	if [ "$found" = 0 ]; then
		echo "Nenhuma biblioteca ausente."
		[ "$ignored" -gt 0 ] && echo "($ignored ignorada(s) por CHECKLIBS_IGNORE)"
		return
	fi
	echo
	if [ ${#rebuild[@]} -gt 0 ]; then
		echo "Bibliotecas que saíram do sistema depois da instalação. Recompilar resolve:"
		echo "  slackdep reinstall ${rebuild[*]}"
	fi
	if [ ${#rebuild_bin[@]} -gt 0 ]; then
		echo "Pacotes fora do SBo afetados (reinstale a versão nova pelo slackpkg):"
		echo "  ${rebuild_bin[*]}"
	fi
	if [ ${#path[@]} -gt 0 ]; then
		echo "Bibliotecas instaladas fora do caminho do ldconfig (confira /etc/ld.so.conf e rode ldconfig):"
		echo "  ${path[*]}"
	fi
	if [ ${#stays[@]} -gt 0 ]; then
		echo "Recompilar NÃO resolve (o pacote já foi instalado sem a biblioteca;"
		echo "em geral um plugin opcional ou um binário pronto que o SlackBuild empacota):"
		echo "  ${stays[*]}"
		echo
		echo "Quem pode fornecer as bibliotecas (instale só se precisar do recurso):"
		lib_providers $(printf '%s\n' "${!stays_libs[@]}" | sort)
		for lib in $(printf '%s\n' "${!stays_libs[@]}" | sort); do
			read -r -a p <<<"${LIB_PROV[$lib]}"
			case "${p[0]}" in
				bin) printf '  %-28s %s(%s)%s  %s%s%s, binário no repositório %s\n' "$lib" "$c_gry" "${stays_libs[$lib]}" "$c_off" "$c_grn" "${p[2]}" "$c_off" "${p[1]}"
				     [[ " ${bins[*]} " == *" ${p[2]} "* ]] || bins+=("${p[2]}") ;;
				sbo) printf '  %-28s %s(%s)%s  %s%s%s, SlackBuild do SBo (palpite pelo nome)\n' "$lib" "$c_gry" "${stays_libs[$lib]}" "$c_off" "$c_yel" "${p[1]}" "$c_off"
				     [[ " ${sbos[*]} " == *" ${p[1]} "* ]] || sbos+=("${p[1]}") ;;
				*)   printf '  %-28s %s(%s)%s  não encontrada nos repositórios do slackpkg nem no SBo\n' "$lib" "$c_gry" "${stays_libs[$lib]}" "$c_off"
				     noprov+=("$lib") ;;
			esac
		done
		[ ${#bins[@]} -gt 0 ] && echo "  slackpkg install ${bins[*]}"
		[ ${#sbos[@]} -gt 0 ] && echo "  slackdep install ${sbos[*]}   (confira com: slackdep info ${sbos[0]})"
		[ ${#noprov[@]} -gt 0 ] && [ ! -e "${SP_WORKDIR:-/var/lib/slackpkg}/slackware64-filelist.gz" ] &&
			echo "  (sem as listas de arquivos do slackpkg; rode \"slackpkg update\" para buscar nos binários)"
		echo "Ou silencie o aviso com CHECKLIBS_IGNORE em slackdep.conf (ex.: \"${stays[0]}\")."
	fi
	[ "$ignored" -gt 0 ] && echo "($ignored ignorada(s) por CHECKLIBS_IGNORE)"
	EXIT_CODE=100
}

#------------------------------------------------------------------------
# Histórico de transações e "undo"
#
# $WORKDIR/history: uma linha por pacote alterado,
#   data|transação|comando|ação|nome|pacote antigo|pacote novo|motivo
# Cada execução que altera o sistema é uma transação. "undo" desfaz a
# última usando os pacotes guardados em $OUTPUT.

HISTFILE_SD() { echo "$WORKDIR/history"; }

hist_begin() { TXID=${TXID:-$(date +%Y%m%d%H%M%S)-$$}; }

# hist_add ação nome antigo novo [motivo]
hist_add() {
	hist_begin
	printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$(date '+%F %H:%M')" "$TXID" "$CMD" "$1" "$2" "$3" "$4" "$5" \
		>> "$(HISTFILE_SD)" 2>/dev/null
}

# Última transação que ainda pode ser desfeita (LAST_TX); 1 se não houver
last_tx() {
	local d tx cmd act name rest
	local -A undone
	LAST_TX=""
	[ -r "$(HISTFILE_SD)" ] || return 1
	while IFS='|' read -r d tx cmd act name rest; do
		[ "$act" = undone ] && undone[$name]=1
	done < "$(HISTFILE_SD)"
	while IFS='|' read -r d tx cmd act name rest; do
		[ "$cmd" = undo ] && continue
		[ -n "${undone[$tx]}" ] && continue
		LAST_TX=$tx
	done < "$(HISTFILE_SD)"
	[ -n "$LAST_TX" ]
}

# slackdep history [N|pacote] — últimas N transações (padrão 10) ou as de um pacote
cmd_history() {
	local arg=$1 max=10 filter="" d tx cmd act name old new reason prev="" txt
	local -A undone show
	local order=()
	[ -r "$(HISTFILE_SD)" ] || { echo "Histórico vazio."; return; }
	if [[ $arg =~ ^[0-9]+$ ]]; then max=$arg; elif [ -n "$arg" ]; then filter=$arg; max=100000; fi
	while IFS='|' read -r d tx cmd act name old new reason; do
		if [ "$act" = undone ]; then undone[$name]=1; continue; fi
		[ -n "$filter" ] && [ "$name" != "$filter" ] && continue
		[ -n "${show[$tx]}" ] || order+=("$tx")
		show[$tx]=1
	done < "$(HISTFILE_SD)"
	[ ${#order[@]} -gt 0 ] || { echo "Nada no histórico${filter:+ para '$filter'}."; return; }
	show=()
	local start=$(( ${#order[@]} - max ))
	[ "$start" -lt 0 ] && start=0
	for tx in "${order[@]:$start}"; do show[$tx]=1; done
	while IFS='|' read -r d tx cmd act name old new reason; do
		[ "$act" = undone ] && continue
		[ -n "${show[$tx]}" ] || continue
		[ -n "$filter" ] && [ "$name" != "$filter" ] && continue
		if [ "$tx" != "$prev" ]; then
			[ -n "$prev" ] && echo
			printf '%s%s  slackdep %s%s%s\n' "$c_bld" "$d" "$cmd" "$c_off" "${undone[$tx]:+  ${c_yel}(desfeita)${c_off}}"
			prev=$tx
		fi
		case "$act" in
			install)   txt="instalado   $new" ;;
			bin)       txt="binário     $new" ;;
			upgrade)   txt="atualizado  $old -> $new" ;;
			reinstall) txt="reinstalado $new" ;;
			rebuild)   txt="recompilado $new" ;;
			remove)    txt="removido    $old" ;;
			restore)   txt="restaurado  $new" ;;
			*)         txt="$act $old $new" ;;
		esac
		echo "    $txt"
	done < "$(HISTFILE_SD)"
}

# Arquivo de pacote guardado em $OUTPUT para um nome completo (PKG_FILE)
cached_pkg() {
	local f
	PKG_FILE=""
	for f in "$OUTPUT/$1".t[gblx]z; do
		[ -f "$f" ] && { PKG_FILE=$f; return 0; }
	done
	return 1
}

# slackdep undo — desfaz a última transação
cmd_undo() {
	local d tx cmd act name old new reason i target
	local lines=() steps=() skipped=0
	load_installed
	load_registry
	if ! last_tx; then
		echo "Nada a desfazer."
		return
	fi
	target=$LAST_TX
	while IFS= read -r d; do lines+=("$d"); done < <(grep -F "|$target|" "$(HISTFILE_SD)")
	IFS='|' read -r d tx cmd _ <<<"${lines[0]}"
	echo "Desfazendo a transação de $d (slackdep $cmd):"
	# Em ordem inversa: quem depende sai antes da dependência
	for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
		IFS='|' read -r d tx cmd act name old new reason <<<"${lines[$i]}"
		case "$act" in
			install|bin)
				if [ "${INST[$name]}" = "$new" ]; then
					steps+=("rm|$name|$new||")
					printf '  [%sremover   %s] %s\n' "$c_red" "$c_off" "$new"
				else
					skipped=1; printf '  [%signorado   %s] %s não está mais como foi instalado\n' "$c_gry" "$c_off" "$name"
				fi ;;
			upgrade|reinstall|rebuild)
				if [ "$old" = "$new" ]; then
					printf '  [%signorado   %s] %s foi só recompilado (mesma versão)\n' "$c_gry" "$c_off" "$name"
				elif [ "${INST[$name]}" != "$new" ]; then
					skipped=1; printf '  [%signorado   %s] %s não está mais na versão %s\n' "$c_gry" "$c_off" "$name" "$new"
				elif cached_pkg "$old"; then
					steps+=("up|$name|$old|$PKG_FILE|")
					printf '  [%svoltar    %s] %s -> %s\n' "$c_yel" "$c_off" "$new" "$old"
				else
					skipped=1; printf '  [%simpossível%s] %s: o pacote %s não está em %s\n' "$c_red" "$c_off" "$name" "$old" "$OUTPUT"
				fi ;;
			remove)
				if [ -n "${INST[$name]}" ]; then
					printf '  [%signorado   %s] %s já está instalado de novo\n' "$c_gry" "$c_off" "$name"
				elif cached_pkg "$old"; then
					steps+=("in|$name|$old|$PKG_FILE|$reason")
					printf '  [%sreinstalar%s] %s\n' "$c_blu" "$c_off" "$old"
				else
					skipped=1; printf '  [%simpossível%s] %s: o pacote %s não está em %s\n' "$c_red" "$c_off" "$name" "$old" "$OUTPUT"
				fi ;;
		esac
	done
	if [ ${#steps[@]} -eq 0 ]; then
		echo "  nada pode ser desfeito nesta transação."
		return
	fi
	[ "$skipped" = 1 ] && warn "Parte da transação não pode ser desfeita; o restante segue."
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	echo
	ask "Desfazer ${#steps[@]} ação(ões)?" n || cleanup 0
	CMD=undo
	TXID=""
	for d in "${steps[@]}"; do
		IFS='|' read -r act name new old reason <<<"$d"
		case "$act" in
			rm) if removepkg "$new"; then reg_del "$name"; hist_add remove "$name" "$new" ""; else EXIT_CODE=1; fi ;;
			up) if upgradepkg --reinstall "$old"; then hist_add restore "$name" "${INST[$name]}" "$new"; else EXIT_CODE=1; fi ;;
			in) if installpkg "$old"; then
					TREE=${TREE:--}
					[ -n "$reason" ] && reg_set "$name" "$reason"
					hist_add restore "$name" "" "$new"
				else EXIT_CODE=1; fi ;;
		esac
	done
	hist_add undone "$target" "" ""
	info "Transação desfeita."
}

# clean-cache old — limpa só o que não serve mais: pacotes gerados que não
# estão instalados (preservando os que o "undo" ainda usaria), fontes de
# pacotes desinstalados ou de versões antigas, e restos de compilação.
clean_cache_old() {
	local f b n d url del=() line
	local -A keep want
	choose_tree
	load_state
	for n in "${!INST[@]}"; do keep[${INST[$n]}]=1; done
	if last_tx; then
		while IFS='|' read -r _ _ _ _ _ b d _; do
			[ -n "$b" ] && keep[$b]=1
			[ -n "$d" ] && keep[$d]=1
		done < <(grep -F "|$LAST_TX|" "$(HISTFILE_SD)")
	fi
	for f in "$OUTPUT"/*.t[gblx]z; do
		[ -f "$f" ] || continue
		b=${f##*/}
		[ -n "${keep[${b%.t[gblx]z}]}" ] || del+=("$f")
	done
	for d in "$CACHEDIR"/sources/*/; do
		[ -d "$d" ] || continue
		d=${d%/}
		n=${d##*/}
		if [ -z "${INST[$n]}" ]; then
			del+=("$d")
			continue
		fi
		want=()
		for url in ${I_DL[$n]} ${I_DL64[$n]}; do
			b=${url%%\?*}
			want[${b##*/}]=1
		done
		for f in "$d"/*; do
			[ -e "$f" ] || continue
			[ -n "${want[${f##*/}]}" ] || del+=("$f")
		done
	done
	for f in "$BUILDROOT"/*; do
		[ -e "$f" ] && del+=("$f")
	done
	if [ ${#del[@]} -eq 0 ]; then
		echo "Nada a limpar: o cache só tem o que está em uso."
		return
	fi
	echo "Itens sem uso (pacotes não instalados, fontes antigos, restos de compilação):"
	du -sh "${del[@]}" 2>/dev/null | sed 's/^/  /'
	line=$(du -sch "${del[@]}" 2>/dev/null | tail -n1)
	echo "Total: ${line%%[[:space:]]*}"
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	ask "Apagar esses ${#del[@]} item(ns)?" n || cleanup 0
	rm -rf "${del[@]}"
	info "Cache limpo."
}

#------------------------------------------------------------------------
# Assinatura GPG da árvore
#
# Com CHECKGPG=on (padrão: o CHECKGPG do slackpkg.conf), as árvores marcadas
# em SBOGPG só são atualizadas se o commit baixado tiver assinatura GPG
# válida, de uma chave presente no chaveiro do root. A árvore oficial 15.0
# tem os commits assinados; a do Ponce (-current) não é assinada.

# tree_sig dir ref — SIG_STATUS (formato %G? do git), SIG_WHO e SIG_KEY
tree_sig() {
	SIG_STATUS="" SIG_WHO="" SIG_KEY=""
	IFS='|' read -r SIG_STATUS SIG_WHO SIG_KEY < <(
		git -c safe.directory="$1" -C "$1" log -1 --format='%G?|%GS|%GK' "$2" 2>/dev/null)
}

# tree_gpg_ok árvore dir ref — 0 se pode usar o commit
tree_gpg_ok() {
	local t=$1
	[ "$CHECKGPG" = on ] && [ "${SBOGPG[$t]}" = on ] || return 0
	command -v gpg >/dev/null 2>&1 || { warn "gpg não encontrado: não é possível conferir a assinatura de '$t'."; return 1; }
	tree_sig "$2" "$3"
	case "$SIG_STATUS" in
		G|U)
			echo "    Assinatura GPG válida: $SIG_WHO (chave $SIG_KEY)"
			return 0 ;;
		E)
			warn "Árvore '$t': o commit é assinado pela chave $SIG_KEY, que não está no chaveiro."
			echo "         Importe a chave (gpg --recv-keys $SIG_KEY) ou use -checkgpg=off." >&2
			return 1 ;;
		N|'')
			warn "Árvore '$t': o commit baixado NÃO tem assinatura GPG (SBOGPG['$t']=on)."
			return 1 ;;
		*)
			warn "Árvore '$t': assinatura GPG INVÁLIDA (estado $SIG_STATUS, chave $SIG_KEY)."
			return 1 ;;
	esac
}

#------------------------------------------------------------------------
# Templates do slackpkg
#
# O "slackpkg generate-template" só grava no template os pacotes que estão
# na lista de pacotes do slackpkg, então os SlackBuilds ficam de fora. O
# slackdep completa o mesmo arquivo com eles e, na volta, instala (com as
# dependências) ou remove os SlackBuilds de um template. O plugin chama
# estes comandos ao final dos comandos *-template do slackpkg.

template_file() {
	TEMPLATE_FILE=${SLACKPKG_TEMPLATEDIR:-$SP_CONFDIR/templates}/${1%.template}.template
}

# Imprime os nomes de pacote de um template, seguindo "#include outro"
template_names() {
	local f=$1 depth=${2:-0} line inc
	[ -r "$f" ] || return 0
	while IFS= read -r line; do
		case "$line" in
			'#include '*)
				inc=${line#\#include }
				inc=${inc%%[[:space:]]*}
				[ "$depth" -lt 5 ] && template_names "${f%/*}/${inc%.template}.template" $((depth + 1))
			;;
			''|\#*) ;;
			*) echo "${line%%[[:space:]]*}" ;;
		esac
	done < "$f"
}

# Acrescenta ao template os SlackBuilds instalados (SBo e repositório local)
# que não são dependência: as dependências são resolvidas na instalação.
cmd_generate_template() {
	local n add=() name
	local -A have
	template_file "$1"
	load_installed
	local_scan
	USE_BINARY=on load_binaries
	load_registry
	while read -r name; do have[$name]=1; done < <(template_names "$TEMPLATE_FILE")
	for n in $(printf '%s\n' "${!INST[@]}" | sort); do
		is_sbo_installed "$n" || continue
		[ -n "${BIN[$n]}" ] && continue            # o slackpkg já cuida
		[ "${REG_REASON[$n]}" = dep ] && continue
		[ -n "${have[$n]}" ] && continue
		add+=("$n")
	done
	if [ ${#add[@]} -eq 0 ]; then
		echo "slackdep: nenhum SlackBuild a acrescentar ao template ${TEMPLATE_FILE##*/}."
		return
	fi
	if [ "$DRY_RUN" = on ]; then
		echo "slackdep: acrescentaria a ${TEMPLATE_FILE##*/}: ${add[*]}"
		dry_run_end
		return
	fi
	mkdir -p "${TEMPLATE_FILE%/*}" 2>/dev/null
	{
		grep -qs '^# slackdep:' "$TEMPLATE_FILE" ||
			echo "# slackdep: SlackBuilds (SBo e repositório local); instalados com as dependências pelo install-template"
		printf '%s\n' "${add[@]}"
	} >> "$TEMPLATE_FILE" 2>/dev/null || die "Sem permissão de escrita em $TEMPLATE_FILE"
	echo "slackdep: ${#add[@]} SlackBuild(s) acrescentado(s) a ${TEMPLATE_FILE##*/}: ${add[*]}"
}

cmd_install_template() {
	local n targets=()
	template_file "$1"
	[ -r "$TEMPLATE_FILE" ] || die "Template não encontrado: $TEMPLATE_FILE"
	choose_tree
	load_state
	STATE_LOADED=1
	while read -r n; do
		[ -n "${I_VER[$n]}" ] && [ -z "${INST[$n]}" ] && [ -z "${BIN[$n]}" ] && targets+=("$n")
	done < <(template_names "$TEMPLATE_FILE" | sort -u)
	if [ ${#targets[@]} -eq 0 ]; then
		echo "slackdep: todos os SlackBuilds do template ${TEMPLATE_FILE##*/} já estão instalados."
		return
	fi
	echo "slackdep: SlackBuilds do template ${TEMPLATE_FILE##*/}: ${targets[*]}"
	CMD=install
	cmd_install "${targets[@]}"
}

cmd_remove_template() {
	local n targets=()
	template_file "$1"
	[ -r "$TEMPLATE_FILE" ] || die "Template não encontrado: $TEMPLATE_FILE"
	choose_tree
	load_state
	STATE_LOADED=1
	while read -r n; do
		is_sbo_installed "$n" && [ -z "${BIN[$n]}" ] && targets+=("$n")
	done < <(template_names "$TEMPLATE_FILE" | sort -u)
	if [ ${#targets[@]} -eq 0 ]; then
		echo "slackdep: nenhum SlackBuild do template ${TEMPLATE_FILE##*/} está instalado."
		return
	fi
	CMD=remove
	cmd_remove "${targets[@]}"
}

#------------------------------------------------------------------------
# Fila retomável
#
# Se uma compilação falha (ou é interrompida) no meio de um plano, o que
# faltou fica em $WORKDIR/resume. "slackdep resume" refaz o plano só com o
# que ficou pendente; o que já foi instalado não é compilado de novo.

RESUMEFILE() { echo "$WORKDIR/resume"; }

save_resume() {
	local n f t
	f=$(RESUMEFILE)
	{
		printf 'tree|%s\ncmd|%s\ndate|%s\n' "$TREE" "$CMD" "$(date '+%F %H:%M')"
		for n in "${ORDER[@]}"; do
			case "${ACTION[$n]}" in build|upgrade|reinstall|rebuild|bin) ;; *) continue ;; esac
			t=0
			[ -n "${IS_TARGET[$n]}" ] && t=1
			printf 'item|%s|%s|%s|%s\n' "$n" "${ACTION[$n]}" "$t" "${REBUILD_WHY[$n]}"
		done
	} > "$f" 2>/dev/null
}

cmd_resume() {
	local f k a b c d targets=() others=() when=""
	f=$(RESUMEFILE)
	if [ ! -s "$f" ]; then
		echo "Nada a retomar."
		return
	fi
	while IFS='|' read -r k a b c d; do
		case "$k" in
			tree) TREE=$a ;;
			cmd)  CMD=$a ;;
			date) when=$a ;;
			item)
				if [ "$c" = 1 ]; then targets+=("$a"); else others+=("$a"); fi
				if [ "$b" = rebuild ]; then FORCE_REBUILD[$a]=1; REBUILD_WHY[$a]=$d; fi
			;;
		esac
	done < "$f"
	choose_tree
	load_state
	resolve_targets "${targets[@]}"
	for a in "${others[@]}"; do resolve "$a" 0; done
	check_missing
	echo "Retomando o plano interrompido em $when (árvore $TREE):"
	show_plan
	if [ "$PLAN_COUNT" -eq 0 ]; then
		echo "  nada pendente: tudo já foi instalado."
		[ "$DRY_RUN" = on ] || rm -f "$f"
		return
	fi
	show_readme_notes
	if [ "$DRY_RUN" = on ]; then
		dry_run_end
		return
	fi
	select_upgrades
	echo
	[ "$PLAN_COUNT" -gt 0 ] || { echo "Nada a fazer."; cleanup 0; }
	ask "Prosseguir com $PLAN_COUNT ação(ões)?" s || cleanup 0
	execute_plan
}

#------------------------------------------------------------------------
# ChangeLog da árvore
#
# O clone da árvore é raso (sem histórico git), mas o ChangeLog.txt do SBo
# vem junto. pkg_changelog mostra as entradas mais recentes de um pacote,
# parando na que cita a versão instalada.
pkg_changelog() {
	local n=$1 max=${2:-5} stop=""
	[ -z "${I_SRC[$n]}" ] && [ -r "$TREEDIR/ChangeLog.txt" ] || return 0
	[ -n "${INST[$n]}" ] && { pkg_split "${INST[$n]}"; stop=$P_VER; }
	awk -v loc="${I_LOC[$n]}:" -v max="$max" -v stop="$stop" '
		/^(Mon|Tue|Wed|Thu|Fri|Sat|Sun) / { date = $3 " " $2 " " $NF; next }
		index($0, loc) == 1 {
			txt = substr($0, length(loc) + 2)
			if (stop != "" && index(txt, stop)) exit
			print date ": " txt
			if (++c >= max) exit
		}' "$TREEDIR/ChangeLog.txt"
}

#------------------------------------------------------------------------
# check-upstream / bump — versão publicada pelo autor do programa
#
# A árvore do SBo e, principalmente, os SlackBuilds do repositório local
# podem estar atrás do que o autor já publicou. "check-upstream" consulta
# a origem de cada pacote (arquivo $CONF/upstream, ou o GitHub detectado
# pelo DOWNLOAD do .info) e "bump" leva um SlackBuild local para a versão
# nova: VERSION no SlackBuild, VERSION/DOWNLOAD/MD5SUM no .info e o fonte
# baixado ao lado do SlackBuild.

declare -A UPSTREAM    # nome -> "tipo argumentos"

load_upstream() {
	local f n rest
	UPSTREAM=()
	for f in "$CONF/upstream" "$SELFDIR/upstream"; do
		[ -r "$f" ] || continue
		while read -r n rest; do
			case "$n" in ''|\#*) continue ;; esac
			[ -n "$rest" ] && UPSTREAM[$n]=$rest
		done < "$f"
		break
	done
}

# Busca uma URL e escreve o conteúdo na saída (descompacta .gz)
up_fetch() {
	case "$1" in
		*.gz) wget -q --timeout=15 --tries=2 "${WGET_OPTS[@]}" -O - "$1" 2>/dev/null | zcat 2>/dev/null ;;
		*)    wget -q --timeout=15 --tries=2 "${WGET_OPTS[@]}" -O - "$1" 2>/dev/null ;;
	esac
}

# Maior tag "limpa" (vX.Y.Z, sem rc/beta) de um repositório git
up_git_tags() {
	GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes -o ConnectTimeout=5' \
		timeout 20 git ls-remote --tags --refs "$1" 2>/dev/null |
		sed -n 's#.*refs/tags/[vV]\{0,1\}\([0-9][0-9.]*\)$#\1#p' | sort -V | tail -n1
}

# upstream_latest nome — resultado em UP_VER (vazio = não foi possível) e
# UP_SRC (descrição da origem; vazio = pacote sem origem conhecida)
upstream_latest() {
	local n=$1 spec=${UPSTREAM[$1]} type a b url re
	UP_VER="" UP_SRC=""
	if [ -z "$spec" ]; then
		for url in ${I_DL64[$n]} ${I_DL[$n]}; do
			if [[ $url =~ github\.com/([^/]+)/([^/]+)/(releases|archive)/ ]]; then
				spec="github ${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
				break
			fi
		done
	fi
	[ -n "$spec" ] || return 1
	read -r type a b <<<"$spec"
	case "$type" in
		none)
			return 1 ;;
		github)
			UP_SRC="github $a"
			UP_VER=$(wget -q --max-redirect=0 -S --timeout=15 --tries=2 "${WGET_OPTS[@]}" -O /dev/null \
				"https://github.com/$a/releases/latest" 2>&1 |
				sed -n 's#.*[Ll]ocation:.*/releases/tag/\([^[:space:]]*\).*#\1#p' | head -n1)
			[ -n "$UP_VER" ] || UP_VER=$(up_git_tags "https://github.com/$a.git") ;;
		git)
			UP_SRC="git $a"
			UP_VER=$(up_git_tags "$a") ;;
		apt)
			UP_SRC="apt $b"
			UP_VER=$(up_fetch "$a" | awk -v p="$b" '
				$1 == "Package:" { cur = $2 }
				$1 == "Version:" && cur == p { print $2 }' | sed 's/^[0-9]*://; s/-[0-9a-z.+~]*$//' | sort -V | tail -n1) ;;
		url)
			UP_SRC="url $a"
			re=${spec#*"$a"}
			re=${re#"${re%%[![:space:]]*}"}
			re=${re#\'}; re=${re%\'}
			re=${re#\"}; re=${re%\"}
			[ -n "$re" ] || return 0
			UP_VER=$(up_fetch "$a" | grep -oE -- "$re" | sed -E "s~$re~\\1~" | sort -V | tail -n1) ;;
		*)
			warn "upstream de '$n': tipo desconhecido '$type'."
			return 1 ;;
	esac
	UP_VER=${UP_VER#[vV]}
	return 0
}

cmd_check_upstream() {
	local n list=() inst sbv st clr newer=() i=0
	choose_tree
	load_state
	load_upstream
	if [ "$1" = all ]; then
		for n in $(printf '%s\n' "${!INST[@]}" | sort); do
			[ -n "${I_VER[$n]}" ] || continue
			pkg_split "${INST[$n]}"
			is_managed "$n" && list+=("$n")
		done
	elif [ $# -gt 0 ]; then
		list=("$@")
	else
		# Padrão: SlackBuilds locais + o que está no arquivo upstream e instalado
		for n in $(printf '%s\n' "${!I_SRC[@]}" "${!UPSTREAM[@]}" | sort -u); do
			[ -n "$n" ] || continue
			[ -n "${I_SRC[$n]}" ] || [ -n "${INST[$n]}" ] || continue
			list+=("$n")
		done
	fi
	[ ${#list[@]} -gt 0 ] || { echo "Nenhum pacote a consultar (defina LOCALREPO ou $CONF/upstream)."; return; }
	printf '%s%-24s %-16s %-16s %-16s %s%s\n' "$c_bld" "PACOTE" "INSTALADO" "SLACKBUILD" "UPSTREAM" "ORIGEM" "$c_off"
	for n in "${list[@]}"; do
		if [ -z "${I_VER[$n]}" ]; then
			warn "'$n' não existe na árvore $TREE nem no repositório local."
			EXIT_CODE=20
			continue
		fi
		inst="-"
		[ -n "${INST[$n]}" ] && { pkg_split "${INST[$n]}"; inst=$P_VER; }
		sbv=${I_VER[$n]}
		[ -t 2 ] && printf '\r\e[K  consultando %s...' "$n" >&2
		upstream_latest "$n"
		[ -t 2 ] && printf '\r\e[K' >&2
		clr=""
		if [ -z "$UP_SRC" ]; then
			UP_VER="-"; UP_SRC="${c_gry}sem origem conhecida${c_off}"
		elif [ -z "$UP_VER" ]; then
			UP_VER="?"; UP_SRC+="  ${c_yel}(sem resposta)${c_off}"
		else
			# Novo em relação ao que está instalado, ou ao SlackBuild se não instalado
			st=$sbv
			[ "$inst" != "-" ] && st=$inst
			if [ "$st" = "$UNKNOWN_VER" ] || ver_gt "$UP_VER" "$st"; then
				if [ "$st" != "$UNKNOWN_VER" ]; then
					clr=$c_red
					newer+=("$n")
				fi
			fi
		fi
		printf '%-24s %-16s %-16s %s%-16s%s %s%s\n' "$n" "$inst" "$sbv" "$clr" "$UP_VER" "$c_off" \
			"${I_SRC[$n]:+(local) }" "$UP_SRC"
	done
	[ ${#newer[@]} -gt 0 ] || { echo; echo "Nenhuma versão upstream mais nova que a instalada."; return; }
	echo
	echo "Há versão upstream mais nova para: ${newer[*]}"
	for n in "${newer[@]}"; do
		if [ -n "${I_SRC[$n]}" ]; then
			echo "  slackdep bump $n && slackdep upgrade $n"
		else
			echo "  $n: aguarde a árvore do SBo ou copie o SlackBuild para o repositório local e use bump"
		fi
	done
	EXIT_CODE=100
}

# Regrava um arquivo preservando dono e permissões (conteúdo em $2)
write_keep_owner() {
	cat "$2" > "$1"
}

# info_set arquivo CHAVE valor — troca CHAVE="..." (com linhas continuadas)
info_set() {
	local f=$1 tmp=$TMPDIR/info.$$
	K=$2 V=$3 awk '
		BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; gsub(/ /, " \\\n" sprintf("%" length(k) + 2 "s", ""), v) }
		skip { if ($0 !~ /\\[[:space:]]*$/) skip = 0; next }
		index($0, k "=") == 1 { print k "=\"" v "\""; if ($0 ~ /\\[[:space:]]*$/) skip = 1; next }
		{ print }' "$f" > "$tmp" && write_keep_owner "$f" "$tmp"
	rm -f "$tmp"
}

# slackdep bump pacote [versão]
cmd_bump() {
	local n=$1 new=$2 old dir sb info key url nurl file md urls mds oldurls i changed=0
	local -a keys=(DOWNLOAD DOWNLOAD_x86_64) mkeys=(MD5SUM MD5SUM_x86_64)
	local -A newurls newmds
	choose_tree
	load_state
	load_upstream
	[ -n "${I_SRC[$n]}" ] || die "'$n' não está no repositório local (LOCALREPO). O bump só altera SlackBuilds locais."
	dir=${I_SRC[$n]}
	sb=$dir/$n.SlackBuild
	info=$dir/$n.info
	old=${I_VER[$n]}
	[ "$old" != "$UNKNOWN_VER" ] ||
		die "O SlackBuild de '$n' calcula a versão ao compilar (não há VERSION fixo): basta baixar o fonte novo e reinstalar."
	if [ -z "$new" ]; then
		upstream_latest "$n"
		[ -n "$UP_VER" ] || die "Não consegui descobrir a versão upstream de '$n'. Informe: slackdep bump $n VERSÃO"
		new=$UP_VER
		echo "Versão upstream ($UP_SRC): $new"
	fi
	new=${new#[vV]}
	if [ "$new" = "$old" ]; then
		echo "$n já está na versão $new no SlackBuild local."
		return
	fi
	ver_gt "$new" "$old" || warn "$new é menor que a versão atual do SlackBuild ($old)."
	[ -w "$sb" ] || [ "$DRY_RUN" = on ] || die "Sem permissão de escrita em $sb"

	echo "${c_bld}$n${c_off}: $old -> $new  ($dir)"
	# 1) URLs novas: a versão antiga dentro da URL é trocada pela nova
	if [ -r "$info" ]; then
		for i in 0 1; do
			key=${keys[$i]}
			if [ "$i" = 0 ]; then oldurls=${I_DL[$n]}; else oldurls=${I_DL64[$n]}; fi
			case "$oldurls" in ''|UNSUPPORTED|UNTESTED) continue ;; esac
			urls="" mds=""
			for url in $oldurls; do
				nurl=${url//"$old"/"$new"}
				urls+="${urls:+ }$nurl"
				file=${nurl%%\?*}
				file=${file##*/}
				if [ "$DRY_RUN" = on ]; then
					echo "    baixaria: $nurl"
					continue
				fi
				if [ -e "$dir/$file" ]; then
					echo "    Fonte já presente: $file"
				else
					echo "    Baixando $nurl"
					if ! wget -q --show-progress --tries=3 --timeout=30 "${WGET_OPTS[@]}" -O "$dir/$file.part" "$nurl"; then
						rm -f "$dir/$file.part"
						die "Falha ao baixar $nurl — nada foi alterado."
					fi
					mv "$dir/$file.part" "$dir/$file"
					chown --reference="$dir" "$dir/$file" 2>/dev/null
				fi
				read -r md _ < <(md5sum "$dir/$file")
				mds+="${mds:+ }$md"
			done
			newurls[$key]=$urls
			newmds[${mkeys[$i]}]=$mds
		done
	fi
	if [ "$DRY_RUN" = on ]; then
		echo "    alteraria: VERSION em ${sb##*/}${info:+ e VERSION/DOWNLOAD/MD5SUM em ${info##*/}}"
		dry_run_end
		return
	fi
	# 2) SlackBuild: VERSION e BUILD de volta a 1
	sed -e "s|^VERSION=\${VERSION:-[^}]*}|VERSION=\${VERSION:-$new}|" \
	    -e "s|^VERSION=\"\{0,1\}${old//./\\.}\"\{0,1\}[[:space:]]*\$|VERSION=$new|" \
	    -e 's|^BUILD=${BUILD:-[0-9]*}|BUILD=${BUILD:-1}|' "$sb" > "$TMPDIR/sb.new"
	if cmp -s "$sb" "$TMPDIR/sb.new"; then
		warn "Não encontrei a linha VERSION= para trocar em ${sb##*/}."
	else
		write_keep_owner "$sb" "$TMPDIR/sb.new"
		echo "    ${sb##*/}: VERSION=$new"
		changed=1
	fi
	# 3) .info
	if [ -r "$info" ] && [ -w "$info" ]; then
		info_set "$info" VERSION "$new"
		for key in "${!newurls[@]}"; do info_set "$info" "$key" "${newurls[$key]}"; done
		for key in "${!newmds[@]}";  do info_set "$info" "$key" "${newmds[$key]}"; done
		echo "    ${info##*/}: VERSION, DOWNLOAD e MD5SUM atualizados"
		changed=1
	fi
	[ "$changed" = 1 ] || { EXIT_CODE=1; return; }
	echo
	if [ -n "${INST[$n]}" ]; then
		echo "Pronto. Para compilar e instalar: slackdep upgrade $n"
	else
		echo "Pronto. Para compilar e instalar: slackdep install $n"
	fi
}

# Escolha da versão upstream (ver SPEC.md). Pacotes que serão compilados do
# SBo e cuja versão upstream é mais nova: pergunta se o usuário quer a versão
# upstream. Padrão: manter a versão do SlackBuilds.org.
upstream_offer() {
	local n src upver
	local -A upver_of=() src_of=()
	local cands=()
	load_upstream
	for n in "${ORDER[@]}"; do
		case "${ACTION[$n]}" in build|upgrade|reinstall|rebuild) ;; *) continue ;; esac
		[ -n "${I_VER[$n]}" ] && [ "${I_VER[$n]}" != "$UNKNOWN_VER" ] || continue
		upstream_latest "$n" || continue
		[ -n "$UP_VER" ] && ver_gt "$UP_VER" "${I_VER[$n]}" || continue
		cands+=("$n")
		upver_of[$n]=$UP_VER
		src_of[$n]=$UP_SRC
	done
	[ ${#cands[@]} -gt 0 ] || return 0

	echo
	echo "Versões upstream mais novas que as do SlackBuilds.org:"
	for n in "${cands[@]}"; do
		printf '  %-22s SBo %-12s upstream %-12s (%s)\n' "$n" "${I_VER[$n]}" "${upver_of[$n]}" "${src_of[$n]}"
	done
	if [ "$DRY_RUN" = on ]; then
		echo "Simulação: a escolha seria pedida aqui. Padrão: manter a versão do SlackBuilds.org."
		return 0
	fi

	local upgraded=0
	for n in "${cands[@]}"; do
		if ask "$n: usar a versão upstream ${upver_of[$n]} em vez de ${I_VER[$n]} (SlackBuilds.org)?" n; then
			upstream_apply "$n" "${upver_of[$n]}" && upgraded=1
		else
			echo "  $n: mantendo ${I_VER[$n]} (SlackBuilds.org)."
		fi
	done
	if [ "$upgraded" = 1 ]; then
		load_state
		replan
	fi
}

# Copia o SlackBuild do SBo para o repositório local (se ainda não estiver lá)
# e leva a cópia para a versão upstream com cmd_bump.
upstream_apply() {
	local n=$1 ver=$2 repo src dest
	if [ -z "${LOCAL_SB[$n]}" ]; then
		src=$TREEDIR/${I_LOC[$n]}
		# Nunca copiar um caminho vazio ou que não seja o SlackBuild do pacote
		[ -n "${I_LOC[$n]}" ] && [ -f "$src/$n.SlackBuild" ] ||
			{ warn "SlackBuild de $n não encontrado na árvore: $src"; return 1; }
		repo=${LOCALREPO%%:*}
		repo=${repo:-$WORKDIR/local}
		dest=$repo/${I_LOC[$n]}
		mkdir -p "$dest" || { warn "Não consegui criar $dest"; return 1; }
		cp -a "$src/." "$dest/" || { warn "Não consegui copiar $src para $dest"; return 1; }
		info "SlackBuild de $n copiado para $dest"
		load_state
	fi
	cmd_bump "$n" "$ver"
}

#------------------------------------------------------------------------
# Versão do próprio slackdep
#
# SELF_URL aponta para onde a versão publicada pode ser lida:
#   http(s)://.../slackdep   arquivo "slackdep" bruto (lê a linha VERSION=)
#   URL git (ssh://, git@, *.git)  maior tag vX.Y.Z do repositório
#   /caminho/slackdep        arquivo local (ex.: clone de desenvolvimento)

self_latest() {
	local u=$SELF_URL
	[ -n "$u" ] || return 1
	case "$u" in
		ssh://*|git://*|git@*|*.git)
			GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -o BatchMode=yes -o ConnectTimeout=5' \
				timeout 10 git ls-remote --tags --refs "$u" 2>/dev/null |
				sed -n 's#.*refs/tags/v\{0,1\}\([0-9][0-9A-Za-z.]*\)$#\1#p' | sort -V | tail -n1 ;;
		http://*|https://*|ftp://*)
			wget -q --timeout=5 --tries=1 "${WGET_OPTS[@]}" -O - "$u" 2>/dev/null |
				sed -n 's/^VERSION=\([0-9][0-9A-Za-z.]*\)$/\1/p' | head -n1 ;;
		*)
			[ -r "$u" ] && sed -n 's/^VERSION=\([0-9][0-9A-Za-z.]*\)$/\1/p' "$u" | head -n1 ;;
	esac
}

# O slackdep publicado como pacote em algum repositório do slackpkg/slackpkg+
# (pkglist gerado pelo "slackpkg update"): SELF_PKG_VER / SELF_PKG_REPO com a
# maior versão encontrada. Não usa a rede.
self_pkglist() {
	local repo n ver rest
	SELF_PKG_VER="" SELF_PKG_REPO=""
	[ -r "$SLACKPKG_PKGLIST" ] || return 1
	while read -r repo n ver rest; do
		[ "$n" = slackdep ] || continue
		if [ -z "$SELF_PKG_VER" ] || ver_gt "$ver" "$SELF_PKG_VER"; then
			SELF_PKG_VER=$ver
			SELF_PKG_REPO=${repo#SLACKPKGPLUS_}
		fi
	done < "$SLACKPKG_PKGLIST"
	[ -n "$SELF_PKG_VER" ]
}

# self_check [quiet] — com "quiet" só fala quando há versão nova.
# Ordem: 1) repositórios do slackpkg (pkglist), 2) SELF_URL.
self_check() {
	local latest quiet=$1
	if [ "$SELFCHECK" != on ]; then
		[ -n "$quiet" ] || echo "Checagem de nova versão desativada (SELFCHECK em $CONFFILE)."
		return 0
	fi
	if self_pkglist; then
		if ver_gt "$SELF_PKG_VER" "$VERSION"; then
			[ -n "$quiet" ] && echo
			echo "${c_yel}Nova versão do slackdep no repositório $SELF_PKG_REPO do slackpkg:${c_off} $SELF_PKG_VER (instalada: $VERSION)"
			echo "  Para atualizar: slackpkg upgrade slackdep"
			return 0
		fi
		[ -n "$quiet" ] || echo "Repositório $SELF_PKG_REPO do slackpkg: slackdep $SELF_PKG_VER."
	fi
	if [ -z "$SELF_URL" ]; then
		[ -n "$quiet" ] || [ -n "$SELF_PKG_VER" ] || echo "Sem SELF_URL em $CONFFILE e sem pacote slackdep nos repositórios do slackpkg."
		return 0
	fi
	latest=$(self_latest)
	if [ -z "$latest" ]; then
		[ -n "$quiet" ] || echo "Não foi possível consultar a versão publicada em $SELF_URL"
		return 0
	fi
	if ver_gt "$latest" "$VERSION"; then
		[ -n "$quiet" ] && echo
		echo "${c_yel}Nova versão do slackdep disponível:${c_off} $latest (instalada: $VERSION)"
		[ -n "$SELF_HOME" ] && echo "  $SELF_HOME"
	elif [ -z "$quiet" ]; then
		if ver_gt "$VERSION" "$latest"; then
			echo "Esta cópia ($VERSION) é mais nova que a publicada ($latest)."
		else
			echo "O slackdep está na versão mais recente."
		fi
	fi
}

# Mostra as configurações em uso e o que veio do slackpkg
cmd_config() {
	local t repo url n=0
	echo "${c_bld}slackdep${c_off}"
	printf '  %-22s %s\n' "configuração" "$CONFFILE" "WORKDIR" "$WORKDIR" \
		"BATCH" "$BATCH" "DEFAULT_ANSWER" "$DEFAULT_ANSWER" "CHECKMD5" "$CHECKMD5" "CHECKGPG" "$CHECKGPG" \
		"USE_BINARY" "$USE_BINARY" "REBUILD_RDEPS" "$REBUILD_RDEPS" \
		"LOCALREPO" "${LOCALREPO:-(não definido)}" "SELF_URL" "${SELF_URL:-(não definido)}"
	echo
	echo "${c_bld}slackpkg${c_off} ($SP_CONFDIR)"
	if [ "${USE_SLACKPKG_CONF:-on}" != on ]; then
		echo "  leitura desligada (USE_SLACKPKG_CONF=off)"
		return
	fi
	printf '  %-22s %s\n' "mirror" "${SP_MIRROR:-(nenhum)}" \
		"versão do Slackware" "${SP_SLACKVER:-(não identificada no mirror)}"
	TREE=auto
	choose_tree 2>/dev/null
	printf '  %-22s %s\n' "árvore SBo sugerida" "$TREE" \
		"WGETFLAGS" "${SP_WGETFLAGS:-(vazio)}" "lista de pacotes" "$SLACKPKG_PKGLIST" \
		"BATCH / DEFAULT_ANSWER" "${SP_BATCH:-?} / ${SP_DEFAULT_ANSWER:-?}" \
		"CHECKMD5 / CHECKGPG" "${SP_CHECKMD5:-?} / ${SP_CHECKGPG:-?}"
	printf '  %-22s %s' "blacklist" "${SP_BLACKLIST:-(não encontrada)}"
	[ ${#BL_PATTERNS[@]} -gt 0 ] && printf '  (%d entrada(s): %s)' ${#BL_PATTERNS[@]} "${BL_PATTERNS[*]}"
	echo
	echo
	echo "${c_bld}slackpkg+${c_off} ($SLACKPKGPLUS_CONF)"
	while read -r repo url; do
		printf '  %-22s %s\n' "$repo" "$url"
		n=$((n + 1))
	done < <(plus_mirrors | sort)
	[ "$n" -gt 0 ] || echo "  nenhum repositório (MIRRORPLUS)"
}

cmd_version() {
	echo "slackdep $VERSION"
	self_check
}

#========================================================================
# 7. INTEGRAÇÃO COM O SLACKPKG (usado pelo plugin 00slackdep.sh)
#========================================================================

# Pacote instalado que veio do SBo (tag _SBo ou registrado pelo slackdep)?
is_sbo_installed() {
	[ -n "${INST[$1]}" ] || return 1
	[ -n "${REG_REASON[$1]}" ] && return 0
	[ -n "${LOCAL_SB[$1]}" ] && return 0
	pkg_split "${INST[$1]}"
	[ "$P_TAG" = _SBo ]
}

# slackdep _route COMANDO argumento...
#
# Decide, argumento a argumento, quem atende cada item de um comando do
# slackpkg. Imprime uma linha por argumento:
#   sbo ÁRVORE NOME   -> atendido pelo slackdep (ÁRVORE "-" = a configurada)
#   pkg ARGUMENTO     -> deixado para o slackpkg/slackpkg+
#
# Regras:
#   arvore:nome / sbo:nome     sempre SBo (mesma ideia do repo:pacote do slackpkg+)
#   install, download, info    nome exato que não existe em repositório binário
#                              mas existe em alguma árvore do SBo baixada
#   upgrade, reinstall, remove nome exato de pacote instalado vindo do SBo
#   qualquer outro caso        slackpkg (padrões, repositórios, file:, dir:...)
cmd_route() {
	local rcmd=$1 a n t f nm
	shift
	local -A sboname
	for f in "$WORKDIR"/index/*; do
		case "$f" in *.rev|*.tmp) continue ;; esac
		[ -f "$f" ] || continue
		while IFS=$'\037' read -r nm _; do
			sboname[$nm]=1
		done < "$f"
	done
	# SlackBuilds do repositório local também são atendidos pelo slackdep
	local_scan
	for nm in "${!LOCAL_SB[@]}"; do sboname[$nm]=1; done
	load_installed
	USE_BINARY=on load_binaries
	load_registry

	for a in "$@"; do
		if [[ $a == *:* ]]; then
			t=${a%%:*}
			n=${a#*:}
			n=${n//,/}
			if [ "$t" = sbo ]; then
				echo "sbo - $n"
				continue
			elif [ -n "${SBOREPO[$t]}" ]; then
				echo "sbo $t $n"
				continue
			fi
			echo "pkg $a"
			continue
		fi
		n=${a//,/}
		case "$rcmd" in
			install|download|info)
				if [ -z "${BIN[$n]}" ] && [ -n "${sboname[$n]}" ]; then
					echo "sbo - $n"
					continue
				fi
				if [ "$rcmd" = download ] && is_sbo_installed "$n" && [ -n "${sboname[$n]}" ]; then
					echo "sbo - $n"
					continue
				fi
			;;
			upgrade|reinstall|remove)
				if is_sbo_installed "$n"; then
					echo "sbo - $n"
					continue
				fi
			;;
		esac
		echo "pkg $a"
	done
}

#========================================================================
# 12. MÓDULOS (slackdep module list|install|remove; ver SPEC.md)
#========================================================================
# Um módulo tem module.info e module.sh. Em $CONF/modules.conf cada linha é:
#   NOME URL TAG SHA256
# SHA256 é o hash de module.info seguido de module.sh, nessa ordem.
# O módulo instalado só roda quando o usuário chama o comando dele: slackdep NOME
# (ver module_run_cmd).

MODULES_DIR=${MODULES_DIR:-$LIBDIR/modules}

module_conf_line() {
	[ -r "$CONF/modules.conf" ] || return 1
	awk -v n="$1" '
		/^[ \t]*(#|$)/ { next }
		$1 == n { print; found = 1; exit }
		END { exit !found }' "$CONF/modules.conf"
}

# Linha do módulo no catálogo oficial, distribuído com o slackdep
module_catalog_line() {
	[ -r "$LIBDIR/modules.catalog" ] || return 1
	awk -v n="$1" '
		/^[ \t]*(#|$)/ { next }
		$1 == n { print; found = 1; exit }
		END { exit !found }' "$LIBDIR/modules.catalog"
}

module_reg_get() { sed -n "s/^$2=//p" "$WORKDIR/modules/$1" 2>/dev/null; }

module_list() {
	local f n any=0
	echo "Módulos instalados:"
	for f in "$WORKDIR"/modules/*; do
		[ -f "$f" ] || continue
		n=${f##*/}; any=1
		printf '  %-16s %-10s tag %s, instalado em %s\n' "$n" \
			"$(module_reg_get "$n" version)" "$(module_reg_get "$n" tag)" \
			"$(module_reg_get "$n" installed)"
	done
	[ $any = 1 ] || echo "  (nenhum)"
	echo
	echo "Módulos configurados em $CONF/modules.conf:"
	if [ -r "$CONF/modules.conf" ]; then
		awk '/^[ \t]*(#|$)/ { next } { printf "  %-16s %s (tag %s)\n", $1, $2, $3 }' "$CONF/modules.conf"
	else
		echo "  (arquivo ausente)"
	fi
}

# Dependências do módulo (REQUIRES no module.info) que ainda não estão
# instaladas: mostra o comando para instalar cada uma.
module_hint_requires() {
	local req missing=()
	req=$(sed -n 's/^REQUIRES="\(.*\)"$/\1/p' "$1")
	for r in $req; do
		compgen -G "$ROOT/var/log/packages/$r-[0-9]*" >/dev/null || missing+=("$r")
	done
	[ ${#missing[@]} -gt 0 ] || return 0
	echo
	echo "Para usar o módulo $2, instale antes:"
	for r in "${missing[@]}"; do echo "  slackdep install $r"; done
}

# Grava a linha do catálogo em modules.conf (só depois da confirmação final)
module_record_line() {
	mkdir -p "$CONF"
	[ -e "$CONF/modules.conf" ] ||
		echo "# /etc/slackdep/modules.conf (módulos instalados com slackdep module install)" > "$CONF/modules.conf"
	echo "$1" >> "$CONF/modules.conf"
	info "Linha adicionada a $CONF/modules.conf."
}

module_install() {
	local name=$1 line url tag sha work commit got mver mprg mdesc sig="sem assinatura" pending=
	[[ $name =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "Nome de módulo inválido: $name"
	command -v git >/dev/null || die "git não encontrado: é preciso para baixar módulos."
	if ! line=$(module_conf_line "$name"); then
		line=$(module_catalog_line "$name") ||
			die "Módulo '$name' não está em $CONF/modules.conf nem no catálogo oficial."
		echo "O módulo $name não está em $CONF/modules.conf. O catálogo oficial traz:"
		echo "  $line"
		echo
		if [ "$DRY_RUN" = on ]; then
			echo "Simulação: a linha seria adicionada a $CONF/modules.conf."
		else
			ask "Usar esta linha, baixar o módulo $name e instalar depois?" n ||
				{ echo "Cancelado."; return 0; }
			pending=$line
		fi
	fi
	read -r _ url tag sha _ <<<"$line"
	[ -n "$url" ] && [ -n "$tag" ] && [ -n "$sha" ] ||
		die "Linha inválida para '$name' em $CONF/modules.conf (NOME URL TAG SHA256)."

	work=$TMPDIR/module-$name
	info "Baixando o módulo $name ($tag) de $url"
	git init -q "$work" &&
		git -C "$work" fetch -q --depth 1 "$url" "refs/tags/$tag" &&
		git -C "$work" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD ||
		die "não foi possível baixar a tag $tag de $url."
	commit=$(git -C "$work" rev-parse HEAD)

	[ -f "$work/module.info" ] && [ -f "$work/module.sh" ] ||
		die "o módulo $name não tem module.info e module.sh."
	got=$(cat "$work/module.info" "$work/module.sh" | sha256sum | cut -d' ' -f1)
	[ "$got" = "$sha" ] || die "SHA256 não confere para $name (esperado $sha, obtido $got). Nada foi instalado."

	mprg=$(sed -n 's/^PRGNAM="\(.*\)"$/\1/p' "$work/module.info")
	mver=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$work/module.info")
	mdesc=$(sed -n 's/^DESCRIPTION="\(.*\)"$/\1/p' "$work/module.info")
	[ "$mprg" = "$name" ] || die "module.info declara PRGNAM='$mprg', esperado '$name'."
	git -C "$work" verify-tag "$tag" >/dev/null 2>&1 && sig="assinada, GPG válida"

	echo
	echo "Módulo:    $name $mver"
	echo "Descrição: $mdesc"
	echo "Fonte:     $url"
	echo "Tag:       $tag (commit ${commit:0:12}), $sig"
	echo "SHA256:    confere com $CONF/modules.conf"
	echo

	if [ "$DRY_RUN" = on ]; then
		echo "${c_yel}Simulação (-dry_run=on):${c_off} o módulo foi baixado só para verificação;"
		echo "nada foi instalado em $MODULES_DIR."
		return 0
	fi
	ask "Instalar o módulo $name $mver?" n || { echo "Cancelado."; return 0; }
	[ -n "$pending" ] && module_record_line "$pending"

	rm -rf "$MODULES_DIR/$name"
	mkdir -p "$MODULES_DIR/$name" "$WORKDIR/modules"
	install -m644 "$work/module.info" "$work/module.sh" "$MODULES_DIR/$name/"
	cat > "$WORKDIR/modules/$name" <<EOF
name=$name
version=$mver
source=$url
tag=$tag
commit=$commit
installed=$(date +%F)
EOF
	info "Módulo $name $mver instalado em $MODULES_DIR/$name."
	module_hint_requires "$MODULES_DIR/$name/module.info" "$name"
}

module_remove() {
	local name=$1
	[[ $name =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "Nome de módulo inválido: $name"
	[ -d "$MODULES_DIR/$name" ] || [ -f "$WORKDIR/modules/$name" ] ||
		die "Módulo '$name' não está instalado."
	if [ "$DRY_RUN" = on ]; then
		echo "Simulação (-dry_run=on): o módulo $name seria removido."
		dry_run_end
		return 0
	fi
	ask "Remover o módulo $name?" n || { echo "Cancelado."; return 0; }
	rm -rf "$MODULES_DIR/$name"
	rm -f "$WORKDIR/modules/$name"
	info "Módulo $name removido."
}

cmd_module() {
	local sub=${ARGS[0]:-list} n
	case "$sub" in
		list) module_list ;;
		install|remove)
			[ ${#ARGS[@]} -ge 2 ] || die "Uso: slackdep module $sub NOME..."
			for n in "${ARGS[@]:1}"; do
				if [ "$sub" = install ]; then module_install "$n"; else module_remove "$n"; fi
			done ;;
		*) die "Uso: slackdep module list|install NOME...|remove NOME..." ;;
	esac
}

# Um módulo instalado cria o comando slackdep NOME, cujo ponto de entrada é
# a função module_NOME_run (hífens viram _). Nomes inválidos nunca passam.
module_installed() {
	[[ $1 =~ ^[a-z0-9][a-z0-9_-]*$ ]] && [ -r "$MODULES_DIR/$1/module.sh" ]
}

module_run_cmd() {
	local name=$1 fn
	shift
	module_installed "$name" || die "Módulo '$name' não está instalado."
	fn="module_${name//-/_}_run"
	. "$MODULES_DIR/$name/module.sh"
	declare -F "$fn" >/dev/null || die "O módulo $name não define a função $fn."
	"$fn" "$@"
}
