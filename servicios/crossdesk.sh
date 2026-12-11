#!/usr/bin/env bash
# @nombre: CrossDesk - Software de administración remota
# @descripcion: Administración remota de equipos (escritorio, terminal y archivos) sobre Docker.
# @modo: instalar,editar

set -euo pipefail

# shellcheck source=../lib/proxmox.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/proxmox.sh"

exigir_root
exigir_proxmox

PUENTE_RED="vmbr0"
HOSTNAME_CT="crossdesk"
# Etiqueta del contenedor: Proxmox solo admite [a-z0-9_][a-z0-9_+.-]*, sin '='.
ETIQUETA_CT="servicio-crossdesk"
BASE_DIR="/opt/crossdesk"
DISCO_GB="30"
RAM_MB="4096"
CORES="2"
STORAGE_PLANTILLA="local"

MODO="${1:-instalar}"

# --- Utilidades propias -----------------------------------------------------

# Pregunta una lista de rangos de clientes (uno por línea) y la devuelve
# separada por comas. Los valores que no son válidos se ignoran avisando.
preguntar_rangos() {
    local linea
    local -a resultado=()
    while true; do
        if ! read -rp "$1" linea; then
            break
        fi
        if [[ -z "$linea" ]]; then
            break
        fi
        if ! validar_cidr "$linea"; then
            echo "  (se ignora '${linea}': no es una IP, un rango CIDR ni un rango IP-IP)" >&2
            continue
        fi
        resultado+=("$linea")
    done
    local IFS=,
    echo "${resultado[*]:-}"
}

# --- Instalación -----------------------------------------------------------

instalar_crossdesk() {
    local ctid ip_externa peers storage

    CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "100")
    GATEWAY_SUGERIDO=$(gateway_por_puente "$PUENTE_RED")
    DNS_SUGERIDO=$(dns_del_host)

    banner "Configuración de despliegue de CrossDesk en Proxmox"

    if ! validar_puente "$PUENTE_RED"; then
        exit 1
    fi

    ctid=$(preguntar_ctid "$CTID_SUGERIDO")
    if pct status "$ctid" &>/dev/null; then
        echo "Error: el contenedor ${ctid} ya existe."
        exit 1
    fi

    IP_CON_MASCARA=$(preguntar_ip_interna)
    GATEWAY=$(preguntar_gateway)

    # El certificado y coturn necesitan una IPv4 (nada de nombres de dominio):
    # el SAN del certificado es 'IP:<direccion>' y coturn la usa en --external-ip.
    IP_SUGERIDA="${IP_CON_MASCARA%%/*}"
    ip_externa=$(preguntar_con_validador \
        "Dirección IP externa (la que usarán los clientes para conectar) [${IP_SUGERIDA}]: " \
        "${IP_SUGERIDA}" \
        validar_ipv4 \
        "Debe ser una IPv4: es la dirección IP externa que se anuncia a los clientes, el certificado la usa como SAN y coturn la necesita para el --external-ip.")

    # --allowed-peer-ip de coturn: rangos de IP de los clientes autorizados a
    # usar este servidor TURN. La release bloquea por defecto las redes privadas
    # (10/8, 172.16/12 y 192.168/16), así que en una red interna hay que
    # autorizar el rango de los clientes o el relay no funcionará.
    # Conviene incluir la IP de la puerta de enlace (por donde entra el tráfico
    # con NAT) y las subredes VLAN internas con clientes.
    peers=$(preguntar_rangos \
        "Clientes autorizados a usar este TURN (uno por línea; ej. 192.168.1.0/24, la IP del router 192.168.10.10 y las VLANs internas; línea vacía para terminar): ")

    storage=$(preguntar_storage "datapool")

    pveam update >/dev/null 2>&1 ||
        echo "Aviso: no se pudo actualizar el índice de plantillas; se usa el local."
    ARQUITECTURA=$(dpkg --print-architecture)
    if ! PLANTILLA_NOMBRE=$(elegir_plantilla "$ARQUITECTURA"); then
        echo "Error: no hay plantillas del sistema para la arquitectura ${ARQUITECTURA}."
        exit 1
    fi

    mostrar_resumen \
        "CTID: ${ctid} | Hostname: ${HOSTNAME_CT} | Storage: ${storage}" \
        "Red interna: ${IP_CON_MASCARA} (GW: ${GATEWAY}) | Puente: ${PUENTE_RED}" \
        "Dirección IP externa (clientes): ${ip_externa}" \
        "Clientes autorizados en TURN: ${peers:-ninguno}" \
        "Plantilla: ${PLANTILLA_NOMBRE} (${ARQUITECTURA}) | ${DISCO_GB} GB | ${RAM_MB} MB | ${CORES} vCPU"

    if ! confirmar_despliegue; then
        echo "Operación cancelada."
        exit 0
    fi

    asegurar_plantilla "$STORAGE_PLANTILLA" "$PLANTILLA_NOMBRE"

    NET0="name=eth0,bridge=${PUENTE_RED},ip=${IP_CON_MASCARA},gw=${GATEWAY}"
    PASSWORD_CT=$(password_aleatorio)

    echo "Creando contenedor LXC ${ctid} en ${storage}..."
    echo "  net0: ${NET0}"
    crear_contenedor "$ctid" "${STORAGE_PLANTILLA}:vztmpl/${PLANTILLA_NOMBRE}" \
        "$HOSTNAME_CT" "$storage" "$DISCO_GB" "$CORES" "$RAM_MB" "$NET0" "$PASSWORD_CT"

    # La etiqueta permite encontrar el contenedor más adelante (modo editar).
    pct set "$ctid" --tags "$ETIQUETA_CT"

    arrancar_contenedor "$ctid"

    # La IP real del contenedor: con DHCP no es la que se tecleó.
    IP_INTERNA=$(ip_del_contenedor "$ctid")
    IP_INTERNA="${IP_INTERNA:-${IP_CON_MASCARA%%/*}}"

    CONFIG_LOCAL=$(mktemp)
    trap 'rm -f "$CONFIG_LOCAL"' EXIT
    escribir_config "$CONFIG_LOCAL" \
        "CROSSDESK_BASE_DIR=${BASE_DIR}" \
        "CROSSDESK_IP=${IP_INTERNA}" \
        "CROSSDESK_IP_EXTERNA=${ip_externa}" \
        "CROSSDESK_PEERS_PERMITIDOS=${peers}"

    ejecutar_payload "$ctid" "${RUTA_BASE}/setup/crossdesk.sh" "$CONFIG_LOCAL" \
        "${RUTA_BASE}/setup/_comun.sh"

    echo ""
    echo "Despliegue completado en el contenedor ${ctid} (${IP_INTERNA})."
    echo "Señalización: ${ip_externa}:9099 | TURN: ${ip_externa}:3478"
    if [[ -n "$peers" ]]; then
        echo "Clientes autorizados en TURN: ${peers}"
    fi
    echo "Certificado raíz para los clientes: ${BASE_DIR}/data/certs/api.crossdesk.cn_root.crt"
    echo "Contraseña de root del contenedor: ${PASSWORD_CT}"
}

# --- Edición ----------------------------------------------------------------

editar_crossdesk() {
    local ctid actuales quitados agregados config

    banner "Edición de los clientes autorizados en el TURN de CrossDesk"

    ctid=$(localizar_contenedor "$ETIQUETA_CT" "$HOSTNAME_CT")
    echo "Contenedor CrossDesk: ${ctid}"

    if ! pct status "$ctid" &>/dev/null; then
        echo "El contenedor está detenido; se arranca."
        pct start "$ctid"
    fi

    actuales=$(pct exec "$ctid" -- grep -o '\-\-allowed-peer-ip=[^"]*' \
        "${BASE_DIR}/compose.override.yaml" 2>/dev/null | sed 's/--allowed-peer-ip=//' || true)

    echo "Clientes autorizados ahora:"
    if [[ -z "$actuales" ]]; then
        echo "  (ninguno)"
    else
        echo "$actuales" | sed 's/^/  /'
    fi

    quitados=$(preguntar_rangos \
        "Clientes a quitar (uno por línea, ej. 192.168.1.0/24; línea vacía para terminar): ")
    agregados=$(preguntar_rangos \
        "Clientes a agregar (uno por línea; incluye la IP del router con NAT y las VLANs internas; línea vacía para terminar): ")

    if [[ -z "$quitados" && -z "$agregados" ]]; then
        echo "No hay cambios que aplicar."
        exit 0
    fi

    config=$(mktemp)
    trap 'rm -f "$config"' EXIT
    escribir_config "$config" \
        "DEPLOY_DIR=${BASE_DIR}" \
        "QUITAR=${quitados}" \
        "AGREGAR=${agregados}"

    pct push "$ctid" "$config" /root/peers.conf --perms 0600
    pct push "$ctid" "${RUTA_BASE}/setup/crossdesk-peers.sh" /root/peers.sh --perms 0755
    pct push "$ctid" "${RUTA_BASE}/setup/_comun.sh" /root/comun.sh --perms 0644

    pct exec "$ctid" -- bash /root/peers.sh /root/peers.conf /root/comun.sh
}

# --- Dispatch ----------------------------------------------------------------

case "$MODO" in
    instalar) instalar_crossdesk ;;
    editar) editar_crossdesk ;;
    *)
        echo "Modo desconocido: '${MODO}' (use 'instalar' o 'editar')."
        exit 1
        ;;
esac
