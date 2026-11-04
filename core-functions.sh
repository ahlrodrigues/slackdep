# core-functions.sh — funções do slackdep
#
# Organização (mesma ideia do core-functions.sh do slackpkg):
#   1. Utilitários, configuração e setup
#   2. Árvores do SBo e índice
#   3. Estado do sistema (instalados, binários do slackpkg, registro)
#   4. Resolução de dependências
#   5. Download, compilação e instalação
#   6. Comandos

# Árvores (preenchidas pelo slackdep.conf)
declare -A SBOREPO SBOBRANCH

# Índice da árvore escolhida
declare -A I_VER I_BLD I_LOC I_REQ I_DL I_MD5 I_DL64 I_MD564 I_DESC

# Estado do sistema
declare -A INST        # nome -> nome completo do pacote instalado
declare -A BIN         # nome -> repositório do slackpkg que tem o binário
declare -A REG_REASON  # nome -> explicit | dep
declare -A REG_TREE    # nome -> árvore usada na compilação

# Resolução
declare -A STATE ACTION IS_TARGET
ORDER=()
MISSING=()
README_NOTE=()

ARCH=$(uname -m)
DEEP=${DEEP:-off}
FORCE=${FORCE:-off}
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
	[ -n "$TMPDIR" ] && [ -d "$TMPDIR" ] && rm -rf "$TMPDIR"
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
	[ "$(id -u)" = 0 ] || die "O comando '$CMD' precisa ser executado como root."
}

# Trava para impedir duas instâncias alterando o sistema ao mesmo tempo
take_lock() {
	mkdir -p "$WORKDIR" 2>/dev/null
	exec 9>"$WORKDIR/.lock" || die "Sem permissão de escrita em $WORKDIR"
	flock -n 9 || die "Outra instância do slackdep está em execução."
}

load_config() {
	local f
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
	: "${SLACKPKG_PKGLIST:=/var/lib/slackpkg/pkglist}"
}

system_setup() {
	TMPDIR=$(mktemp -d /tmp/slackdep.XXXXXX) || { echo "ERRO: mktemp falhou" >&2; exit 1; }
	trap 'echo; cleanup 130' INT
	trap 'cleanup 143' TERM

	case "$CMD" in
		install|reinstall|upgrade|upgrade-all|remove|mark|clean-cache)
			need_root ;;
	esac
	case "$CMD" in
		update|install|reinstall|upgrade|upgrade-all|remove|mark|clean-cache)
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
  remove pacote...       remove, avisa dependentes e oferece remover órfãos
  orphans                lista dependências que ninguém mais usa
  download pacote...     prepara SlackBuild + fontes sem compilar
  mark dep|explicit p... marca como instalado por dependência ou explícito
  clean-cache            apaga fontes, pacotes e diretórios de build em cache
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
  -checkmd5=on|off       conferir MD5 dos códigos-fonte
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
  $LOGDIR/    logs de compilação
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

# Define TREE (perguntando se TREE=ask), TREEDIR e INDEX
choose_tree() {
	local trees=() t i ans def=""
	mapfile -t trees < <(tree_names)
	[ ${#trees[@]} -gt 0 ] || die "Nenhuma árvore definida em SBOREPO ($CONFFILE)."

	# Sugestão: -current se o sistema for -current, senão a versão estável
	if grep -q '+' /etc/slackware-version 2>/dev/null && [ -n "${SBOREPO[current]}" ]; then
		def=current
	else
		def=$(sed -n 's/^Slackware \([0-9.]*\).*/\1/p' /etc/slackware-version 2>/dev/null)
		[ -n "${SBOREPO[$def]}" ] || def=${trees[0]}
	fi

	# auto: a árvore sugerida, sem perguntar (usado em consultas pelo slackpkg)
	[ "$TREE" = auto ] && TREE=$def

	if [ -z "$TREE" ] || [ "$TREE" = ask ]; then
		if [ ${#trees[@]} -eq 1 ]; then
			TREE=${trees[0]}
		elif [ "$BATCH" = on ] || ! [ -t 0 ]; then
			TREE=$def
			warn "Usando a árvore '$TREE' (defina com -tree=NOME)."
		else
			echo "Qual árvore do SBo usar?"
			for i in "${!trees[@]}"; do
				t=${trees[$i]}
				printf '  %d) %-10s %s%s%s\n' $((i + 1)) "$t" "$c_gry" "$(tree_status "$t")" "$c_off"
			done
			printf 'Escolha [1-%d] (Enter = %s): ' ${#trees[@]} "$def"
			read -r ans
			if [ -z "$ans" ]; then
				TREE=$def
			elif [[ $ans =~ ^[0-9]+$ ]] && [ "$ans" -ge 1 ] && [ "$ans" -le ${#trees[@]} ]; then
				TREE=${trees[$((ans - 1))]}
			elif [ -n "${SBOREPO[$ans]}" ]; then
				TREE=$ans
			else
				die "Opção inválida: $ans"
			fi
			echo
		fi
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
		git -C "$dir" fetch -q --depth 1 origin "$br" &&
		git -C "$dir" reset -q --hard FETCH_HEAD &&
		git -C "$dir" clean -qfdx || { warn "Falha ao atualizar '$t'."; return 1; }
		# Mantém o clone raso enxuto
		git -C "$dir" reflog expire --expire=now --all 2>/dev/null
		git -C "$dir" gc -q --prune=now 2>/dev/null
	else
		rm -rf "$dir"
		git clone -q --depth 1 --single-branch --branch "$br" "$url" "$dir" ||
			{ warn "Falha ao clonar '$t'."; rm -rf "$dir"; return 1; }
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
	local repo n rest
	BIN=()
	[ "$USE_BINARY" = on ] && [ -r "$SLACKPKG_PKGLIST" ] || return 0
	while read -r repo n rest; do
		case "$repo" in SBO_*|local) continue ;; esac
		[ -n "${BIN[$n]}" ] && continue
		BIN[$n]=${repo#SLACKPKGPLUS_}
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

load_state() {
	load_index
	load_installed
	load_binaries
	load_registry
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

# O pacote instalado é _SBo e está ATRÁS da árvore (versão ou BUILD)?
# Instalado mais novo que a árvore NÃO é desatualizado (veja is_ahead).
is_outdated() {
	local n=$1
	[ -n "${INST[$n]}" ] && [ -n "${I_VER[$n]}" ] || return 1
	pkg_split "${INST[$n]}"
	[ "$P_TAG" = _SBo ] || return 1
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
#   bin        dependência disponível como binário no slackpkg
#   ok         já satisfeito, nada a fazer
#   missing    não existe na árvore nem nos repositórios binários

plan_action() {
	local n=$1 t=$2
	if [ -n "${INST[$n]}" ]; then
		if [ "$t" = 1 ] && [ "$CMD" = reinstall ]; then
			ACTION[$n]=reinstall
		elif [ "$t" = 1 ] && is_outdated "$n"; then
			ACTION[$n]=upgrade
		else
			ACTION[$n]=ok
		fi
	elif [ -n "${I_VER[$n]}" ] && { [ "$t" = 1 ] || [ "$USE_BINARY" != on ] || [ -z "${BIN[$n]}" ]; }; then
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
	plan_action "$n" "$t"
	STATE[$n]=visiting
	case "${ACTION[$n]}" in
		build|upgrade|reinstall)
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

# Mostra o plano; PLAN_COUNT recebe o número de ações
show_plan() {
	local n txt clr detail role
	PLAN_COUNT=0
	for n in "${ORDER[@]}"; do
		case "${ACTION[$n]}" in
			build)     txt="compilar";  clr=$c_blu; detail="$n-${I_VER[$n]}" ;;
			upgrade)   txt="atualizar"; clr=$c_red
			           pkg_split "${INST[$n]}"
			           detail="$n  $P_VER-$P_BUILD -> ${I_VER[$n]}-${I_BLD[$n]}" ;;
			reinstall) txt="reinstalar"; clr=$c_yel; detail="$n-${I_VER[$n]}" ;;
			bin)       txt="binario";   clr=$c_cyn; detail="$n  (repositório ${BIN[$n]}, via slackpkg)" ;;
			*) continue ;;
		esac
		role=""
		[ -n "${IS_TARGET[$n]}" ] || role="  ${c_gry}(dependência)${c_off}"
		printf '  [%s%-10s%s] %s%s\n' "$clr" "$txt" "$c_off" "$detail" "$role"
		PLAN_COUNT=$((PLAN_COUNT + 1))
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
	read -r sum _ < <(md5sum "$1")
	[ "$sum" = "$2" ]
}

# Copia o SlackBuild para $BUILDROOT/nome e baixa os fontes (com cache)
prepare_build() {
	local n=$1 src i url file cache
	src=$TREEDIR/${I_LOC[$n]}
	[ -d "$src" ] || { warn "SlackBuild não encontrado: $src"; return 1; }
	BDIR=$BUILDROOT/$n
	mkdir -p "$BUILDROOT" "$CACHEDIR/sources/$n" ||
		{ warn "Sem permissão de escrita em $BUILDROOT ou $CACHEDIR"; return 1; }
	rm -rf "$BDIR"
	cp -a "$src" "$BDIR" || return 1
	select_sources "$n" || return 1
	for i in "${!SRC_URLS[@]}"; do
		url=${SRC_URLS[$i]}
		file=${url%%\?*}
		file=${file##*/}
		cache=$CACHEDIR/sources/$n/$file
		if [ -f "$cache" ] && md5_ok "$cache" "${SRC_MD5S[$i]}"; then
			echo "    Fonte em cache: $file"
		else
			echo "    Baixando $file"
			rm -f "$cache"
			local wopts=(-nv)
			[ -t 1 ] && wopts=(-q --show-progress)
			if ! wget "${wopts[@]}" --tries=3 --timeout=30 -O "$cache.part" "$url"; then
				rm -f "$cache.part"
				warn "Falha ao baixar $url"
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
	(
		cd "$BDIR" || exit 1
		export OUTPUT TAG=_SBo MAKEFLAGS="-j$JOBS" TMP="$BUILDROOT/tmp-$n"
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
	local n=$1 b
	if [ -n "${INST[$n]}" ]; then
		upgradepkg --reinstall "$BUILT_PKG" || return 1
	else
		installpkg "$BUILT_PKG" || return 1
	fi
	b=${BUILT_PKG##*/}
	INST[$n]=${b%.t[gblx]z}
}

execute_plan() {
	local n bins=() reason left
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
			[ -n "${INST[$n]}" ] || die "O slackpkg não instalou '$n'. Nada foi compilado."
			reg_set "$n" dep
		done
	fi

	# 2) Compilações na ordem resolvida
	for n in "${ORDER[@]}"; do
		case "${ACTION[$n]}" in
			build|upgrade|reinstall) ;;
			*) continue ;;
		esac
		if build_pkg "$n" && install_built "$n"; then
			if [ -n "${IS_TARGET[$n]}" ]; then reason=explicit; else reason=dep; fi
			reg_set "$n" "$reason"
			ACTION[$n]=done
		else
			EXIT_CODE=1
			left=()
			for n in "${ORDER[@]}"; do
				case "${ACTION[$n]}" in build|upgrade|reinstall) left+=("$n") ;; esac
			done
			warn "Interrompido. Não processados: ${left[*]}"
			return 1
		fi
	done
	echo
	info "Concluído."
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
	done
	[ "$TREE" = ask ] && echo "(TREE=ask: a árvore é perguntada a cada uso)"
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
		printf '%s %-34s %s%s%s\n' "$(status_box "$n")" "$n-${I_VER[$n]}" "$c_gry" "${I_DESC[$n]}" "$c_off"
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
			warn "'$n' não existe na árvore $TREE. Tente: slackdep search $n"
			EXIT_CODE=20
			continue
		fi
		dir=$TREEDIR/${I_LOC[$n]}
		echo "${c_bld}$n${c_off} ${I_VER[$n]} (BUILD ${I_BLD[$n]}) — ${I_DESC[$n]}"
		echo "Local:      ${I_LOC[$n]}  (árvore $TREE)"
		printf 'Situação:   %s' "$(status_box "$n")"
		[ -n "${INST[$n]}" ] && printf '  %s' "${INST[$n]}"
		[ -n "${REG_REASON[$n]}" ] && printf '  (slackdep: %s)' "${REG_REASON[$n]}"
		echo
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
		echo
		echo "${c_bld}--- $n.info ---${c_off}"
		cat "$dir/$n.info"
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
		echo "Nenhum SlackBuild da árvore $TREE depende de '$n'."
		return
	fi
	echo "SlackBuilds que dependem diretamente de '$n' (árvore $TREE):"
	while read -r p; do
		printf '  %s %s\n' "$(status_box "$p")" "$p"
	done < <(printf '%s\n' "${found[@]}" | sort)
}

cmd_install() {
	local n
	choose_tree
	load_state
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
		resolve "$n" 1
	done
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
	echo
	ask "Prosseguir com $PLAN_COUNT ação(ões)?" s || cleanup 0
	execute_plan
}

# Pacotes _SBo desatualizados (OUTDATED) e fora da árvore (NOTINTREE)
collect_outdated() {
	local n
	OUTDATED=(); NOTINTREE=(); AHEAD=()
	for n in $(printf '%s\n' "${!INST[@]}" | sort); do
		pkg_split "${INST[$n]}"
		[ "$P_TAG" = _SBo ] || continue
		if [ -z "${I_VER[$n]}" ]; then
			NOTINTREE+=("$n")
		elif is_outdated "$n"; then
			OUTDATED+=("$n")
		elif is_ahead "$n"; then
			AHEAD+=("$n")
		fi
	done
}

cmd_check_updates() {
	local n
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
		done
		EXIT_CODE=100
	fi
	if [ ${#AHEAD[@]} -gt 0 ]; then
		echo
		echo "Instalados em versão mais nova que a árvore $TREE (mantidos):"
		for n in "${AHEAD[@]}"; do
			pkg_split "${INST[$n]}"
			printf '  %-30s %s-%s  (árvore: %s-%s)\n' "$n" "$P_VER" "$P_BUILD" "${I_VER[$n]}" "${I_BLD[$n]}"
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
	for n in "${OUTDATED[@]}"; do
		resolve "$n" 1
	done
	check_missing
	echo "Plano (árvore $TREE):"
	show_plan
	show_readme_notes
	echo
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
	choose_tree
	load_state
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
	if [ "$blocked" = 1 ] && [ "$FORCE" != on ]; then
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
		if ask "Remover também as órfãs?" s; then
			final+=("${ORPH[@]}")
		fi
	fi
	echo
	ask "Remover ${#final[@]} pacote(s)?" s || cleanup 0
	for n in "${final[@]}"; do
		info "Removendo ${INST[$n]}"
		if removepkg "${INST[$n]}"; then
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
	echo "Espaço ocupado:"
	for d in "$CACHEDIR/sources" "$OUTPUT" "$BUILDROOT"; do
		[ -e "$d" ] && du -sh "$d"
	done
	ask "Apagar fontes baixadas, pacotes gerados e diretórios de build?" n || cleanup 0
	rm -rf "$CACHEDIR/sources" "$BUILDROOT"
	[ -d "$OUTPUT" ] && find "$OUTPUT" -maxdepth 1 -name '*.t?z' -delete
	info "Cache limpo."
}

#========================================================================
# 7. INTEGRAÇÃO COM O SLACKPKG (usado pelo plugin 00slackdep.sh)
#========================================================================

# Pacote instalado que veio do SBo (tag _SBo ou registrado pelo slackdep)?
is_sbo_installed() {
	[ -n "${INST[$1]}" ] || return 1
	[ -n "${REG_REASON[$1]}" ] && return 0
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
