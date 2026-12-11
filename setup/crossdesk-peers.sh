#!/usr/bin/env bash
# Reconfigura los rangos de clientes autorizados del servidor TURN y recrea el
# contenedor de coturn. Se ejecuta dentro del contenedor LXC.
#
#   bash /root/peers.sh /root/peers.conf
#
# El archivo de configuración lleva:
#   DEPLOY_DIR=/opt/crossdesk
#   QUITAR=192.168.1.0/24,10.0.0.0/8
#   AGREGAR=192.168.2.0/24

set -euo pipefail

CONF="${1:?falta el archivo de configuración}"
COMUN="${2:-}"

# Los archivos que se empujan al contenedor no se quedan ahí.
trap 'rm -f /root/peers.conf /root/peers.sh /root/comun.sh' EXIT

if [[ -n "$COMUN" && -f "$COMUN" ]]; then
    # shellcheck disable=SC1090
    . "$COMUN"
fi

for funcion in rango_cidr escribir_override_coturn rangs_del_override esperar_puerto_tcp; do
    if ! declare -F "$funcion" >/dev/null; then
        echo "Error: no se pudo cargar la librería común (${COMUN:-no indicada})." >&2
        exit 1
    fi
done

set -a
# shellcheck disable=SC1090
. "$CONF"
set +a

DEPLOY_DIR="${DEPLOY_DIR:?falta DEPLOY_DIR}"
QUITAR="${QUITAR:-}"
AGREGAR="${AGREGAR:-}"

cd "$DEPLOY_DIR"

# --- Estado actual ---------------------------------------------------------

declare -a actuales=()
declare -a resultado=()
declare -A vistos=()

while read -r rango; do
    [[ -n "$rango" ]] && actuales+=("$rango")
done < <(rangs_del_override)

# Los rangos que se quitan también se expanden, para que quitar
# '192.168.1.0/24' coincida con el '192.168.1.0-192.168.1.255' guardado.
declare -a quitar=()
if [[ -n "$QUITAR" ]]; then
    IFS=',' read -r -a _quitar <<< "$QUITAR"
    for rango in "${_quitar[@]}"; do
        [[ -n "$rango" ]] && quitar+=("$(rango_cidr "$rango")")
    done
fi

declare -a agregar=()
if [[ -n "$AGREGAR" ]]; then
    IFS=',' read -r -a _agregar <<< "$AGREGAR"
    for rango in "${_agregar[@]}"; do
        [[ -n "$rango" ]] && agregar+=("$(rango_cidr "$rango")")
    done
fi

contiene() {
    local valor="$1"; shift
    local item
    for item in "$@"; do
        if [[ "$item" == "$valor" ]]; then
            return 0
        fi
    done
    return 1
}

for rango in "${actuales[@]}"; do
    if ! contiene "$rango" "${quitar[@]+"${quitar[@]}"}"; then
        if [[ -z "${vistos[$rango]:-}" ]]; then
            vistos[$rango]=1
            resultado+=("$rango")
        fi
    fi
done
for rango in "${agregar[@]}"; do
    if [[ -z "${vistos[$rango]:-}" ]]; then
        vistos[$rango]=1
        resultado+=("$rango")
    fi
done

echo "Rangos actuales: ${actuales[*]:-ninguno}"
echo "Rangos resultantes: ${resultado[*]:-ninguno}"

# --- Aplicar ----------------------------------------------------------------

if [[ -f compose.override.yaml ]]; then
    cp compose.override.yaml compose.override.yaml.bak
fi

# El override se genera siempre (aunque no queden rangos): el comando de
# coturn queda siempre definido por nosotros y no por la release.
escribir_override_coturn "${resultado[@]}"

if ! docker compose config -q; then
    echo "Error: la configuración resultante no es válida; se restaura la anterior." >&2
    if [[ -f compose.override.yaml.bak ]]; then
        mv compose.override.yaml.bak compose.override.yaml
    else
        rm -f compose.override.yaml
    fi
    exit 1
fi

if ! docker compose up -d --no-build; then
    echo "Error: no se pudo recrear coturn; se restaura la configuración anterior." >&2
    if [[ -f compose.override.yaml.bak ]]; then
        mv compose.override.yaml.bak compose.override.yaml
        docker compose up -d --no-build || true
    fi
    exit 1
fi

rm -f compose.override.yaml.bak

# El arranque de coturn puede fallar al enlazar (IP inexistente, puerto
# ocupado): se le da unos segundos antes de darlo por bueno.
sleep 3
docker compose ps

if command -v ss >/dev/null 2>&1; then
    if ss -tulnp 2>/dev/null | grep -q ":3478 "; then
        echo "Coturn está escuchando en el puerto 3478."
    else
        echo "Aviso: coturn no aparece escuchando en el puerto 3478." >&2
    fi
fi
echo "Rangos de clientes autorizados: ${resultado[*]:-ninguno}"
