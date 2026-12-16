#!/usr/bin/env bash
# Clúster MongoDB 8.0 (replica set rs0) para Rocket.Chat - Reto 2 AlmiTel, check 17.
# Ubuntu 24.04. Ejecutar con sudo.
#
#   1) En mongo1:               sudo ./mongo-cluster.sh clave
#        -> crea /etc/mongodb/keyfile y lo muestra para copiarlo a los otros nodos.
#   2) En los otros nodos:      pega el keyfile en /etc/mongodb/keyfile (el script te dice cómo).
#   3) En CADA nodo (1, 2, 3):  sudo ./mongo-cluster.sh instalar
#   4) Solo en mongo1:          sudo ./mongo-cluster.sh iniciar <IP1> <IP2> <IP3>
#        -> crea el replica set, el usuario admin y el usuario rocketchat (pide las contraseñas).
#   5) Comprobar:               sudo ./mongo-cluster.sh estado
set -euo pipefail
RS=rs0
KEY=/etc/mongodb/keyfile
[ "$(id -u)" -eq 0 ] || { echo "Ejecuta con sudo"; exit 1; }

clave() {
  mkdir -p /etc/mongodb
  [ -s "$KEY" ] || openssl rand -base64 756 > "$KEY"
  chmod 400 "$KEY"
  echo "== Copia este bloque y pégalo tal cual en mongo2 y mongo3 =="
  echo "sudo mkdir -p /etc/mongodb && sudo tee $KEY > /dev/null <<'FIN'"
  cat "$KEY"
  echo "FIN"
}

instalar() {
  [ -s "$KEY" ] || { echo "Falta $KEY: haz primero el paso 'clave' (y pégalo en este nodo)"; exit 1; }
  apt-get update -q && apt-get install -y -q gnupg curl
  curl -fsSL https://www.mongodb.org/static/pgp/server-8.0.asc | gpg --yes -o /usr/share/keyrings/mongodb-server-8.0.gpg --dearmor
  echo "deb [ arch=amd64,arm64 signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg ] https://repo.mongodb.org/apt/ubuntu noble/mongodb-org/8.0 multiverse" \
    > /etc/apt/sources.list.d/mongodb-org-8.0.list
  apt-get update -q && apt-get install -y -q mongodb-org

  # Datos en el RAID-5 si este nodo lo tiene montado en /data
  DBPATH=/var/lib/mongodb
  if mountpoint -q /data; then DBPATH=/data/mongodb; fi
  mkdir -p "$DBPATH" && chown -R mongodb:mongodb "$DBPATH"
  chown mongodb:mongodb "$KEY"; chmod 400 "$KEY"

  IP=$(hostname -I | awk '{print $1}')
  [ -f /etc/mongod.conf.orig ] || cp /etc/mongod.conf /etc/mongod.conf.orig
  cat > /etc/mongod.conf <<CONF
storage:
  dbPath: $DBPATH
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod.log
net:
  port: 27017
  bindIp: 127.0.0.1,$IP
processManagement:
  timeZoneInfo: /usr/share/zoneinfo
replication:
  replSetName: $RS
security:
  keyFile: $KEY
  authorization: enabled
CONF
  systemctl enable --now mongod
  systemctl restart mongod
  sleep 3
  systemctl is-active mongod && echo "mongod OK en $IP:27017, datos en $DBPATH"
}

iniciar() {
  [ $# -eq 3 ] || { echo "Uso: $0 iniciar <IP1> <IP2> <IP3>"; exit 1; }
  mongosh --quiet --eval "rs.initiate({_id:'$RS', members:[{_id:0,host:'$1:27017',priority:2},{_id:1,host:'$2:27017'},{_id:2,host:'$3:27017'}]})"
  echo "Esperando a que este nodo sea PRIMARY..."
  for _ in $(seq 30); do
    mongosh --quiet --eval 'db.hello().isWritablePrimary' 2>/dev/null | grep -q true && break; sleep 2
  done
  echo "== Usuario administrador (root del clúster) =="
  read -rp "Nombre del admin [admin]: " ADM; ADM=${ADM:-admin}
  mongosh --quiet admin --eval "db.createUser({user:'$ADM', pwd: passwordPrompt(), roles:[{role:'root', db:'admin'}]})"
  echo "== Usuario rocketchat (solo readWrite sobre la base rocketchat) =="
  mongosh --quiet -u "$ADM" -p --authenticationDatabase admin admin \
    --eval "db.createUser({user:'rocketchat', pwd: passwordPrompt(), roles:[{role:'readWrite', db:'rocketchat'}]})"
  echo
  echo "Cadena para Antony (pon la contraseña de rocketchat y mándala por privado):"
  echo "mongodb://rocketchat:<CLAVE>@$1:27017,$2:27017,$3:27017/rocketchat?replicaSet=$RS&authSource=admin"
}

estado() {
  read -rp "Usuario admin [admin]: " ADM; ADM=${ADM:-admin}
  mongosh --quiet -u "$ADM" -p --authenticationDatabase admin \
    --eval 'print("MongoDB " + db.version()); rs.status().members.forEach(m => print(m.name + "  " + m.stateStr + "  health=" + m.health))'
}

case "${1:-}" in
  clave) clave ;;
  instalar) instalar ;;
  iniciar) shift; iniciar "$@" ;;
  estado) estado ;;
  *) sed -n '2,15p' "$0" ;;
esac
