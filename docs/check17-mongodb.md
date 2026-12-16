# Check 17 · Clúster MongoDB (replica set)

## Datos

| Nodo | IP privada | Rol | Datos |
|---|---|---|---|
| mongo1 | `172.31.16.195` | PRIMARY (prioridad 2) | `/data/mongodb` (RAID-5) |
| mongo2 | `172.31.18.195` | SECONDARY | `/var/lib/mongodb` |
| mongo3 | `172.31.28.108` | SECONDARY | `/var/lib/mongodb` |

* MongoDB **8.0** sobre Ubuntu 24.04, replica set **`rs0`**.
* Autenticación interna entre nodos con **keyfile** (`/etc/mongodb/keyfile`, permisos 400, no se publica).
* `authorization: enabled`: usuario `admin` (rol `root`) y usuario `rocketchat`
  con `readWrite` **solo** sobre la base `rocketchat`.
* Security group: TCP 27017 abierto solo a la VPC (`172.31.0.0/16`).
* **Sin TLS en MongoDB:** el tráfico entre nodos y con Rocket.Chat va dentro de la VPC privada, protegido por keyfile, usuarios con contraseña y el security group. LDAPS y HTTPS de Rocket.Chat sí van cifrados con TLS.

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

## Árbitro (probado y retirado)

Se llegó a añadir un árbitro (`mongod` en ldap01, puerto 27018, `rs.addArb`), y
`rs.status()` lo mostraba como `ARBITER` ([captura](../evidencias/check17-arbitro.png)).
Con 3 nodos de datos ya hay mayoría impar (3 votos), y el árbitro dejaba 4 votos,
un número par que no añade tolerancia a fallos. Por indicación del profesor **se
retiró**, y el clúster final tiene 3 nodos de datos.

```javascript
// En el PRIMARY
rs.remove("172.31.28.233:27018")
```

```bash
# En ldap01
sudo systemctl disable --now mongod-arb
sudo rm -rf /var/lib/mongo-arb /etc/mongod-arb.conf
# y quitar la regla 27018 del security group
```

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
![replicación](../evidencias/check17-replicacion.png)
