# Check 17 · Clúster MongoDB (replica set)

## Datos

| Nodo | IP privada | Rol | Datos |
|---|---|---|---|
| mongo1 | `172.31.16.195` | PRIMARY (prioridad 2) | `/data/mongodb` (RAID-5) |
| mongo2 | `172.31.18.195` | SECONDARY | `/var/lib/mongodb` |
| mongo3 | `172.31.28.108` | SECONDARY | `/var/lib/mongodb` |
| árbitro (en ldap01) | `172.31.28.233:27018` | ARBITER (vota, sin datos) | `/var/lib/mongo-arb` |

* MongoDB **8.0** sobre Ubuntu 24.04, replica set **`rs0`**.
* Autenticación interna entre nodos con **keyfile** (`/etc/mongodb/keyfile`, permisos 400, no se publica).
* `authorization: enabled`: usuario `admin` (rol `root`) y usuario `rocketchat`
  con `readWrite` **solo** sobre la base `rocketchat`.
* Security group: TCP 27017 (datos) y 27018 (árbitro) abiertos solo a la VPC (`172.31.0.0/16`).

## Instalación con el script

[`scripts/mongo-cluster.sh`](../scripts/mongo-cluster.sh):

```bash
# 1) En mongo1: genera el keyfile y muestra el bloque para pegar en los otros nodos
sudo ./mongo-cluster.sh clave
# 2) En mongo2 y mongo3: pegar ese bloque (crea /etc/mongodb/keyfile)
# 3) En los TRES nodos
sudo ./mongo-cluster.sh instalar
# 4) Solo en mongo1: crea rs0 y los usuarios (pide las contraseñas por teclado)
sudo ./mongo-cluster.sh iniciar 172.31.16.195 172.31.18.195 172.31.28.108
# 5) Estado
sudo ./mongo-cluster.sh estado
```

El script escribe este `/etc/mongod.conf` en cada nodo:

```yaml
storage:
  dbPath: /data/mongodb        # /var/lib/mongodb si no hay RAID en /data
net:
  port: 27017
  bindIp: 127.0.0.1,<IP privada del nodo>
replication:
  replSetName: rs0
security:
  keyFile: /etc/mongodb/keyfile
  authorization: enabled
```

## Árbitro

Las dos instancias EC2 creadas para el árbitro ("mongo arb") las terminó AWS
(límites del Learner Lab), así que el árbitro se montó en **ldap01**, que ya
estaba encendido, como una segunda instancia de `mongod` en el puerto **27018**.
Un árbitro no guarda datos, solo vota en las elecciones de PRIMARY, así que
apenas consume recursos.

`/etc/mongod-arb.conf` en ldap01 (usa el mismo keyfile que el resto de nodos):

```yaml
storage:
  dbPath: /var/lib/mongo-arb
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod-arb.log
net:
  port: 27018
  bindIp: 127.0.0.1,172.31.28.233
replication:
  replSetName: rs0
security:
  keyFile: /etc/mongodb/keyfile
```

Se arranca como servicio systemd propio, `mongod-arb`:

```bash
sudo mkdir -p /var/lib/mongo-arb && sudo chown mongodb:mongodb /var/lib/mongo-arb
sudo systemctl enable --now mongod-arb
sudo ss -tlnp | grep 27018
```

En el security group de ldap01: TCP 27018 desde `172.31.0.0/16`.

Alta en el replica set, desde el PRIMARY (como `admin`):

```javascript
// Con árbitro, MongoDB pide fijar el write concern por defecto antes de añadirlo
db.adminCommand({ setDefaultRWConcern: 1, defaultWriteConcern: { w: "majority" } })
rs.addArb("172.31.28.233:27018")
rs.status().members.forEach(m => print(m.name + "  " + m.stateStr))
// 172.31.28.233:27018  ARBITER
```

> **Nota sobre los votos:** con 3 nodos de datos más el árbitro hay **4 votos**
> (número par). La mayoría pasa a ser 3, así que el clúster sigue aguantando la
> caída de un solo nodo, igual que sin árbitro. MongoDB recomienda un número
> impar de votos; el árbitro tendría más sentido con 2 nodos de datos, o se
> podría quitar el voto a un SECONDARY (`votes: 0`) para volver a 3.

## Conexión de Rocket.Chat

Rocket.Chat ya usa este clúster. La cadena tiene esta forma (la real, con la
contraseña, está solo en `srv-chat` en un fichero con permisos restringidos):

```
mongodb://rocketchat:<CLAVE>@172.31.16.195:27017,172.31.18.195:27017,172.31.28.108:27017/rocketchat?replicaSet=rs0&authSource=admin
```

## Pruebas

| Prueba | Resultado | Evidencia |
|---|---|---|
| `rs.status()` | 1 PRIMARY + 2 SECONDARY, `health=1` | [check17-rs-status.png](../evidencias/check17-rs-status.png) |
| Árbitro en `rs.status()` | `172.31.28.233:27018  ARBITER` | [check17-arbitro.png](../evidencias/check17-arbitro.png) |
| Replicación: insertar en el PRIMARY y leer en un SECONDARY | Los documentos aparecen en el SECONDARY | [check17-replicacion.png](../evidencias/check17-replicacion.png) |
| Parar `mongod` en el PRIMARY | Un SECONDARY pasa a PRIMARY y el chat sigue funcionando | [check17-failover.png](../evidencias/check17-failover.png) |

Prueba de replicación (base `pruebas`, colección `empleados`):

```javascript
// En el PRIMARY
use pruebas
db.empleados.insertMany([
  { nombre: "Iván",   dpto: "Sistemas" },
  { nombre: "Antony", dpto: "Servicios" },
  { nombre: "Alexis", dpto: "Redes" }
])

// En un SECONDARY (mongosh -u admin -p --authenticationDatabase admin)
db.getMongo().setReadPref("secondary")
use pruebas
db.empleados.find()        // salen los mismos documentos: se han replicado
```

```bash
# failover
sudo systemctl stop mongod          # en mongo1
sudo ./mongo-cluster.sh estado      # en otro nodo: nuevo PRIMARY
sudo systemctl start mongod         # mongo1 vuelve y recupera PRIMARY (prioridad 2)
```

![rs.status](../evidencias/check17-rs-status.png)
![failover](../evidencias/check17-failover.png)
![árbitro](../evidencias/check17-arbitro.png)
![replicación](../evidencias/check17-replicacion.png)
