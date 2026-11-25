# flatpak-functions.sh — apps do Flathub pelo flatpak do sistema
#
# Comando: slackdep flatpak search|info|install|remove|update|list|apply
#
# O slackdep não resolve dependências de apps flatpak: o próprio flatpak
# instala os runtimes. Aqui ele só repassa os comandos para o flatpak do
# sistema (/var/lib/flatpak), garante o remote flathub, simula com
# -dry_run=on e registra cada ação em $LOGDIR/flatpak.log.
#
# apply instala os apps listados em $CONF/flatpak.list (um ID por linha;
# "#" começa comentário), para reproduzir a configuração em outra máquina.

FLATPAK_REMOTE=flathub
FLATPAK_URL=https://dl.flathub.org/repo/flathub.flatpakrepo

flatpak_need() {
	command -v flatpak >/dev/null 2>&1 ||
		die "O flatpak não está instalado. Rode: slackdep install flatpak"
}

# Verdadeiro se o app está instalado no sistema
flatpak_installed() {
	flatpak info --system "$1" >/dev/null 2>&1
}

# Versão e download do app no remote, em inglês para o sed
flatpak_summary() {
	LC_ALL=C flatpak remote-info "$FLATPAK_REMOTE" "$1" 2>/dev/null |
		sed -n 's/^ *\(Version\|Download\): */\1 /p' | paste -sd' ' -
}

flatpak_log() {
	mkdir -p "$LOGDIR" 2>/dev/null
	printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOGDIR/flatpak.log"
}

# Garante o remote flathub no sistema (na simulação só avisa)
flatpak_remote() {
	flatpak remotes --system --columns=name 2>/dev/null | grep -qx "$FLATPAK_REMOTE" && return 0
	if [ "$DRY_RUN" = on ]; then
		warn "O remote $FLATPAK_REMOTE não está configurado; seria adicionado."
		return 0
	fi
	info "Adicionando o remote $FLATPAK_REMOTE ao sistema"
	flatpak remote-add --system --if-not-exists "$FLATPAK_REMOTE" "$FLATPAK_URL" ||
		die "Não foi possível adicionar o remote $FLATPAK_REMOTE."
}

# Ações que alteram o sistema: root e trava (a simulação dispensa os dois)
flatpak_prepare() {
	[ "$DRY_RUN" = on ] && return 0
	need_root
	take_lock
}

# Apps flatpak do sistema com atualização pendente no remote. Usado pelo
# check-updates; define FLATPAK_UPDATES com a quantidade (0 se não há flatpak).
flatpak_check_updates() {
	FLATPAK_UPDATES=0
	command -v flatpak >/dev/null 2>&1 || return 0
	local app ver br x
	local -A cur=()
	local -a lista=()
	while IFS=$'\t' read -r app ver; do
		[ -n "$app" ] && cur[$app]=$ver
	done < <(flatpak list --app --system --columns=application,version 2>/dev/null)
	while IFS=$'\t' read -r app ver br; do
		[ -n "$app" ] && lista+=("$app|$ver")
	done < <(flatpak remote-ls --updates --system --columns=application,version,branch 2>/dev/null)
	FLATPAK_UPDATES=${#lista[@]}
	[ "$FLATPAK_UPDATES" -gt 0 ] || return 0
	echo
	echo "Atualizações de apps flatpak (sistema):"
	for x in "${lista[@]}"; do
		app=${x%%|*}
		ver=${x#*|}
		printf '  %-40s %s -> %s%s%s\n' "$app" "${cur[$app]:-?}" "$c_red" "$ver" "$c_off"
	done
	echo "  Para atualizar: slackdep flatpak update"
}

cmd_flatpak() {
	local sub=${1:-} app line lista out
	local apps=() todo=() ok=()
	[ $# -gt 0 ] && shift
	flatpak_need

	case "$sub" in
		search)
			[ $# -ge 1 ] || die "Uso: slackdep flatpak search TERMO"
			flatpak search "$@"
			;;

		info)
			[ $# -ge 1 ] || die "Uso: slackdep flatpak info APP"
			LC_ALL=C flatpak remote-info "$FLATPAK_REMOTE" "$1" 2>/dev/null ||
				die "App não encontrado no remote $FLATPAK_REMOTE: $1"
			;;

		install)
			[ $# -ge 1 ] || die "Uso: slackdep flatpak install APP..."
			flatpak_prepare
			flatpak_remote
			for app in "$@"; do
				if flatpak_installed "$app"; then
					printf '  [%s%-10s%s] %s  %s\n' "$c_grn" "instalado" "$c_off" "$app" "${c_gry}(já no sistema)${c_off}"
				else
					todo+=("$app")
					printf '  [%s%-10s%s] %s  %s\n' "$c_blu" "instalar" "$c_off" "$app" "${c_gry}$(flatpak_summary "$app")${c_off}"
				fi
			done
			if [ ${#todo[@]} -eq 0 ]; then
				echo "nada a fazer."
				return 0
			fi
			if [ "$DRY_RUN" = on ]; then
				dry_run_end
				return 0
			fi
			info "Instalando no sistema: ${todo[*]}"
			flatpak install --system -y "$FLATPAK_REMOTE" "${todo[@]}" ||
				{ flatpak_log "FALHOU install ${todo[*]}"; die "flatpak install falhou."; }
			flatpak_log "install ${todo[*]}"
			;;

		remove)
			[ $# -ge 1 ] || die "Uso: slackdep flatpak remove APP..."
			flatpak_prepare
			for app in "$@"; do
				if flatpak_installed "$app"; then
					ok+=("$app")
					printf '  [%s%-10s%s] %s\n' "$c_red" "remover" "$c_off" "$app"
				else
					printf '  [%s%-10s%s] %s  %s\n' "$c_gry" "ausente" "$c_off" "$app" "(não instalado no sistema)"
				fi
			done
			if [ ${#ok[@]} -eq 0 ]; then
				echo "nada a fazer."
				return 0
			fi
			if [ "$DRY_RUN" = on ]; then
				dry_run_end
				return 0
			fi
			info "Removendo do sistema: ${ok[*]}"
			flatpak uninstall --system -y "${ok[@]}" ||
				{ flatpak_log "FALHOU remove ${ok[*]}"; die "flatpak uninstall falhou."; }
			flatpak_log "remove ${ok[*]}"
			;;

		update)
			flatpak_prepare
			if [ "$DRY_RUN" = on ]; then
				out=$(flatpak remote-ls --updates --system 2>/dev/null)
				if [ -n "$out" ]; then
					echo "Atualizações pendentes:"
					echo "$out"
				else
					echo "Nenhuma atualização pendente."
				fi
				dry_run_end
				return 0
			fi
			info "Atualizando apps flatpak do sistema"
			flatpak update --system -y "$@" ||
				{ flatpak_log "FALHOU update $*"; die "flatpak update falhou."; }
			flatpak_log "update ${*:-todos}"
			;;

		list)
			flatpak list --app --system --columns=application,version,branch,origin
			;;

		apply)
			lista=${FLATPAK_LIST:-$CONF/flatpak.list}
			[ -r "$lista" ] || die "Lista não encontrada: $lista (um ID de app por linha; # comenta)."
			while read -r line; do
				line=${line%%#*}
				line=${line//[[:space:]]/}
				[ -n "$line" ] && apps+=("$line")
			done < "$lista"
			if [ ${#apps[@]} -eq 0 ]; then
				echo "A lista não tem apps."
				return 0
			fi
			cmd_flatpak install "${apps[@]}"
			;;

		*)
			die "Uso: slackdep flatpak search|info|install|remove|update|list|apply (veja: slackdep help)"
			;;
	esac
}
