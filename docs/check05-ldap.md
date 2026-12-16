# Check 5 · Directorio OpenLDAP con LDAPS

## Datos

| Dato | Valor |
|---|---|
| Servidor | `ldap01` (EC2, Ubuntu, OpenLDAP `slapd`) |
| IP privada | `172.31.28.233` |
| Nombre en el certificado | `ldap.almitel.internal` (SAN también con la IP) |
| Base DN | `dc=almitel,dc=lan` |
| Puertos | 389 (LDAP, solo red interna) y 636 (LDAPS) |
| Ramas | `ou=usuarios`, `ou=grupos`, `ou=servicios` |
| Cuenta de servicio | `cn=rocketchat,ou=servicios,dc=almitel,dc=lan` (solo lectura) |
| Grupo de acceso al chat | `cn=rocketchat,ou=grupos,dc=almitel,dc=lan` (`groupOfNames`) |

## LDAPS con la AlmiTel Root CA

El certificado inicial de `slapd` lo había firmado otra CA. Se generó uno nuevo
firmado por la **AlmiTel Root CA** (la CA la guarda Antony en `srv-servicios`).

1. Clave y petición en `ldap01` (la clave privada no sale del servidor):

```bash
sudo mkdir -p /etc/ldap/certs && cd /etc/ldap/certs
sudo openssl req -new -newkey rsa:2048 -nodes -keyout ldap.key -out ldap.csr \
  -subj "/C=ES/O=AlmiTel/CN=ldap.almitel.internal" \
  -addext "subjectAltName=DNS:ldap.almitel.internal,IP:172.31.28.233"
```

2. Firma en la máquina de la CA:

```bash
openssl x509 -req -in ldap.csr -CA almitel-ca.crt -CAkey <clave de la CA> \
  -CAcreateserial -out ldap.crt -days 825 -sha256 -copy_extensions copy
```

3. Certificado, CA y permisos en `/etc/ldap/certs/` (los antiguos quedan en `/etc/ldap/tls/`):

```bash
sudo chown root:openldap /etc/ldap/certs/*
sudo chmod 640 /etc/ldap/certs/ldap.key
```

4. `tls.ldif`, aplicado con `sudo ldapmodify -Y EXTERNAL -H ldapi:/// -f tls.ldif`:

```ldif
dn: cn=config
changetype: modify
replace: olcTLSCACertificateFile
olcTLSCACertificateFile: /etc/ldap/certs/almitel-ca.crt
-
replace: olcTLSCertificateKeyFile
olcTLSCertificateKeyFile: /etc/ldap/certs/ldap.key
-
replace: olcTLSCertificateFile
olcTLSCertificateFile: /etc/ldap/certs/ldap.crt
```

5. Activar `ldaps:///` y reiniciar:

```bash
sudo sed -i 's|^SLAPD_SERVICES=.*|SLAPD_SERVICES="ldap:/// ldapi:/// ldaps:///"|' /etc/default/slapd
sudo systemctl restart slapd
sudo ss -tlnp | grep -E ':(389|636)'
```

6. Verificación desde `srv-chat`:

```bash
openssl s_client -connect ldap.almitel.internal:636 -servername ldap.almitel.internal \
  -CAfile almitel-ca.crt </dev/null 2>/dev/null | grep "Verify return code"
# Verify return code: 0 (ok)
```

## Cuenta de servicio de solo lectura

`rocketchat.ldif` (el hash sale de `slappasswd`; aquí no se publica):

```ldif
dn: cn=rocketchat,ou=servicios,dc=almitel,dc=lan
objectClass: organizationalRole
objectClass: simpleSecurityObject
cn: rocketchat
description: Cuenta de solo lectura para Rocket.Chat
userPassword: <hash de slappasswd>
```

## Permisos (ACL)

Reglas de `olcDatabase={1}mdb,cn=config`:

* **Contraseñas** (`userPassword`): cada usuario puede cambiar la suya y el resto
  solo puede usarla para autenticarse (`by * auth`), nunca leerla.
* **Resto del directorio**: solo lo leen usuarios autenticados
  (`by self read by users read by * none`); sin contraseña no se ve nada.

Ver las reglas:

```bash
sudo ldapsearch -Y EXTERNAL -H ldapi:/// -LLL -b cn=config '(olcDatabase={1}mdb)' olcAccess
```

> **Problema encontrado:** la regla de `userPassword` terminaba en `by * none`.
> Eso impide también el *bind*, así que ningún usuario podía iniciar sesión
> (ni en Rocket.Chat ni con `ldapwhoami`). Se cambió a `by * auth`, que deja
> comprobar la contraseña sin poder leerla. Ver [check 18](check18-rocketchat-ldap.md).

## Red (AWS)

Security group de `ldap01`: TCP 636 solo desde la instancia de Rocket.Chat
(misma VPC). El 389 no está abierto a Internet.
