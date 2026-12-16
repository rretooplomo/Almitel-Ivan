# Check 18 · Rocket.Chat con LDAP

Rocket.Chat comprueba cada login contra el OpenLDAP por **LDAPS (636)** con una
cuenta de servicio de solo lectura, y confía en el servidor gracias a la
**AlmiTel Root CA**. Los usuarios no tienen contraseña propia en Rocket.Chat.

## Datos

| Dato | Valor |
|---|---|
| Rocket.Chat | 9.x en `srv-chat` (`172.31.90.49`), `https://chat.almitel.internal` (vía Tailscale) |
| Base de datos | Clúster MongoDB `rs0` del [check 17](check17-mongodb.md) (migrado desde un Mongo temporal) |
| Servidor LDAP | `ldap.almitel.internal:636` |
| Base DN | `dc=almitel,dc=lan` |
| Cuenta de servicio | `cn=rocketchat,ou=servicios,dc=almitel,dc=lan` |
| Campo de usuario | `uid` |
| Grupo permitido | `cn=rocketchat,ou=grupos,dc=almitel,dc=lan` |

## Licencia

En Rocket.Chat **9.x el LDAP es función Enterprise**: sin licencia la sección
aparece bloqueada. Hay que registrar el workspace (plan **Starter**, gratuito
hasta 50 usuarios) o activar la **prueba de Enterprise** desde
Administración → Workspace / Subscription. Alternativa: bajar a 7.x.

## Configuración (Administración → Configuración → LDAP)

### Connection

| Ajuste | Valor |
|---|---|
| Enable | Sí |
| Server Type | Other |
| Host | `ldap.almitel.internal` |
| Port | `636` |
| Reconnect | Sí |
| Login Fallback | Sí (para no perder el admin local si cae el LDAP) |
| Authentication → Enable | Sí |
| Authentication → User DN | `cn=rocketchat,ou=servicios,dc=almitel,dc=lan` |
| Authentication → Password | La de la cuenta de servicio (no se publica) |
| Encryption | SSL/LDAPS |
| CA Cert | Contenido completo de [`certs/almitel-ca.crt`](../certs/almitel-ca.crt) |
| Reject Unauthorized | Sí |

**Save changes** → **Test Connection** → "LDAP Connection Successful".

### User Search

| Ajuste | Valor |
|---|---|
| Base DN | `dc=almitel,dc=lan` |
| Filter | `(objectClass=inetOrgPerson)` |
| Scope | `sub` |
| Search Field | `uid` |
| Group Filter | Activado, grupo `cn=rocketchat,ou=grupos,dc=almitel,dc=lan` (`groupOfNames`, atributo `member`) |

### Data Sync

| Ajuste | Valor |
|---|---|
| Unique Identifier Field | `entryUUID` |
| Username Field | `uid` |
| Email Field | `mail` |
| Name Field | `cn` |
| Update User Data on Login | Sí |

## Problemas resueltos

### 1. Test Connection OK pero el login falla

Causa: ACL de `olcDatabase={1}mdb` con la regla de `userPassword` terminada en
`by * none`. Así nadie (ni el propio usuario al iniciar sesión) puede usar la
contraseña para el *bind*.

Arreglo: cambiar `by * none` por **`by * auth`** en esa regla. Permite comprobar la
contraseña pero no leerla. Ejemplo de LDIF (ajustar el número `{n}` y el texto
exacto a lo que devuelva el `ldapsearch` de [check 5](check05-ldap.md#permisos-acl)):

```ldif
dn: olcDatabase={1}mdb,cn=config
changetype: modify
delete: olcAccess
olcAccess: {0}to attrs=userPassword by self write by * none
-
add: olcAccess
olcAccess: {0}to attrs=userPassword by self write by * auth
```

```bash
sudo ldapmodify -Y EXTERNAL -H ldapi:/// -f acl-auth.ldif
```

Tras el cambio el login LDAP funciona.

### 2. Después del login pide un código 2FA por email

Rocket.Chat activa por defecto el 2FA por correo y no hay servidor de correo
configurado. Dos opciones:

* Desactivarlo: Administración → Configuración → Accounts → Two Factor
  Authentication → desactivar "Enable Two Factor Authentication via Email" (recomendado para la demo).
* O dar a cada usuario LDAP un `mail` real, por ejemplo
  `rretooplomo+<usuario>@gmail.com` (los alias `+` llegan al mismo buzón), y configurar SMTP en Rocket.Chat.

## Pruebas

Script en la máquina de Rocket.Chat (pide las contraseñas por teclado):

```bash
LDAP_HOST=ldap.almitel.internal BASE_DN=dc=almitel,dc=lan \
BIND_DN=cn=rocketchat,ou=servicios,dc=almitel,dc=lan TEST_USER=<usuario> \
./scripts/comprobar-ldap-rocketchat.sh
```

Comprueba: certificado válido contra la CA, login de la cuenta de servicio,
búsqueda del usuario, que no se ven los hashes, que sin contraseña no se lee
nada y login del usuario.

| Nº | Prueba | Resultado esperado |
|---|---|---|
| 1 | Test Connection | "LDAP Connection Successful" |
| 2 | Login con usuario LDAP del grupo | Entra; nombre y correo del LDAP |
| 3 | Mismo usuario, contraseña mala | Rechazado |
| 4 | Usuario LDAP fuera del grupo `rocketchat` | Rechazado |
| 5 | Cambiar contraseña en el LDAP y volver a entrar | Vale la nueva, no la vieja |
| 6 | `tcpdump -i any port 636` durante un login | Solo TLS, sin contraseñas legibles |
| 7 | `rs.status()` con el chat funcionando | 1 PRIMARY + 2 SECONDARY |

## Seguridad

* Cuenta de servicio de solo lectura, sin acceso a los hashes.
* Tráfico LDAP cifrado y con verificación del certificado (Reject Unauthorized).
* Sin búsquedas anónimas.
* 636 abierto solo a la VPC / instancia de Rocket.Chat.
* Solo entran los miembros del grupo `cn=rocketchat,ou=grupos`.
