#!/bin/sh
# remove-docker.sh
# Remove o pacote docker instalado, para o serviço e limpa o bloco
# adicionado em rc.local e rc.local_shutdown.
#
# Uso: remove-docker.sh [-p]
#   -p  também apaga /var/lib/docker (imagens, contêineres e volumes).
#       Sem -p, os dados são preservados.
#
# Precisa rodar como root.

set -eu

RC_SCRIPT=/etc/rc.d/rc.docker
DATA_ROOT=/var/lib/docker
PURGE=0

while getopts "p" opt; do
    case "$opt" in
        p) PURGE=1 ;;
        *) echo "uso: $0 [-p]" >&2; exit 2 ;;
    esac
done

log() { printf '%s\n' "$*"; }
die() { printf 'ERRO: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "rode como root."

# 1. Pacote instalado?
PKG="$(ls /var/log/packages 2>/dev/null | grep -E '^docker-[0-9]' || true)"
if [ -z "$PKG" ]; then
    log "Nenhum pacote docker instalado. Nada a remover do pacote."
fi

# 2. Parar o serviço antes de qualquer remoção
if [ -x "$RC_SCRIPT" ]; then
    log "Parando o serviço..."
    "$RC_SCRIPT" stop || die "não foi possível parar o dockerd. Pare-o manualmente e rode de novo."
fi

# 3. Remover o pacote
if [ -n "$PKG" ]; then
    log "Removendo pacote: $PKG"
    removepkg docker || die "removepkg falhou."
fi

# 4. Limpar o bloco do rc.local e do rc.local_shutdown
for f in /etc/rc.d/rc.local /etc/rc.d/rc.local_shutdown; do
    if [ -f "$f" ] && grep -qF "# BEGIN rc.docker" "$f"; then
        log "Removendo bloco rc.docker de $f"
        sed -i '/^# BEGIN rc.docker/,/^# END rc.docker/d' "$f"
    fi
done

# 5. Dados: só apaga com -p
if [ "$PURGE" -eq 1 ]; then
    if [ -d "$DATA_ROOT" ]; then
        log "Apagando dados em $DATA_ROOT (-p)"
        rm -rf "$DATA_ROOT"
    fi
else
    if [ -d "$DATA_ROOT" ]; then
        log "Dados preservados em $DATA_ROOT. Use -p para apagar."
    fi
fi

# 6. Arquivos auxiliares
rm -f /var/run/docker.pid

log "Concluído."
