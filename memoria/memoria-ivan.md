---
title: "Reto 2 AlmiTel · Memoria técnica"
subtitle: "Parte de Iván: checks 5 (LDAP), 6 (RAID-5), 17 (clúster MongoDB) y 18 (Rocket.Chat con LDAP)"
date: "Diciembre de 2026"
lang: es-ES
toc-title: "Índice"
---

# Introducción

Esta memoria recoge el trabajo realizado por Iván en el Reto 2 de AlmiTel. Cubre cuatro
checks del reparto que, juntos, forman el servicio de chat interno de la empresa:

| Check | Servicio | Para qué sirve en AlmiTel |
|---|---|---|
| 5 | Directorio OpenLDAP con LDAPS | Guarda los usuarios y grupos de la empresa en un único sitio. Los servicios comprueban las contraseñas contra él. |
| 6 | RAID-5 por software | Protege los datos frente a la avería de un disco. |
| 17 | Clúster MongoDB (replica set) | Base de datos de Rocket.Chat con varias copias, para que el chat siga funcionando si cae un servidor. |
| 18 | Rocket.Chat con LDAP | Chat interno al que se entra con el usuario y la contraseña del LDAP, sin cuentas propias. |

Todo está desplegado en instancias EC2 de AWS (Ubuntu) dentro de la misma VPC privada
(`172.31.0.0/16`). Los certificados los firma la CA de la empresa, **AlmiTel Root CA**.

Los scripts, ficheros de configuración y capturas están en el repositorio
<https://github.com/rretooplomo/Almitel-Ivan>. En ningún documento ni en el repositorio
aparecen contraseñas, keyfiles ni claves privadas.

## Arquitectura

```
Usuario
  │ HTTPS (TLS)
  ▼
Rocket.Chat 9.x  (srv-chat)
  │
  ├── LDAPS 636 (TLS) ──► OpenLDAP  (ldap01)
  │                       dc=almitel,dc=lan
  │
  └── 27017 (VPC, keyfile + usuario) ──► MongoDB 8.0 rs0
                          mongo1 PRIMARY (RAID-5 /data)
                          mongo2 SECONDARY
                          mongo3 SECONDARY
```

| Máquina | IP privada | Función |
|---|---|---|
| ldap01 | 172.31.28.233 | OpenLDAP (LDAP 389, LDAPS 636) |
| mongo1 | 172.31.16.195 | MongoDB PRIMARY + RAID-5 en `/data` |
| mongo2 | 172.31.18.195 | MongoDB SECONDARY |
| mongo3 | 172.31.28.108 | MongoDB SECONDARY |
| srv-chat | 172.31.90.49 | Rocket.Chat (instalado por Antony) |

# Check 5 · Directorio OpenLDAP con LDAPS

## Objetivo

Tener un directorio central de usuarios (OpenLDAP) al que los servicios se conecten de forma
cifrada (LDAPS) y con los permisos mínimos.

## Estructura del directorio

* Base DN: `dc=almitel,dc=lan`
* `ou=usuarios`: empleados (`inetOrgPerson`, con `uid`, `cn` y `mail`).
* `ou=grupos`: grupos; entre ellos `cn=rocketchat` (`groupOfNames`), que son los usuarios
  autorizados a entrar en el chat.
* `ou=servicios`: cuentas de servicio; `cn=rocketchat` es la que usa Rocket.Chat para buscar usuarios.

## LDAPS con la AlmiTel Root CA

El servidor ya escuchaba en 389 y 636, pero su certificado lo había firmado otra CA
(«AlmiTel CA», CN `ldap01.almitel.lan`), así que Rocket.Chat no podía confiar en él. Se
generó un certificado nuevo:

1. En ldap01 se creó la clave privada y la petición (CSR), con el nombre y la IP en el SAN.
   La clave nunca sale del servidor:

```bash
sudo openssl req -new -newkey rsa:2048 -nodes -keyout ldap.key -out ldap.csr \
  -subj "/C=ES/O=AlmiTel/CN=ldap.almitel.internal" \
  -addext "subjectAltName=DNS:ldap.almitel.internal,IP:172.31.28.233"
```

2. Antony la firmó con la AlmiTel Root CA en `srv-servicios`.
3. Certificado, CA y clave en `/etc/ldap/certs/` (`root:openldap`, clave con permisos 640).
   Los certificados antiguos se guardaron en `/etc/ldap/tls/`.
4. Se aplicó la configuración TLS en `cn=config` (`olcTLSCACertificateFile`,
   `olcTLSCertificateFile`, `olcTLSCertificateKeyFile`) y se activó `ldaps:///` en
   `/etc/default/slapd`.

Comprobación desde srv-chat:

```bash
openssl s_client -connect ldap.almitel.internal:636 -servername ldap.almitel.internal \
  -CAfile almitel-ca.crt </dev/null | grep "Verify return code"
# Verify return code: 0 (ok)
```

## Permisos (ACL)

* Contraseñas (`userPassword`): cada usuario puede cambiar la suya y el resto solo puede
  usarla para autenticarse (`by * auth`), nunca leerla.
* Resto del directorio: solo lo leen usuarios autenticados (`by users read by * none`).
  Sin usuario y contraseña no se ve nada.
* La cuenta de servicio `cn=rocketchat,ou=servicios` es de solo lectura y no ve los hashes.

## Red

En el security group de ldap01 el puerto 636 solo está abierto a la red interna. El 389 no
está abierto a Internet.

# Check 6 · RAID-5 por software

## Objetivo

Proteger los datos frente a la avería de un disco. RAID-5 reparte los datos y la paridad
entre tres discos: si falla uno, el sistema sigue funcionando y se puede reconstruir.

## Implementación

* Servidor: mongo1.
* Tres volúmenes EBS unidos con `mdadm` en `/dev/md0` (nivel 5), formateado en ext4 y
  montado en `/data`.
* Persistente tras reinicio: array en `/etc/mdadm/mdadm.conf` y montaje en `/etc/fstab` por UUID.
* Uso: los datos de MongoDB de mongo1 están en `/data/mongodb`, así que la base de datos
  del chat queda protegida por el RAID.

```bash
sudo mdadm --create /dev/md0 --level=5 --raid-devices=3 <disco1> <disco2> <disco3>
sudo mkfs.ext4 /dev/md0
sudo mount /dev/md0 /data
sudo mdadm --detail --scan | sudo tee -a /etc/mdadm/mdadm.conf
```

## Pruebas

* `cat /proc/mdstat` y `sudo mdadm --detail /dev/md0` muestran el array `clean` con 3 discos activos.
* Prueba de fallo (para la demostración): `mdadm --fail` sobre un disco deja el array `degraded` pero los datos
  siguen accesibles. Con `--remove` y `--add` se reconstruye hasta volver a `[UUU]`.

# Check 17 · Clúster MongoDB (replica set)

## Objetivo

Rocket.Chat guarda todo (usuarios, mensajes, canales) en MongoDB. Con un replica set hay
tres copias de los datos en tres servidores. Si cae el PRIMARY, los otros eligen un nuevo
PRIMARY en segundos y el chat sigue funcionando.

## Implementación

* MongoDB 8.0 en Ubuntu 24.04, replica set `rs0` con tres nodos de datos:
  mongo1 (PRIMARY, prioridad 2, datos en el RAID-5), mongo2 y mongo3 (SECONDARY).
* Instalado con el script propio `scripts/mongo-cluster.sh`, que tiene cuatro pasos:
  `clave` (genera el keyfile), `instalar` (repositorio oficial, `mongod.conf` y servicio),
  `iniciar` (crea `rs0` y los usuarios) y `estado`.
* Seguridad:
  * Los nodos se autentican entre sí con un **keyfile** compartido (`/etc/mongodb/keyfile`, permisos 400).
  * `authorization: enabled`: usuario `admin` (rol `root`) y usuario `rocketchat`, que solo
    tiene `readWrite` sobre la base `rocketchat`.
  * `bindIp` limitado a localhost y la IP privada. Security group: 27017 solo desde la VPC.
* Rocket.Chat se migró de un MongoDB temporal a este clúster. Su `MONGO_URL` incluye los
  tres nodos y `replicaSet=rs0`, y está guardada solo en srv-chat con permisos restringidos.

Configuración de cada nodo (`/etc/mongod.conf`):

```yaml
storage:
  dbPath: /data/mongodb          # /var/lib/mongodb en mongo2 y mongo3
net:
  port: 27017
  bindIp: 127.0.0.1,<IP privada del nodo>
replication:
  replSetName: rs0
security:
  keyFile: /etc/mongodb/keyfile
  authorization: enabled
```

## Pruebas

**Estado del clúster.** Un PRIMARY y dos SECONDARY, todos con `health=1`:

![Estado del replica set](../evidencias/check17-rs-status.png)

**Replicación.** Se insertaron documentos en el PRIMARY y se leyeron en un SECONDARY:

```javascript
// PRIMARY
use pruebas
db.empleados.insertMany([
  { nombre: "Iván",   dpto: "Sistemas" },
  { nombre: "Antony", dpto: "Servicios" },
  { nombre: "Alexis", dpto: "Redes" }
])
// SECONDARY
db.getMongo().setReadPref("secondary")
use pruebas
db.empleados.find()
```

![Lectura de los datos replicados en un SECONDARY](../evidencias/check17-replicacion.png)

**Failover.** Al parar `mongod` en mongo1, mongo2 pasó a PRIMARY automáticamente. Al volver
mongo1, recupera el PRIMARY porque tiene más prioridad:

![Failover: mongo1 caído y mongo2 PRIMARY](../evidencias/check17-failover.png)

## Árbitro (probado y retirado)

Se probó a añadir un árbitro en ldap01 (puerto 27018). Con tres nodos de datos ya hay un
número impar de votos (3), y el árbitro los dejaba en 4, un número par que no aporta
tolerancia a fallos. Por indicación del profesor se retiró (`rs.remove`) y el clúster
final queda con tres nodos de datos.

# Check 18 · Rocket.Chat con LDAP

## Objetivo

Que los empleados entren en el chat interno con su usuario y contraseña del LDAP. Así no
hay contraseñas duplicadas, y un alta, una baja o un cambio de contraseña en el LDAP vale
también para el chat. Solo pueden entrar los miembros del grupo `cn=rocketchat`.

## Configuración (Administración → Configuración → LDAP)

| Ajuste | Valor |
|---|---|
| Host / Puerto | `ldap.almitel.internal` / `636` |
| Cifrado | SSL/LDAPS, con la AlmiTel Root CA pegada en *CA Cert* y *Reject Unauthorized* activado |
| Cuenta de búsqueda | `cn=rocketchat,ou=servicios,dc=almitel,dc=lan` |
| Base DN | `dc=almitel,dc=lan` |
| Filtro | `(objectClass=inetOrgPerson)` |
| Campo de usuario | `uid` |
| Grupo permitido | `cn=rocketchat,ou=grupos,dc=almitel,dc=lan` |
| Sincronización | Usuario = `uid`, correo = `mail`, nombre = `cn`, identificador = `entryUUID` |
| Login Fallback | Activado, para no perder el admin local si cae el LDAP |

## Pruebas

El *Test Connection* y el login con un usuario LDAP ya están comprobados. El resto de
pruebas se repiten en la demostración y se adjuntan sus capturas.

| Prueba | Resultado esperado |
|---|---|
| *Test Connection* en el panel LDAP | Conexión correcta por LDAPS (comprobado) |
| Login con un usuario LDAP del grupo | Entra y se crea su usuario con nombre y correo del LDAP (comprobado) |
| Mismo usuario con contraseña incorrecta | Rechazado |
| Usuario que no está en el grupo `rocketchat` | Rechazado |
| Mensaje directo entre dos usuarios LDAP | Se reciben en tiempo real (los mensajes quedan en el clúster MongoDB) |
| Script `comprobar-ldap-rocketchat.sh` | Certificado válido, cuenta de servicio, búsqueda, sin hashes visibles, sin acceso anónimo |

# Cifrado TLS

| Conexión | ¿Cifrada? | Cómo |
|---|---|---|
| Navegador → Rocket.Chat | Sí | HTTPS (`https://chat.almitel.internal`), además solo accesible por Tailscale |
| Rocket.Chat → LDAP | Sí | LDAPS 636 con certificado firmado por la AlmiTel Root CA y verificado (*Reject Unauthorized*) |
| Rocket.Chat → MongoDB y entre nodos | No | Tráfico dentro de la VPC privada, protegido con keyfile, usuarios con contraseña, `bindIp` y security group |

Las contraseñas de los usuarios solo viajan por HTTPS (navegador → chat) y por LDAPS
(chat → LDAP), así que nunca van en claro por la red. MongoDB podría cifrarse también con
`net.tls` y un certificado por nodo firmado por la misma CA. Queda como mejora.

# Problemas encontrados y soluciones

| Problema | Causa | Solución |
|---|---|---|
| Rocket.Chat no confiaba en el certificado del LDAP | El certificado lo había firmado otra CA y el nombre no coincidía | Certificado nuevo con SAN `ldap.almitel.internal` + IP, firmado por la AlmiTel Root CA |
| MongoDB no estaba instalado en realidad | Se había dado por hecho | Script `mongo-cluster.sh` para instalar los tres nodos de forma repetible |
| La sección LDAP aparecía bloqueada en Rocket.Chat | En Rocket.Chat 9.x el LDAP es función Enterprise | Registrar el workspace / activar licencia (Starter o prueba Enterprise) |
| *Test Connection* correcto pero el login fallaba | La ACL de `userPassword` acababa en `by * none`, que impide también comprobar la contraseña | Cambiarla a `by * auth` en `olcDatabase={1}mdb`: permite autenticar sin poder leer la contraseña |
| Tras el login pedía un código por correo | 2FA por email activado por defecto sin servidor de correo | Desactivar el 2FA por email o dar a cada usuario un `mail` real (`rretooplomo+usuario@gmail.com`) |
| Desaparecieron las instancias del árbitro | AWS (Learner Lab) terminó las EC2 | Se montó en ldap01 y, al final, se retiró por indicación del profesor |

# Conclusiones

* El chat de AlmiTel queda integrado de punta a punta: identidad centralizada en LDAP,
  datos en un clúster MongoDB tolerante a la caída de un nodo y, en el PRIMARY, protegidos
  además por un RAID-5.
* La seguridad se ha aplicado por defecto: tráfico de credenciales cifrado y verificado
  con la CA de la empresa, cuentas de servicio con el mínimo permiso, sin acceso anónimo al
  directorio y puertos abiertos solo a la red interna.
* Los scripts dejan la instalación documentada y repetible, sin contraseñas en el código.
* Mejoras posibles: TLS en MongoDB, copias de seguridad programadas (`mongodump`) y
  supervisión del estado del RAID con `mdadm --monitor`.

# Anexo · Guion para la demostración

1. **Abrir Rocket.Chat** en `https://chat.almitel.internal` (con Tailscale) y enseñar el candado: HTTPS.
2. **Entrar con un usuario del LDAP** y luego con otro en una ventana privada.
3. **Mandar un mensaje directo** de uno a otro y ver que llega al momento.
4. **Enseñar el TLS del LDAP**: `openssl s_client ... | grep "Verify return code"` → `0 (ok)`.
5. **Enseñar el clúster**: `rs.status()` con 1 PRIMARY y 2 SECONDARY. Si da tiempo, parar mongo1 y ver que el chat sigue.
6. **Enseñar el RAID**: `cat /proc/mdstat` en mongo1.
