# index.awk — gera o índice do slackdep a partir dos arquivos .info do SBo.
#
# Uso (a partir da raiz da árvore):
#   find . -mindepth 3 -maxdepth 3 -name '*.info' -print0 | xargs -0 awk -f index.awk
#
# Saída: uma linha por SlackBuild, campos separados por \037 (unit separator):
#   NOME VERSAO BUILD LOCAL REQUIRES DOWNLOAD MD5SUM DOWNLOAD_x86_64 MD5SUM_x86_64 DESCRICAO

BEGIN { OFS = "\037" }

FNR == 1 {
	if (cur != "") emit()
	cur = FILENAME
	split("", V)
	buf = ""
}

{
	line = $0
	sub(/\r$/, "", line)
	# Linhas continuadas com barra invertida (REQUIRES, DOWNLOAD, MD5SUM...)
	if (line ~ /\\[[:space:]]*$/) {
		sub(/\\[[:space:]]*$/, "", line)
		buf = buf line " "
		next
	}
	line = buf line
	buf = ""
	if (match(line, /^[A-Za-z0-9_]+=/)) {
		k = substr(line, 1, RLENGTH - 1)
		v = substr(line, RLENGTH + 1)
		gsub(/"/, "", v)
		gsub(/[[:space:]]+/, " ", v)
		sub(/^ /, "", v)
		sub(/ $/, "", v)
		V[k] = v
	}
}

END { if (cur != "") emit() }

function emit(    dir, loc, name, desc, build, l, f) {
	dir = cur
	sub(/\/[^\/]*$/, "", dir)          # ./categoria/nome
	loc = dir
	sub(/^\.\//, "", loc)              # categoria/nome
	name = V["PRGNAM"]
	if (name == "") { name = loc; sub(/.*\//, "", name) }

	# Descrição curta: primeira linha "nome: nome (descrição)" do slack-desc
	desc = ""
	f = dir "/slack-desc"
	while ((getline l < f) > 0) {
		if (l ~ /^[^#[:space:]][^:]*:/) {
			sub(/^[^:]*:[[:space:]]*/, "", l)
			if (match(l, /\(.*\)/)) l = substr(l, RSTART + 1, RLENGTH - 2)
			desc = l
			break
		}
	}
	close(f)

	# Número de BUILD declarado no SlackBuild (detecta rebuilds sem mudança de versão)
	build = "1"
	f = dir "/" name ".SlackBuild"
	while ((getline l < f) > 0) {
		if (l ~ /^BUILD=/) {
			gsub(/[^0-9]/, "", l)
			if (l != "") build = l
			break
		}
	}
	close(f)

	gsub(/\037/, " ", desc)
	print name, V["VERSION"], build, loc, V["REQUIRES"], V["DOWNLOAD"], \
	      V["MD5SUM"], V["DOWNLOAD_x86_64"], V["MD5SUM_x86_64"], desc
}
