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

# Normaliza lo que el usuario tecleó a un valor que Proxmox acepta:
# "IP/PREFIJO" o "dhcp". Devuelve 1 si la entrada no es utilizable.
normalizar_ip() {
    local entrada="${1:-}" puente="${2:-}" ip prefijo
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

# Comprueba que el puente exista en el nodo y, si no, informa de los disponibles.
validar_puente() {
    local puente="${1:-}" disponibles
    if [[ -d "/sys/class/net/${puente}" ]]; then
        return 0
    fi
    disponibles=$(for iface in /sys/class/net/*; do
        [[ -d "${iface}/bridge" ]] && basename "$iface"
    done | tr '\n' ' ')
    echo "Error: el puente '${puente}' no existe en este nodo." >&2
    if [[ -n "${disponibles// /}" ]]; then
        echo "Puentes disponibles: ${disponibles}" >&2
    fi
    return 1
}

# Avisa si la IP indicada no parece alcanzable a través del puente elegido.
advertir_red() {
    local ip="${1:-}" puente="${2:-}"
    [[ -n "$ip" && "$ip" != "dhcp" ]] || return 0
    if ! ip -4 route get "$ip" 2>/dev/null | grep -q "dev ${puente}\b"; then
        echo "Aviso: la IP ${ip} no es alcanzable por el puente ${puente}." >&2
    fi
    return 0
}

# Solicita la IP interna del contenedor y la devuelve normalizada (IP/PREFIJO o dhcp).
preguntar_ip_interna() {
    local puente="${1:-}" entrada
    while true; do
        read -rp "IP interna estática con máscara (ej. 192.168.1.51/24, o 'dhcp'): " entrada
        if ip_normalizada=$(normalizar_ip "$entrada" "$puente"); then
            advertir_red "$ip_normalizada" "$puente"
            echo "$ip_normalizada"
            return 0
        fi
        echo "Error: '${entrada}' no es válido." >&2
        echo "       Use una IPv4 con máscara (IP/PREFIJO, prefijo entre 8 y 32) o 'dhcp'." >&2
    done
}

# Solicita la puerta de enlace y la devuelve como IPv4 simple (Proxmox no admite máscara aquí).
preguntar_gateway() {
    local entrada
    while true; do
        read -rp "Puerta de enlace / Gateway [${GATEWAY_SUGERIDO:-}]: " entrada
        entrada="${entrada:-$GATEWAY_SUGERIDO}"
        if [[ "$entrada" == */* ]]; then
            echo "Aviso: se descarta la máscara de la puerta de enlace." >&2
            entrada="${entrada%%/*}"
        fi
        if validar_ipv4 "$entrada"; then
            echo "$entrada"
            return 0
        fi
        echo "Error: '${entrada}' no es una IPv4 válida." >&2
    done
}
