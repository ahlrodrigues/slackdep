#!/bin/bash
# sync-docker-mirror.sh
# Espelha a release estável mais nova do Docker Engine (binários oficiais)
# e a empacota como pacote Slackware (.txz) em um repositório local.
#
# Uso: sync-docker-mirror.sh [-m MIRROR_ROOT] [-k GPG_KEY_ID] [-n]
#   -m  diretório do espelho (padrão: /home/ahlr/Slackware/docker)
#   -k  ID da chave GPG para assinar CHECKSUMS.md5 (opcional)
#   -n  simulação: mostra a versão que seria baixada e sai
#
# Requisitos: curl, sha256sum, md5sum, tar, xz, sort, stat, grep (base do Slackware).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Checagem de ferramentas antes de qualquer download
for tool in curl sha256sum md5sum tar xz sort stat grep; do
    command -v "$tool" >/dev/null || { echo "ERRO: ferramenta ausente no PATH: $tool" >&2; exit 1; }
done

BASE_URL="https://download.docker.com/linux/static/stable/x86_64"
MIRROR_ROOT="/home/ahlr/Slackware/docker"
GPG_KEY_ID=""
DRY_RUN=0
FORCE=0
KEEP_PREVIOUS=1

while getopts "m:k:nf" opt; do
    case "$opt" in
        m) MIRROR_ROOT="$OPTARG" ;;
        k) GPG_KEY_ID="$OPTARG" ;;
        n) DRY_RUN=1 ;;
        f) FORCE=1 ;;
        *) echo "uso: $0 [-m dir] [-k gpg_key] [-n] [-f]" >&2; exit 2 ;;
    esac
done

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
die()  { log "ERRO: $*" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Descobrir a versão mais nova (somente docker-<versão>.tgz, sem variantes)
log "Lendo índice: $BASE_URL/"
curl -fsSL "$BASE_URL/" -o "$WORK/index.html" || die "falha ao ler o índice oficial"

LATEST="$(grep -oE 'docker-[0-9]+\.[0-9]+\.[0-9]+\.tgz' "$WORK/index.html" \
          | sort -u | sort -V | tail -n 1)"
[ -n "$LATEST" ] || die "nenhum docker-<versão>.tgz encontrado no índice"

VERSION="${LATEST#docker-}"
VERSION="${VERSION%.tgz}"
log "Versão mais nova no oficial: $VERSION"

if [ "$DRY_RUN" -eq 1 ]; then
    log "Simulação: nada será baixado."
    exit 0
fi

mkdir -p "$MIRROR_ROOT"
DEST="$MIRROR_ROOT/$VERSION"

# 2. Baixa só se a versão do oficial for diferente da promovida (current)
CURRENT=""
if [ -L "$MIRROR_ROOT/current" ]; then
    CURRENT="$(readlink "$MIRROR_ROOT/current")"
fi
if [ "$FORCE" -eq 0 ] && [ "$CURRENT" = "$VERSION" ] && [ -f "$MIRROR_ROOT/$VERSION/docker-$VERSION-x86_64-1.txz" ]; then
    log "Já está atualizado ($VERSION). Nenhum download."
    exit 0
fi
log "Atualização disponível: ${CURRENT:-nenhuma} -> $VERSION"

# 3. Baixar fonte e checksum oficiais
log "Baixando $LATEST e checksum"
curl -fsSL "$BASE_URL/$LATEST" -o "$WORK/$LATEST" || die "falha no download do .tgz"
curl -fsSL "$BASE_URL/$LATEST.sha256" -o "$WORK/$LATEST.sha256" || die "falha no download do .sha256"

# 4. Verificar integridade (o arquivo .sha256 traz o hash no formato "hash  nome")
(
    cd "$WORK"
    sha256sum -c "$LATEST.sha256" >/dev/null
) || die "SHA256 não confere: descartando download"
log "SHA256 verificado"

# 5. Extrair em rootfs temporário
ROOTFS="$WORK/rootfs"
mkdir -p "$ROOTFS/usr/bin"
tar -xzf "$WORK/$LATEST" -C "$WORK"
# O tarball oficial traz os binários em um diretório "docker/"
# (verificar a estrutura real na primeira execução de teste).
[ -d "$WORK/docker" ] || die "estrutura inesperada no tarball (esperado diretório docker/)"
for bin in "$WORK"/docker/*; do
    [ -f "$bin" ] && install -m 0755 "$bin" "$ROOTFS/usr/bin/"
done

# Script de controle do serviço, incluído no pacote em /etc/rc.d/rc.docker
RC_SCRIPT="$SCRIPT_DIR/rc.docker"
[ -f "$RC_SCRIPT" ] || die "rc.docker não encontrado ao lado do script: $RC_SCRIPT"
mkdir -p "$ROOTFS/etc/rc.d"
install -m 0755 "$RC_SCRIPT" "$ROOTFS/etc/rc.d/rc.docker"

# doinst.sh: adiciona o bloco do rc.docker em rc.local e rc.local_shutdown,
# uma única vez (idempotente), entre marcas BEGIN/END para remoção futura.
mkdir -p "$ROOTFS/install"
cat > "$ROOTFS/install/doinst.sh" <<'DOINST'
#!/bin/sh
MARK_BEGIN="# BEGIN rc.docker (gerenciado pelo pacote docker)"
MARK_END="# END rc.docker"

add_block() {
    file="$1"
    cmd="$2"
    if [ ! -f "$file" ]; then
        printf '#!/bin/sh\n' > "$file"
        chmod 755 "$file"
    fi
    if ! grep -qF "$MARK_BEGIN" "$file"; then
        {
            printf '\n%s\n' "$MARK_BEGIN"
            printf 'if [ -x /etc/rc.d/rc.docker ]; then\n  %s\nfi\n' "$cmd"
            printf '%s\n' "$MARK_END"
        } >> "$file"
    fi
}

add_block /etc/rc.d/rc.local "/etc/rc.d/rc.docker start"
add_block /etc/rc.d/rc.local_shutdown "/etc/rc.d/rc.docker stop"
DOINST
chmod 755 "$ROOTFS/install/doinst.sh"

# 6. Descrição do pacote e empacotamento
mkdir -p "$ROOTFS/install"
cat > "$ROOTFS/install/slack-desc" <<EOF
docker: docker (Docker Engine, binários oficiais)
docker:
docker: Docker Engine empacotado a partir dos binários estáticos oficiais.
docker: Fonte: $BASE_URL/$LATEST
docker:
docker:
docker:
docker:
docker:
docker:
docker:
EOF

PKG_NAME="docker-$VERSION-x86_64-1.txz"
mkdir -p "$WORK/out"
(
    cd "$ROOTFS"
    # Pacote Slackware é um tar.xz; dono forçado para root:root,
    # assim o script roda como usuário comum, sem root e sem makepkg no PATH.
    tar --owner=0 --group=0 --numeric-owner -cf - . | xz -9 > "$WORK/out/$PKG_NAME"
) || die "falha ao gerar o pacote"
log "Pacote gerado: $PKG_NAME"

# 7. Montar o repositório: índice, checksums, assinatura, manifesto
rm -rf "$DEST.tmp"
mkdir -p "$DEST.tmp"
cp "$WORK/out/$PKG_NAME" "$DEST.tmp/"
cp "$WORK/$LATEST" "$WORK/$LATEST.sha256" "$DEST.tmp/"

(
    cd "$DEST.tmp"
    md5sum "$PKG_NAME" > CHECKSUMS.md5
)

PKG_SIZE="$(stat -c %s "$DEST.tmp/$PKG_NAME")"
cat > "$DEST.tmp/PACKAGES.TXT" <<EOF
PACKAGE NAME:  $PKG_NAME
PACKAGE LOCATION:  ./$VERSION
PACKAGE SIZE (compressed):  $((PKG_SIZE / 1024)) K
PACKAGE SIZE (uncompressed):  unknown
PACKAGE REQUIRED:
PACKAGE CONFLICTS:
PACKAGE SUGGESTS:
PACKAGE DESCRIPTION:
docker: docker (Docker Engine, binários oficiais)

EOF

if [ -n "$GPG_KEY_ID" ]; then
    gpg --batch --yes --local-user "$GPG_KEY_ID" --detach-sign --armor \
        -o "$DEST.tmp/CHECKSUMS.md5.asc" "$DEST.tmp/CHECKSUMS.md5" \
        || die "falha ao assinar CHECKSUMS.md5"
    log "CHECKSUMS.md5 assinado"
else
    log "AVISO: sem GPG_KEY, CHECKSUMS.md5 ficou sem assinatura"
fi

printf '%s  %s  origem=%s\n' "$(date -u '+%F %T UTC')" "$VERSION" "$BASE_URL/$LATEST" \
    >> "$MIRROR_ROOT/MANIFEST"

# 8. Promoção atômica
rm -rf "$DEST"
mv "$DEST.tmp" "$DEST"
ln -sfn "$VERSION" "$MIRROR_ROOT/current.new"
mv -T "$MIRROR_ROOT/current.new" "$MIRROR_ROOT/current"
cp -f "$DEST/PACKAGES.TXT" "$MIRROR_ROOT/PACKAGES.TXT"
cp -f "$DEST/CHECKSUMS.md5" "$MIRROR_ROOT/CHECKSUMS.md5"
[ -f "$DEST/CHECKSUMS.md5.asc" ] && cp -f "$DEST/CHECKSUMS.md5.asc" "$MIRROR_ROOT/CHECKSUMS.md5.asc"
log "Promovido: current -> $VERSION"

# 9. Limpeza: manter a versão anterior como rollback
mapfile -t ALL < <(cd "$MIRROR_ROOT" && ls -d [0-9]*.[0-9]*.[0-9]* 2>/dev/null | sort -V)
TOTAL=${#ALL[@]}
REMOVE_COUNT=$(( TOTAL - (KEEP_PREVIOUS + 1) ))
if [ "$REMOVE_COUNT" -gt 0 ]; then
    for old in "${ALL[@]:0:$REMOVE_COUNT}"; do
        log "Removendo versão antiga: $old"
        rm -rf "$MIRROR_ROOT/$old"
    done
fi

log "Concluído."
