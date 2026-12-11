#!/usr/bin/env bash
# Pruebas de los payloads que se ejecutan dentro del contenedor (setup/*.sh).
#
#   bash test/test_payloads.sh

RAIZ_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fallos=0
comprobar() {
    if [[ "$2" == "$3" ]]; then
        printf '  ok   %-54s -> %s\n' "$1" "$3"
    else
        printf '  FAIL %-54s -> %s (esperado: %s)\n' "$1" "$3" "$2"
        fallos=$((fallos + 1))
    fi
}

echo "Los payloads instalan sus herramientas antes de usarlas"
for payload in "${RAIZ_REPO}"/setup/nginx.sh "${RAIZ_REPO}"/setup/crossdesk.sh; do
    nombre="$(basename "$payload")"

    linea_instalar=$(grep -n 'instalar_docker' "$payload" | head -n 1 | cut -d: -f1)
    comprobar "${nombre}: llama a instalar_docker" "1" "$([[ -n "$linea_instalar" ]] && echo 1 || echo 0)"

    linea_curl=$(grep -nE '(^|[^_[:alnum:]])curl[[:space:]]' "$payload" | head -n 1 | cut -d: -f1)
    if [[ -n "$linea_curl" ]]; then
        comprobar "${nombre}: usa curl después de instalar_docker" \
            "1" "$([[ "$linea_curl" -gt "$linea_instalar" ]] && echo 1 || echo 0)"
    else
        comprobar "${nombre}: no usa curl directamente" "sin curl" "sin curl"
    fi

    linea_openssl=$(grep -nE '(^|[^_[:alnum:]])openssl[[:space:]]' "$payload" | head -n 1 | cut -d: -f1)
    if [[ -n "$linea_openssl" ]]; then
        comprobar "${nombre}: usa openssl después de instalar_docker" \
            "1" "$([[ "$linea_openssl" -gt "$linea_instalar" ]] && echo 1 || echo 0)"
    else
        comprobar "${nombre}: no usa openssl directamente" "sin openssl" "sin openssl"
    fi

    comprobar "${nombre}: comprueba la librería común" \
        "1" "$(grep -q 'declare -F' "$payload" && echo 1 || echo 0)"
    comprobar "${nombre}: carga la configuración con 'set -a'" \
        "1" "$(grep -q 'set -a' "$payload" && echo 1 || echo 0)"
done

echo
echo "La librería común instala las herramientas que usan los payloads"
comun="${RAIZ_REPO}/setup/_comun.sh"
comprobar "instalar_docker instala curl y ca-certificates" \
    "1" "$(grep -q 'curl ca-certificates' "$comun" && echo 1 || echo 0)"
comprobar "instalar_docker acepta paquetes adicionales" \
    "1" "$(grep -q '"\$@"' "$comun" && echo 1 || echo 0)"
comprobar "configurar_env no usa sed (evita & y |)" \
    "0" "$(grep -q 'sed -i' "$comun" && echo 1 || echo 0)"

echo
echo "El administrador del panel se crea con variables de entorno"
nginx_payload="${RAIZ_REPO}/setup/nginx.sh"
comprobar "el payload declara INITIAL_ADMIN_EMAIL" \
    "1" "$(grep -q 'INITIAL_ADMIN_EMAIL' "$nginx_payload" && echo 1 || echo 0)"
comprobar "el payload declara INITIAL_ADMIN_PASSWORD" \
    "1" "$(grep -q 'INITIAL_ADMIN_PASSWORD' "$nginx_payload" && echo 1 || echo 0)"
comprobar "el payload protege el compose.yaml con la contraseña" \
    "1" "$(grep -q 'chmod 600 compose.yaml' "$nginx_payload" && echo 1 || echo 0)"

echo
echo "El payload de CrossDesk levanta la pila como espera el fabricante"
crossdesk_payload="${RAIZ_REPO}/setup/crossdesk.sh"
comprobar "no reescribe el compose.yaml de la release" \
    "0" "$(grep -cE '> *"?compose\.yaml' "$crossdesk_payload")"
comprobar "descarga la imagen sin construirla" \
    "1" "$(grep -q 'up -d --no-build' "$crossdesk_payload" && echo 1 || echo 0)"
comprobar "instala las herramientas que usa" \
    "1" "$(grep -q 'instalar_docker openssl' "$crossdesk_payload" && echo 1 || echo 0)"

echo
echo "El rango de clientes autorizados se pasa a coturn"
comun_payload="${RAIZ_REPO}/setup/_comun.sh"
peers_payload="${RAIZ_REPO}/setup/crossdesk-peers.sh"
# La línea que escribe cada --allowed-peer-ip (no el comentario).
linea_permitidos=$(grep -n 'echo "      - \\"--allowed-peer-ip=' "$comun_payload" | head -n 1 | cut -d: -f1)
linea_comando=$(grep -n 'en_command && /\^      - /' "$comun_payload" | head -n 1 | cut -d: -f1)
comprobar "--allowed-peer-ip se escribe después del resto del comando" \
    "1" "$([[ -n "$linea_permitidos" && -n "$linea_comando" && "$linea_permitidos" -gt "$linea_comando" ]] && echo 1 || echo 0)"
comprobar "el payload convierte el CIDR al formato inicio-fin" \
    "1" "$(grep -q 'rango_cidr' "$crossdesk_payload" && echo 1 || echo 0)"
comprobar "el rango de puertos coincide con el .env y el firewall" \
    "1" "$(grep -q 'MAX_PORT:-50200' "$comun_payload" && echo 1 || echo 0)"

echo
echo "El override se genera siempre y el coturn queda bajo control"
comprobar "las diferencias van en un override" \
    "1" "$(grep -q 'compose.override.yaml' "$comun_payload" && echo 1 || echo 0)"
comprobar "la instalación no borra el override" \
    "0" "$(grep -c 'rm -f compose.override.yaml' "$crossdesk_payload")"
comprobar "la edición solo lo borra al restaurar tras un error" \
    "1" "$(grep -c 'rm -f compose.override.yaml$' "$peers_payload")"
comprobar "la edición regenera el override siempre" \
    "1" "$(grep -q 'escribir_override_coturn "${resultado\[@\]}"' "$peers_payload" && echo 1 || echo 0)"
comprobar "el script de edición borra los archivos que se empujan" \
    "1" "$(grep -q "trap 'rm -f /root/peers.conf /root/peers.sh /root/comun.sh' EXIT" "$peers_payload" && echo 1 || echo 0)"
comprobar "la instalación comprueba el puerto TURN" \
    "1" "$(grep -q 'esperar_puerto_tcp' "$crossdesk_payload" && echo 1 || echo 0)"
comprobar "la edición comprueba el puerto TURN" \
    "1" "$(grep -q '3478' "$peers_payload" && echo 1 || echo 0)"
comprobar "los secretos de coturn solo son hexadecimales" \
    "1" "$(grep -q '\^\[0-9a-f\]' "$crossdesk_payload" && echo 1 || echo 0)"

comun_payload="${RAIZ_REPO}/setup/_comun.sh"
comprobar "192.168.1.0/24 se convierte en 192.168.1.0-192.168.1.255" \
    "192.168.1.0-192.168.1.255" \
    "$(bash -c "source '${comun_payload}'; rango_cidr 192.168.1.0/24")"
comprobar "un rango IP-IP se deja tal cual" \
    "10.0.0.1-10.0.0.5" \
    "$(bash -c "source '${comun_payload}'; rango_cidr 10.0.0.1-10.0.0.5")"

echo
echo "Ningún script anuncia credenciales que no existen"
comprobar "'changeme' no aparece en el código" \
    "0" "$(grep -rl 'changeme' "${RAIZ_REPO}/servicios" "${RAIZ_REPO}/setup" "${RAIZ_REPO}/lib" 2>/dev/null | wc -l)"

echo
echo "Las etiquetas cumplen el formato de Proxmox"
# Proxmox solo admite [a-z0-9_][a-z0-9_+.-]* en las etiquetas (sin '=').
etiquetas=$(grep -rhoE '^[A-Z_]*ETIQUETA[A-Z_]*="[^"]*"' "${RAIZ_REPO}/servicios" | grep -oE '"[^"]*"$' | tr -d '"')
for etiqueta in $etiquetas; do
    comprobar "etiqueta '${etiqueta}' válida para Proxmox" \
        "1" "$([[ "$etiqueta" =~ ^[a-z0-9_][a-z0-9_+.-]*$ ]] && echo 1 || echo 0)"
done

echo
if (( fallos == 0 )); then
    echo "test_payloads.sh: todo correcto."
else
    echo "test_payloads.sh: ${fallos} fallo(s)."
    exit 1
fi
