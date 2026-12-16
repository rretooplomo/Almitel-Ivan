# Reto 2 AlmiTel · Parte de Iván

Checks asignados a Iván en el reparto del Reto 2:

| Check | Qué es | Estado | Documentación |
|---|---|---|---|
| 5 | Directorio OpenLDAP con LDAPS | Hecho | [docs/check05-ldap.md](docs/check05-ldap.md) |
| 6 | RAID-5 por software (mdadm) | Hecho | [docs/check06-raid5.md](docs/check06-raid5.md) |
| 17 | Clúster MongoDB 8.0 (replica set `rs0` + árbitro) | Hecho | [docs/check17-mongodb.md](docs/check17-mongodb.md) |
| 18 | Rocket.Chat autenticando contra LDAP | Login LDAP funcionando | [docs/check18-rocketchat-ldap.md](docs/check18-rocketchat-ldap.md) |

## Arquitectura

```
Usuario ──HTTPS──> Rocket.Chat 9.x (srv-chat, https://chat.almitel.internal)
                     │
                     ├──LDAPS 636──> OpenLDAP (ldap01, ldap.almitel.internal)
                     │                 base dc=almitel,dc=lan
                     │
                     └──27017──> MongoDB 8.0 replica set rs0
                                   mongo1 (PRIMARY, datos en RAID-5 /data)
                                   mongo2 (SECONDARY)
                                   mongo3 (SECONDARY)
                                   árbitro en ldap01:27018 (ARBITER)
```

Todo corre en instancias EC2 de AWS dentro de la misma VPC (172.31.0.0/16).
Los certificados los firma la **AlmiTel Root CA** (`certs/almitel-ca.crt`).

## Contenido

```
docs/          Documentación de cada check (para el dossier)
scripts/       mongo-cluster.sh            Instala y monta el replica set de MongoDB
               comprobar-ldap-rocketchat.sh Comprueba LDAPS, cuenta de servicio, ACL y Mongo
certs/         almitel-ca.crt              Certificado PÚBLICO de la CA raíz (no la clave)
evidencias/    Capturas de las pruebas
```

## Seguridad del repositorio

En este repositorio **no hay** contraseñas, keyfiles de MongoDB, claves privadas
ni la `MONGO_URL` con credenciales. Los scripts piden las contraseñas por teclado.
El `.gitignore` bloquea `*.key`, `keyfile`, `.env` y similares por si acaso.
