config() {
  NEW="$1"
  OLD="$(dirname $NEW)/$(basename $NEW .new)"
  # Se não existe a versão antiga, instala a nova
  if [ ! -r $OLD ]; then
    mv $NEW $OLD
  elif [ "$(cat $OLD | md5sum)" = "$(cat $NEW | md5sum)" ]; then
    # Idênticas: descarta a .new
    rm $NEW
  fi
  # Caso contrário, a .new fica para o administrador comparar
}

config etc/slackdep/slackdep.conf.new
config etc/slackdep/aliases.new
config etc/slackdep/upstream.new
config etc/slackdep/buildopts.new
