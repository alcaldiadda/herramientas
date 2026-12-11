#!/usr/bin/env bash
# Librería de utilidades de red (se carga con `source`, no se ejecuta).
#
# Valida y normaliza los datos de red (IP, máscara, gateway y puente) antes de
# invocar a `pct create`, porque Proxmox es estricto con el formato del net0:
#
#   400 Parameter verification failed.
#   net0: invalid format - format error
#   net0.ip: invalid format - value does not look like a valid ipv4 network configuration
#
# Proxmox exige que el valor de `ip=` sea una IPv4 en notación CIDR
# (IP/PREFIJO, con prefijo entre 8 y 32) o bien `dhcp` / `manual`.
# Una IP suelta (192.168.1.51) o una máscara punteada (192.168.1.51/255.255.255.0)
# son rechazadas. La gateway, en cambio, es una IPv4 simple, sin máscara.

# --- Validación de direcciones ---------------------------------------------

# Valida que el argumento sea una dirección IPv4 (sin máscara).
validar_ipv4() {
    local ip="${1:-}" octeto
    [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for octeto in "${BASH_REMATCH[@]:1:4}"; do
        if (( octeto > 255 )); then
            return 1
        fi
    done
    return 0
}

# Valida una máscara de red en notación de prefijo (8..32, como exige Proxmox).
validar_prefijo() {
    local prefijo="${1:-}"
    [[ "$prefijo" =~ ^[0-9]{1,2}$ ]] || return 1
    (( prefijo >= 8 && prefijo <= 32 )) || return 1
    return 0
}

# --- Datos del host --------------------------------------------------------

# Devuelve el prefijo configurado en el puente indicado (/24 si no se puede deducir).
prefijo_del_puente() {
    local puente="${1:-}" prefijo=""
    if [[ -n "$puente" && -d "/sys/class/net/${puente}" ]]; then
        prefijo=$(ip -4 -o addr show dev "$puente" scope global 2>/dev/null \
            | grep -oE 'inet [0-9]+(\.[0-9]+){3}/[0-9]+' \
            | head -n 1 | cut -d/ -f2 || true)
    fi
    echo "${prefijo:-24}"
}

# Devuelve la gateway sugerida: la del puente indicado y, si no hay, la primera
# ruta por defecto del host.
gateway_por_puente() {
    local puente="${1:-}" gateway=""
    gateway=$(ip -4 route show default 2>/dev/null | awk -v br="$puente" '
        { gw = ""; dev = "";
          for (i = 1; i <= NF; i++) {
              if ($i == "via") gw = $(i + 1);
              if ($i == "dev") dev = $(i + 1);
          }
          if (dev == br && gw != "") { print gw; exit } }' || true)
    if [[ -z "$gateway" ]]; then
        gateway=$(ip -4 route show default 2>/dev/null | awk '
            { for (i = 1; i <= NF; i++) if ($i == "via") { print $(i + 1); exit } }' || true)
    fi
    echo "$gateway"
}

# Devuelve el resolver del host; si es local (systemd-resolved) usa 1.1.1.1,
# porque un 127.x no es alcanzable desde el contenedor.
dns_del_host() {
    local dns
    dns=$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf 2>/dev/null || true)
    if [[ -z "$dns" || "$dns" == 127.* ]]; then
        dns="1.1.1.1"
    fi
    echo "$dns"
}

# --- Normalización ---------------------------------------------------------

# Normaliza lo que el usuario tecleó a un valor que Proxmox acepta:
# "IP/PREFIJO" o "dhcp". Devuelve 1 si la entrada no es utilizable.
normalizar_ip() {
    local entrada="${1:-}" puente="${2:-${PUENTE_RED:-}}" ip prefijo
    case "$entrada" in
        dhcp|DHCP) echo "dhcp"; return 0 ;;
    esac
    if [[ "$entrada" == */* ]]; then
        ip="${entrada%%/*}"
        prefijo="${entrada##*/}"
    else
        ip="$entrada"
        prefijo="$(prefijo_del_puente "$puente")"
    fi
    validar_ipv4 "$ip" || return 1
    validar_prefijo "$prefijo" || return 1
    echo "${ip}/${prefijo}"
}

# Transformador para preguntar_con_validador: usa el puente global PUENTE_RED.
normalizar_ip_bridge() {
    normalizar_ip "${1:-}" "${PUENTE_RED:-}"
}

# Transformador para la gateway: Proxmox no admite máscara en el campo gw.
quitar_mascara() {
    local valor="${1:-}"
    if [[ "$valor" == */* ]]; then
        echo "Aviso: se descarta la máscara de la puerta de enlace." >&2
        valor="${valor%%/*}"
    fi
    echo "$valor"
}

# Valida un nombre de dominio (con subdominios opcionales).
validar_dominio() {
    local dominio="${1:-}"
    [[ "$dominio" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

# Valida un correo electrónico con un formato utilizable como valor YAML.
validar_email() {
    local correo="${1:-}"
    [[ "$correo" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]
}

# Valida un rango de direcciones: una IP, un rango CIDR (IP/prefijo) o un
# rango IP-IP, como los que acepta coturn en --allowed-peer-ip.
validar_cidr() {
    local valor="${1:-}"
    [[ "$valor" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}(/[0-9]{1,2}|-[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})?$ ]]
}

# Lee varias líneas hasta encontrar una vacía (o el fin del flujo). Cada línea
# se devuelve por stdout; la pregunta va al stderr.
preguntar_lista() {
    local linea
    while true; do
        if ! read -rp "$1" linea; then
            break
        fi
        if [[ -z "$linea" ]]; then
            break
        fi
        echo "$linea"
    done
}

# Validador tolerante: acepta el valor vacío (la opción es opcional).
es_cidr_o_vacio() {
    local valor="${1:-}"
    if [[ -z "$valor" ]]; then
        return 0
    fi
    validar_cidr "$valor"
}

# Validador: una IPv4 o un nombre de dominio.
es_ip_o_dominio() {
    local valor="${1:-}"
    validar_ipv4 "$valor" && return 0
    validar_dominio "$valor"
}

# --- Comprobaciones --------------------------------------------------------

# Comprueba que el puente exista en el nodo y, si no, informa de los disponibles.
validar_puente() {
    local puente="${1:-}" disponibles=""
    if ip link show dev "$puente" >/dev/null 2>&1; then
        if [[ ! -d "/sys/class/net/${puente}/bridge" ]]; then
            echo "Aviso: '${puente}' existe pero no es un puente de Linux." >&2
        fi
        return 0
    fi
    for iface in /sys/class/net/*/; do
        [[ -d "${iface}bridge" ]] || continue
        disponibles+="$(basename "${iface}") "
    done
    echo "Error: el puente '${puente}' no existe en este nodo." >&2
    if [[ -n "$disponibles" ]]; then
        echo "Puentes disponibles: ${disponibles}" >&2
    fi
    return 1
}

# Avisa si la IP indicada no parece alcanzable a través del puente elegido.
advertir_red() {
    local ip="${1:-}" puente="${2:-}"
    [[ -n "$ip" && "$ip" != "dhcp" ]] || return 0
    if ! ip -4 route get "$ip" 2>/dev/null | grep -q "dev ${puente}[[:space:]]"; then
        echo "Aviso: la IP ${ip} no es alcanzable por el puente ${puente}." >&2
    fi
    return 0
}

# --- Preguntas al usuario --------------------------------------------------

# Pregunta un valor y lo revalida hasta que sea válido.
#   preguntar_con_validador <prompt> <defecto> <validador> [mensaje] [transformador]
# El validador recibe el valor y devuelve 0 si es válido. El transformador
# (opcional) normaliza el valor antes de validarlo.
preguntar_con_validador() {
    local prompt="${1:-}" defecto="${2:-}" validador="${3:-}" mensaje="${4:-}"
    local transformador="${5:-}" valor salida
    while true; do
        if ! read -rp "$prompt" valor; then
            echo "Error: no se pudo leer la entrada (fin del flujo)." >&2
            return 1
        fi
        valor="${valor:-$defecto}"
        if [[ -n "$transformador" ]]; then
            salida="$("$transformador" "$valor")" || salida=""
        else
            salida="$valor"
        fi
        if [[ -n "$salida" ]] && "$validador" "$salida" >/dev/null 2>&1; then
            echo "$salida"
            return 0
        fi
        echo "Error: '${valor}' no es válido." >&2
        if [[ -n "$mensaje" ]]; then
            echo "$mensaje" >&2
        fi
    done
}

# Validador de la IP interna: "dhcp" o IP/PREFIJO con prefijo entre 8 y 32.
es_ip_interna() {
    local valor="${1:-}" ip prefijo
    [[ "$valor" == "dhcp" ]] && return 0
    ip="${valor%%/*}"
    prefijo="${valor##*/}"
    validar_ipv4 "$ip" || return 1
    validar_prefijo "$prefijo" || return 1
    return 0
}

# Solicita la IP interna del contenedor y la devuelve normalizada (IP/PREFIJO o dhcp).
preguntar_ip_interna() {
    local valor
    valor=$(preguntar_con_validador \
        "IP interna estática con máscara (ej. 192.168.1.51/24, o 'dhcp'): " \
        "" \
        es_ip_interna \
        "Debe ser una IPv4 con máscara (IP/PREFIJO, prefijo entre 8 y 32) o 'dhcp'." \
        normalizar_ip_bridge)
    advertir_red "$valor" "${PUENTE_RED:-}"
    echo "$valor"
}

# Solicita la puerta de enlace y la devuelve como IPv4 simple.
preguntar_gateway() {
    preguntar_con_validador \
        "Puerta de enlace / Gateway [${GATEWAY_SUGERIDO:-}]: " \
        "${GATEWAY_SUGERIDO:-}" \
        validar_ipv4 \
        "Debe ser una IPv4 simple, por ejemplo 192.168.1.1." \
        quitar_mascara
}
