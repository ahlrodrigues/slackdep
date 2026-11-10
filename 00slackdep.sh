# /usr/libexec/slackpkg/functions.d/00slackdep.sh
#
# Plugin do slackdep para o slackpkg.
#
# Faz os comandos do próprio slackpkg atenderem também os SlackBuilds do
# SBo, com resolução de dependências, do mesmo jeito que o slackpkg+ faz
# com repositórios de terceiros:
#
#   slackpkg install qgis            compila qgis e as dependências
#   slackpkg install current:qgis    força a árvore "current" (como repo:pacote)
#   slackpkg install sbo:rclone      força o SBo mesmo existindo binário
#   slackpkg upgrade rclone          atualiza um pacote _SBo
#   slackpkg remove qgis             remove, avisa dependentes, oferece órfãos
#   slackpkg search / info / download / update / check-updates / upgrade-all
#   slackpkg generate-template / install-template / remove-template
#
# Funcionamento:
#   * Carrega ANTES do slackpkgplus.sh (por isso o "00"), separando os
#     SlackBuilds dos argumentos antes que o slackpkg+ os processe.
#   * O trabalho é feito pelo /usr/sbin/slackdep, em processo separado:
#     slackpkg e slackdep têm funções e variáveis com o mesmo nome
#     (cleanup, WORKDIR, CONF...) e não podem dividir o mesmo shell.
#   * Comandos que o slackpkg/slackpkg+ encerram por conta própria (search,
#     update, check-updates, upgrade-all e os *-template) recebem a parte
#     do SBo na saída do programa (trap EXIT).
#   * Depois de um upgrade-all que atualize binários, roda o
#     "slackdep check-libs" antes de atualizar os SlackBuilds.
#
# Para desativar (convenção do slackpkg para functions.d):
#   chmod -x /usr/libexec/slackpkg/functions.d/00slackdep.sh

SLACKDEP_BIN=${SLACKDEP_BIN:-/usr/sbin/slackdep}

# SLACKDEP_NESTED: o próprio slackdep chamando o slackpkg para instalar
# dependências binárias. Nesse caso o plugin não interfere.
if [ -z "$SLACKDEP_NESTED" ] && [ -x "$SLACKDEP_BIN" ]; then

	# Variáveis do slackpkg com o mesmo nome das do slackdep não podem vazar
	# para ele (WORKDIR=/var/lib/slackpkg, por exemplo); BATCH e
	# DEFAULT_ANSWER seguem como opções explícitas.
	_slackdep() {
		env -u CONF -u WORKDIR -u CHECKMD5 -u BATCH -u DEFAULT_ANSWER -u TMPDIR \
			SLACKDEP_NESTED=1 "$SLACKDEP_BIN" \
			-batch="${BATCH:-off}" -default_answer="${DEFAULT_ANSWER:-n}" "$@"
	}

	# Separa os argumentos: _SD_SBO ("árvore:nome") e _SD_REST (para o slackpkg)
	_slackdep_route() {
		local kind a b out lines=0 want=$(( $# - 1 ))
		_SD_SBO=()
		_SD_REST=""
		out=$(_slackdep _route "$@" 2>/dev/null)
		while read -r kind a b; do
			case "$kind" in
				sbo) _SD_SBO+=("$a:$b"); lines=$((lines + 1)) ;;
				pkg) _SD_REST+="${_SD_REST:+ }$a"; lines=$((lines + 1)) ;;
			esac
		done <<<"$out"
		# Qualquer resposta incompleta: não mexe em nada
		if [ "$lines" -ne "$want" ]; then
			_SD_SBO=()
			_SD_REST=""
			return 1
		fi
	}

	# Executa um comando do slackdep para os itens SBo, agrupados por árvore.
	# $2 (opcional) = árvore para itens sem prefixo (ex.: auto nas consultas)
	_slackdep_run() {
		local cmd=$1 deftree=$2 item t rc=0
		local -A bytree=()
		for item in "${_SD_SBO[@]}"; do
			t=${item%%:*}
			bytree[$t]+=" ${item#*:}"
		done
		for t in "${!bytree[@]}"; do
			if [ "$t" = - ] && [ -n "$deftree" ]; then
				_slackdep -tree="$deftree" "$cmd" ${bytree[$t]} || rc=$?
			elif [ "$t" = - ]; then
				_slackdep "$cmd" ${bytree[$t]} || rc=$?
			else
				_slackdep -tree="$t" "$cmd" ${bytree[$t]} || rc=$?
			fi
		done
		return $rc
	}

	_slackdep_names() {
		local item s=""
		for item in "${_SD_SBO[@]}"; do s+="${s:+ }${item#*:}"; done
		echo "$s"
	}

	#--------------------------------------------------------------------
	# Comandos com argumentos: o SBo é atendido agora; o resto segue
	# para o slackpkg/slackpkg+. Se não sobrar nada, encerra aqui.
	#
	case "$CMD" in
		install|reinstall|upgrade|remove|download)
			if _slackdep_route "$CMD" $INPUTLIST && [ ${#_SD_SBO[@]} -gt 0 ]; then
				echo -e "\nslackdep: SlackBuilds do SBo: $(_slackdep_names)\n"
				_slackdep_run "$CMD"
				_SD_RC=$?
				INPUTLIST=$_SD_REST
				if [ -z "$INPUTLIST" ]; then
					EXIT_CODE=$_SD_RC
					cleanup
				fi
				echo -e "\nslackdep: seguindo com o slackpkg para: $INPUTLIST\n"
			fi
		;;
		info)
			if _slackdep_route info "$ARG" && [ ${#_SD_SBO[@]} -gt 0 ]; then
				_slackdep_run info auto
				EXIT_CODE=$?
				cleanup
			fi
		;;
	esac

	#--------------------------------------------------------------------
	# Comandos que o slackpkg encerra sozinho: parte do SBo no final.
	#
	_slackdep_at_exit() {
		local rc=$? sdrc
		trap - EXIT
		[ -n "$_SD_INTERRUPTED" ] && exit $rc
		case "$CMD" in
			search)
				echo
				_slackdep -tree=auto search "${ARG//,/}"
			;;
			update)
				if [ "$UPARG" != gpg ]; then
					echo
					_slackdep update downloaded
				fi
			;;
			check-updates)
				_slackdep -tree=auto check-updates
				sdrc=$?
				[ "$sdrc" = 100 ] && [ "$rc" = 0 ] && rc=100
			;;
			generate-template)
				# O slackpkg só grava o que está na lista de pacotes dele:
				# o slackdep completa o template com os SlackBuilds
				[ -e "$TEMPLATEDIR/$ARG.template" ] && { echo; _slackdep generate-template "$ARG"; }
			;;
			install-template)
				# Binários primeiro (slackpkg); depois os SlackBuilds do template
				[ -e "$TEMPLATEDIR/$ARG.template" ] && { echo; _slackdep install-template "$ARG"; }
			;;
			remove-template)
				[ -e "$TEMPLATEDIR/$ARG.template" ] && { echo; _slackdep remove-template "$ARG"; }
			;;
			upgrade-all)
				# Sem binários a atualizar, ou atualização aceita: segue para o
				# SBo. Se o usuário recusou a lista de binários, para tudo.
				if [ -z "$LIST" ] || [ -n "$SHOWLIST" ]; then
					echo
					# Binários atualizados: algum pacote do SBo ficou apontando
					# para uma biblioteca que mudou de soname?
					[ -n "$SHOWLIST" ] && { _slackdep check-libs; echo; }
					_slackdep upgrade-all
				fi
			;;
		esac
		exit $rc
	}

	case "$CMD" in
		search|update|check-updates|upgrade-all|generate-template|install-template|remove-template)
			# Ctrl+C não deve disparar a parte do SBo
			trap '_sd_e=$?; _SD_INTERRUPTED=1; (exit $_sd_e); cleanup' 2 14 15
			trap _slackdep_at_exit EXIT
		;;
	esac
fi
