#!/usr/bin/env bash
# Librería de despliegue de contenedores LXC en Proxmox VE (se carga con `source`).
#
# Contiene el esqueleto común a todos los servicios: validación del entorno,
# preguntas al usuario, selección de plantilla, creación del contenedor y
# ejecución del payload de instalación dentro del contenedor.
#
# El payload se copia al contenedor con `pct push` y recibe su configuración en
# un archivo aparte, de modo que ningún valor tecleado por el usuario pasa por
# una línea de comandos (ni por una shell).

RUTA_BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=red.sh
source "${RUTA_BASE}/lib/red.sh"

# --- Entorno ---------------------------------------------------------------

exigir_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "Este script debe ejecutarse como root en el host Proxmox."
        exit 1
    fi
}

exigir_proxmox() {
    local faltan=()
    for herramienta in pct pveam pvesh; do
        command -v "$herramienta" >/dev/null 2>&1 || faltan+=("$herramienta")
    done
    if [[ ${#faltan[@]} -gt 0 ]]; then
        echo "Error: este equipo no parece un nodo Proxmox VE (faltan: ${faltan[*]})."
        exit 1
    fi
}

banner() {
    echo ""
    echo "=== $1 ==="
    echo ""
}

# --- Preguntas al usuario --------------------------------------------------

es_ctid() {
    local ctid="${1:-}"
    [[ "$ctid" =~ ^[0-9]+$ ]] || return 1
    (( ctid >= 100 && ctid <= 999999999 )) || return 1
    return 0
}

es_storage() {
    local storage="${1:-}"
    [[ -n "$storage" ]] || return 1
    pvesh get "/storage/${storage}" >/dev/null 2>&1
}

storages_disponibles() {
    pvesh get /storage 2>/dev/null | awk 'NR > 1 && NF > 0 {print $1}' | tr '\n' ' '
}

preguntar_ctid() {
    preguntar_con_validador \
        "ID del contenedor LXC [${1:-}]: " \
        "${1:-}" \
        es_ctid \
        "El ID debe ser un número entero entre 100 y 999999999."
}

preguntar_storage() {
    local defecto="${1:-}" valor
    while true; do
        if ! read -rp "Nombre del pool de almacenamiento [${defecto}]: " valor; then
            echo "Error: no se pudo leer la entrada (fin del flujo)." >&2
            return 1
        fi
        valor="${valor:-$defecto}"
        if [[ -z "$valor" ]]; then
            echo "Error: debe indicar un pool de almacenamiento." >&2
            continue
        fi
        if ! pvesh get "/storage/${valor}" >/dev/null 2>&1; then
            echo "Error: el almacenamiento '${valor}' no existe en este nodo." >&2
            echo "       Disponibles: $(storages_disponibles)" >&2
            continue
        fi
        if ! pvesh get "/storage/${valor}" 2>/dev/null | grep -q '"rootfs"'; then
            echo "Aviso: '${valor}' no declara el tipo de contenido 'rootfs'." >&2
        fi
        echo "$valor"
        return 0
    done
}

mostrar_resumen() {
    echo ""
    echo "Resumen:"
    local linea
    for linea in "$@"; do
        echo "  ${linea}"
    done
}

confirmar_despliegue() {
    local respuesta
    read -rp "¿Continuar con la creación e instalación? (s/N): " respuesta
    [[ "$respuesta" =~ ^[sS]$ ]]
}

# --- Plantillas ------------------------------------------------------------

# Devuelve el nombre de la plantilla del sistema más reciente para la
# arquitectura del nodo (debian-13 > debian-12 > cualquier otra).
elegir_plantilla() {
    local arquitectura="${1:-}" disponibles="${2:-}" filtrada patron nombre
    [[ -n "$arquitectura" ]] || arquitectura=$(dpkg --print-architecture)
    [[ -n "$disponibles" ]] || disponibles=$(pveam available --section system)
    filtrada=$(printf '%s\n' "$disponibles" | awk -v arch="$arquitectura" '$3 == arch {print $2}')
    for patron in 'debian-13-standard' 'debian-12-standard' 'debian-'; do
        nombre=$(printf '%s\n' "$filtrada" | grep -- "$patron" | sort -V | tail -n 1 || true)
        if [[ -n "$nombre" ]]; then
            echo "$nombre"
            return 0
        fi
    done
    return 1
}

# Descarga la plantilla si el pool de almacenamiento no la tiene todavía.
asegurar_plantilla() {
    local storage="${1:-}" plantilla="${2:-}"
    if pveam list "$storage" 2>/dev/null | grep -qF "$plantilla"; then
        return 0
    fi
    echo "Descargando plantilla ${plantilla}..."
    pveam download "$storage" "$plantilla"
}

# Localiza el contenedor de un servicio: primero por etiqueta, luego por
# nombre de host y, si no hay coincidencia, preguntando el ID.
#   localizar_contenedor <etiqueta> <hostname>
localizar_contenedor() {
    local etiqueta="${1:-}" nombre_host="${2:-}" ctid tags
    while read -r ctid; do
        [[ -n "$ctid" ]] || continue
        tags=$(pct config "$ctid" 2>/dev/null | sed -n 's/^tags: *//p')
        if [[ -n "$tags" && ",${tags}," == *",${etiqueta},"* ]]; then
            echo "$ctid"
            return 0
        fi
    done < <(pct list 2>/dev/null | awk 'NR > 1 && $1 ~ /^[0-9]+$/ {print $1}')

    ctid=$(pct list 2>/dev/null | awk -v h="$nombre_host" 'NR > 1 && $4 == h {print $1; exit}')
    if [[ -n "$ctid" ]]; then
        echo "$ctid"
        return 0
    fi

    echo "No se encontró ningún contenedor con la etiqueta '${etiqueta}' ni con el nombre '${nombre_host}'." >&2
    preguntar_ctid ""
}

# --- Contenedor ------------------------------------------------------------

# Genera una contraseña aleatoria para la root del contenedor.
password_aleatorio() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 10
    else
        dd if=/dev/urandom bs=1 count=10 2>/dev/null | od -An -tx1 | tr -d ' \n'
    fi
}

# crear_contenedor <ctid> <volid> <hostname> <storage> <disco_gb> <cores>
#                 <memoria_mb> <net0> <password>
crear_contenedor() {
    local ctid="$1" volid="$2" hostname="$3" storage="$4" disco="$5"
    local cores="$6" memoria="$7" net0="$8" password="$9"
    pct create "$ctid" "$volid" \
        --hostname "$hostname" \
        --storage "$storage" \
        --rootfs "${storage}:${disco}" \
        --cores "$cores" \
        --memory "$memoria" \
        --swap 512 \
        --net0 "$net0" \
        --nameserver "${DNS_SUGERIDO:-1.1.1.1}" \
        --unprivileged 1 \
        --features "nesting=1,keyctl=1,fuse=1" \
        --onboot 1 \
        --password "$password"
}

# Arranca el contenedor y espera a que tenga red.
arrancar_contenedor() {
    local ctid="$1"
    pct start "$ctid"
    echo "Esperando la red en el contenedor ${ctid}..."
    esperar_red "$ctid"
}

# Espera a que el contenedor tenga una IPv4 (o agota los intentos).
esperar_red() {
    local ctid="$1" intentos="${2:-30}" i
    for (( i = 1; i <= intentos; i++ )); do
        if pct exec "$ctid" -- sh -c \
            'ip -4 -o addr show scope global 2>/dev/null | grep -q .' >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    echo "Aviso: el contenedor ${ctid} no tomó IP a tiempo; se continúa igualmente." >&2
    return 1
}

# Devuelve la IPv4 del contenedor (para los casos con DHCP).
ip_del_contenedor() {
    local ctid="$1"
    pct exec "$ctid" -- sh -c \
        "ip -4 -o addr show scope global | awk '{print \$4}' | cut -d/ -f1 | head -n1" 2>/dev/null || true
}

# --- Payload dentro del contenedor -----------------------------------------

# Escribe un archivo KEY=valor con los valores citados entre comillas por bash
# (%q), de forma que el payload pueda cargarlo sin riesgo de inyección.
#   escribir_config <archivo> CLAVE=valor ...
escribir_config() {
    local destino="$1" par clave valor
    shift
    : > "$destino"
    for par in "$@"; do
        clave="${par%%=*}"
        valor="${par#*=}"
        printf '%s=%q\n' "$clave" "$valor" >> "$destino"
    done
}

# Copia el payload y su configuración al contenedor y lo ejecuta.
#   ejecutar_payload <ctid> <ruta del payload> <ruta del archivo de configuración> [librería común]
ejecutar_payload() {
    local ctid="$1" payload="$2" config="$3" comun="${4:-}"
    local destino_config="/root/servicio.conf" destino_payload="/root/setup.sh"
    pct push "$ctid" "$config" "$destino_config" --perms 0600
    pct push "$ctid" "$payload" "$destino_payload" --perms 0755
    if [[ -n "$comun" ]]; then
        pct push "$ctid" "$comun" /root/comun.sh --perms 0644
        pct exec "$ctid" -- bash "$destino_payload" "$destino_config" /root/comun.sh
    else
        pct exec "$ctid" -- bash "$destino_payload" "$destino_config"
    fi
}
