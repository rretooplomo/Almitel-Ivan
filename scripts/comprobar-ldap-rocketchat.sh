#!/usr/bin/env bash
# Comprueba, desde la máquina de Rocket.Chat, que el LDAP está listo para el check 18.
# Uso: LDAP_HOST=ldap.almitel.internal BASE_DN=dc=almitel,dc=lan \
#      BIND_DN=cn=rocketchat,ou=servicios,dc=almitel,dc=lan TEST_USER=prueba1 \
#      [MONGO_URI='mongodb://mongo1,mongo2,mongo3/?replicaSet=rs0'] ./comprobar-ldap-rocketchat.sh
# Las contraseñas se piden por teclado; nunca van en el script.
# Requiere: openssl, ldap-utils (ldapwhoami, ldapsearch) y, opcional, mongosh.
set -u
CA_FILE="${CA_FILE:-$(dirname "$0")/../certs/almitel-ca.crt}"
: "${LDAP_HOST:?Falta LDAP_HOST}" "${BASE_DN:?Falta BASE_DN}" "${BIND_DN:?Falta BIND_DN}" "${TEST_USER:?Falta TEST_USER}"
URI="ldaps://${LDAP_HOST}:636"
export LDAPTLS_CACERT="$CA_FILE" LDAPTLS_REQCERT=demand
fallos=0
ok()   { echo "[OK]    $*"; }
mal()  { echo "[FALLO] $*"; fallos=$((fallos+1)); }

echo "== 1. Certificado del LDAP firmado por la AlmiTel Root CA"
res=$(openssl s_client -connect "${LDAP_HOST}:636" -servername "$LDAP_HOST" -verify_hostname "$LDAP_HOST" \
      -CAfile "$CA_FILE" </dev/null 2>/dev/null | grep "Verify return code")
[[ "$res" == *"0 (ok)"* ]] && ok "$res" || mal "TLS: ${res:-sin conexión al puerto 636}"

echo "== 2. Login de la cuenta de servicio"
read -rsp "Contraseña de ${BIND_DN}: " BIND_PW; echo
if who=$(ldapwhoami -x -H "$URI" -D "$BIND_DN" -w "$BIND_PW" 2>&1); then ok "$who"; else mal "$who"; fi

echo "== 3. La cuenta de servicio encuentra al usuario de prueba"
dn=$(ldapsearch -x -LLL -H "$URI" -D "$BIND_DN" -w "$BIND_PW" -b "$BASE_DN" \
     "(&(objectClass=inetOrgPerson)(uid=${TEST_USER}))" dn mail cn 2>&1)
if grep -q "^dn:" <<<"$dn"; then ok "encontrado:"; echo "$dn" | sed 's/^/        /'; else mal "no aparece ${TEST_USER}: $dn"; fi

echo "== 4. La cuenta de servicio NO ve los hashes de contraseñas"
if ldapsearch -x -LLL -H "$URI" -D "$BIND_DN" -w "$BIND_PW" -b "$BASE_DN" "(uid=${TEST_USER})" userPassword 2>/dev/null | grep -q "^userPassword"; then
  mal "la cuenta de servicio puede leer userPassword"; else ok "userPassword no es visible"; fi

echo "== 5. Sin contraseña no se lee el directorio"
if ldapsearch -x -LLL -H "$URI" -b "$BASE_DN" "(uid=${TEST_USER})" dn 2>/dev/null | grep -q "^dn:"; then
  mal "la búsqueda anónima devuelve usuarios (revisa el paso 1.4)"; else ok "la búsqueda anónima no devuelve nada"; fi
unset BIND_PW

echo "== 6. Login del usuario de prueba con su propia contraseña"
read -rsp "Contraseña de ${TEST_USER}: " USER_PW; echo
user_dn=$(sed -n 's/^dn: //p' <<<"$dn" | head -1)
if [ -n "$user_dn" ] && w=$(ldapwhoami -x -H "$URI" -D "$user_dn" -w "$USER_PW" 2>&1); then ok "$w"; else mal "login de ${TEST_USER}: ${w:-sin DN}"; fi
unset USER_PW

if [ -n "${MONGO_URI:-}" ] && command -v mongosh >/dev/null; then
  echo "== 7. Replica set de MongoDB"
  if st=$(mongosh "$MONGO_URI" --quiet --eval 'rs.status().members.map(m => m.name + " " + m.stateStr).join("\n")' 2>&1); then
    ok "miembros:"; echo "$st" | sed 's/^/        /'; else mal "MongoDB: $st"; fi
fi

echo
[ "$fallos" -eq 0 ] && echo "Todo correcto." || echo "$fallos comprobación(es) fallida(s)."
exit "$fallos"
