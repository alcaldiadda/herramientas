#!/usr/bin/env bash
# @nombre: Nginx Proxy Manager - Proxy inverso y certificados SSL
# @descripcion: Proxy inverso con certificados Let's Encrypt, desplegado sobre Docker.

set -euo pipefail

# shellcheck source=../lib/proxmox.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/proxmox.sh"

exigir_root
exigir_proxmox

PUENTE_RED="vmbr0"
HOSTNAME_CT="nginx-proxy"
BASE_DIR="/opt/npm"
DISCO_GB="20"
RAM_MB="2048"
CORES="2"
STORAGE_PLANTILLA="local"
IMAGEN_NPM="jc21/nginx-proxy-manager:2.17.1"
MEMORIA_NPM="768M"

CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "101")
GATEWAY_SUGERIDO=$(gateway_por_puente "$PUENTE_RED")
DNS_SUGERIDO=$(dns_del_host)

banner "Configuración de despliegue de Nginx Proxy Manager en Proxmox"

if ! validar_puente "$PUENTE_RED"; then
    exit 1
fi

CTID=$(preguntar_ctid "$CTID_SUGERIDO")
if pct status "$CTID" &>/dev/null; then
    echo "Error: el contenedor ${CTID} ya existe."
    exit 1
fi

IP_CON_MASCARA=$(preguntar_ip_interna)
GATEWAY=$(preguntar_gateway)
STORAGE_ZFS=$(preguntar_storage "datapool")
NPM_ADMIN_EMAIL=$(preguntar_con_validador \
    "Correo del administrador de Nginx Proxy Manager [admin@example.com]: " \
    "admin@example.com" \
    validar_email \
    "Debe ser un correo válido: se usa para los avisos de renovación de Let's Encrypt.")

pveam update >/dev/null 2>&1 ||
    echo "Aviso: no se pudo actualizar el índice de plantillas; se usa el local."
ARQUITECTURA=$(dpkg --print-architecture)
if ! PLANTILLA_NOMBRE=$(elegir_plantilla "$ARQUITECTURA"); then
    echo "Error: no hay plantillas del sistema para la arquitectura ${ARQUITECTURA}."
    exit 1
fi

mostrar_resumen \
    "CTID: ${CTID} | Hostname: ${HOSTNAME_CT} | Storage: ${STORAGE_ZFS}" \
    "Red interna: ${IP_CON_MASCARA} (GW: ${GATEWAY}) | Puente: ${PUENTE_RED}" \
    "Administrador del panel: ${NPM_ADMIN_EMAIL}" \
    "Plantilla: ${PLANTILLA_NOMBRE} (${ARQUITECTURA}) | ${DISCO_GB} GB | ${RAM_MB} MB | ${CORES} vCPU"

if ! confirmar_despliegue; then
    echo "Operación cancelada."
    exit 0
fi

asegurar_plantilla "$STORAGE_PLANTILLA" "$PLANTILLA_NOMBRE"

NET0="name=eth0,bridge=${PUENTE_RED},ip=${IP_CON_MASCARA},gw=${GATEWAY}"
PASSWORD_CT=$(password_aleatorio)
NPM_ADMIN_PASSWORD=$(password_aleatorio)

echo "Creando contenedor LXC ${CTID} en ${STORAGE_ZFS}..."
echo "  net0: ${NET0}"
crear_contenedor "$CTID" "${STORAGE_PLANTILLA}:vztmpl/${PLANTILLA_NOMBRE}" \
    "$HOSTNAME_CT" "$STORAGE_ZFS" "$DISCO_GB" "$CORES" "$RAM_MB" "$NET0" "$PASSWORD_CT"

arrancar_contenedor "$CTID"

IP_PANEL="${IP_CON_MASCARA%%/*}"
if [[ "$IP_CON_MASCARA" == "dhcp" ]]; then
    IP_PANEL=$(ip_del_contenedor "$CTID")
    IP_PANEL="${IP_PANEL:-<IP-del-contenedor>}"
fi

CONFIG_LOCAL=$(mktemp)
trap 'rm -f "$CONFIG_LOCAL"' EXIT
escribir_config "$CONFIG_LOCAL" \
    "NPM_BASE_DIR=${BASE_DIR}" \
    "NPM_IMAGEN=${IMAGEN_NPM}" \
    "NPM_MEMORIA_CONTAINER=${MEMORIA_NPM}" \
    "NPM_ADMIN_EMAIL=${NPM_ADMIN_EMAIL}" \
    "NPM_ADMIN_PASSWORD=${NPM_ADMIN_PASSWORD}"

ejecutar_payload "$CTID" "${RUTA_BASE}/setup/nginx.sh" "$CONFIG_LOCAL" \
    "${RUTA_BASE}/setup/_comun.sh"

echo ""
echo "Despliegue completado en el contenedor ${CTID}."
echo "Panel de administración: http://${IP_PANEL}:81"
echo "Usuario: ${NPM_ADMIN_EMAIL}"
echo "Contraseña: ${NPM_ADMIN_PASSWORD}"
echo "Cámbiela en el primer acceso: Nginx Proxy Manager no lo exige por su cuenta."
echo "Aviso: Nginx Proxy Manager anota la contraseña en 'docker logs' dentro del contenedor."
echo "Contraseña de root del contenedor: ${PASSWORD_CT}"
