#!/usr/bin/env bash
# @nombre: CrossDesk - Software de administración remota
# @descripcion: Administración remota de equipos (escritorio, terminal y archivos) sobre Docker.

set -euo pipefail

# shellcheck source=../lib/proxmox.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/proxmox.sh"

exigir_root
exigir_proxmox

PUENTE_RED="vmbr0"
HOSTNAME_CT="crossdesk"
BASE_DIR="/opt/crossdesk"
DISCO_GB="30"
RAM_MB="4096"
CORES="2"
STORAGE_PLANTILLA="local"

CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "100")
GATEWAY_SUGERIDO=$(gateway_por_puente "$PUENTE_RED")
DNS_SUGERIDO=$(dns_del_host)

banner "Configuración de despliegue de CrossDesk en Proxmox"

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

# El certificado y coturn necesitan una IPv4 (nada de nombres de dominio):
# el SAN del certificado es 'IP:<direccion>' y coturn la usa en --external-ip.
IP_SUGERIDA="${IP_CON_MASCARA%%/*}"
IP_EXTERNA=$(preguntar_con_validador \
    "Dirección que usarán los clientes (IPv4) [${IP_SUGERIDA}]: " \
    "${IP_SUGERIDA}" \
    validar_ipv4 \
    "Debe ser una IPv4: el certificado autofirmado la usa como SAN y coturn la necesita como dirección.")

# --allowed-peer-ip de coturn: rangos de IP de los clientes autorizados a usar
# este servidor TURN. La release bloquea por defecto las redes privadas
# (10/8, 172.16/12 y 192.168/16), así que en una red interna hay que
# autorizar el rango de los clientes o el relay no funcionará.
PEERS_PERMITIDOS=$(preguntar_con_validador \
    "Clientes autorizados a usar este TURN (rango CIDR, ej. 192.168.1.0/24; vacío = solo públicos): " \
    "" \
    es_cidr_o_vacio \
    "Debe ser una IP, un rango CIDR (IP/prefijo) o un rango IP-IP.")

STORAGE_ZFS=$(preguntar_storage "datapool")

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
    "Dirección de los clientes: ${IP_EXTERNA}" \
    "Clientes autorizados en TURN: ${PEERS_PERMITIDOS:-ninguno}" \
    "Plantilla: ${PLANTILLA_NOMBRE} (${ARQUITECTURA}) | ${DISCO_GB} GB | ${RAM_MB} MB | ${CORES} vCPU"

if ! confirmar_despliegue; then
    echo "Operación cancelada."
    exit 0
fi

asegurar_plantilla "$STORAGE_PLANTILLA" "$PLANTILLA_NOMBRE"

NET0="name=eth0,bridge=${PUENTE_RED},ip=${IP_CON_MASCARA},gw=${GATEWAY}"
PASSWORD_CT=$(password_aleatorio)

echo "Creando contenedor LXC ${CTID} en ${STORAGE_ZFS}..."
echo "  net0: ${NET0}"
crear_contenedor "$CTID" "${STORAGE_PLANTILLA}:vztmpl/${PLANTILLA_NOMBRE}" \
    "$HOSTNAME_CT" "$STORAGE_ZFS" "$DISCO_GB" "$CORES" "$RAM_MB" "$NET0" "$PASSWORD_CT"

arrancar_contenedor "$CTID"

# La IP real del contenedor: con DHCP no es la que se tecleó.
IP_INTERNA=$(ip_del_contenedor "$CTID")
IP_INTERNA="${IP_INTERNA:-${IP_CON_MASCARA%%/*}}"

CONFIG_LOCAL=$(mktemp)
trap 'rm -f "$CONFIG_LOCAL"' EXIT
escribir_config "$CONFIG_LOCAL" \
    "CROSSDESK_BASE_DIR=${BASE_DIR}" \
    "CROSSDESK_IP=${IP_INTERNA}" \
    "CROSSDESK_IP_EXTERNA=${IP_EXTERNA}" \
    "CROSSDESK_PEERS_PERMITIDOS=${PEERS_PERMITIDOS}"

ejecutar_payload "$CTID" "${RUTA_BASE}/setup/crossdesk.sh" "$CONFIG_LOCAL" \
    "${RUTA_BASE}/setup/_comun.sh"

echo ""
echo "Despliegue completado en el contenedor ${CTID} (${IP_INTERNA})."
echo "Señalización: ${IP_EXTERNA}:9099 | TURN: ${IP_EXTERNA}:3478"
if [[ -n "$PEERS_PERMITIDOS" ]]; then
    echo "Clientes autorizados en TURN: ${PEERS_PERMITIDOS}"
fi
echo "Certificado raíz para los clientes: ${BASE_DIR}/data/certs/api.crossdesk.cn_root.crt"
echo "Contraseña de root del contenedor: ${PASSWORD_CT}"
