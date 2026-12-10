#!/usr/bin/env bash
# Payload de instalación de CrossDesk.
# Se ejecuta dentro del contenedor LXC (copiado con `pct push`).
#
#   bash /root/setup.sh /root/servicio.conf [/root/comun.sh]
#
# Los valores llegan en el archivo de configuración, nunca en la línea de
# comandos, para que ningún dato tecleado por el usuario sea interpretado.

set -euo pipefail

CONF="${1:?falta el archivo de configuración}"
COMUN="${2:-}"

if [[ -n "$COMUN" && -f "$COMUN" ]]; then
    # shellcheck disable=SC1090
    . "$COMUN"
fi

for funcion in instalar_docker esperar_puerto configurar_env rango_cidr; do
    if ! declare -F "$funcion" >/dev/null; then
        echo "Error: no se pudo cargar la librería común (${COMUN:-no indicada})." >&2
        exit 1
    fi
done

set -a
# shellcheck disable=SC1090
. "$CONF"
set +a

BASE="${CROSSDESK_BASE_DIR:?falta CROSSDESK_BASE_DIR}"
IP_INTERNA="${CROSSDESK_IP:?falta CROSSDESK_IP}"
IP_EXTERNA="${CROSSDESK_IP_EXTERNA:?falta CROSSDESK_IP_EXTERNA}"
PEERS_PERMITIDOS="${CROSSDESK_PEERS_PERMITIDOS:-}"
RELEASES="https://github.com/kunkundi/crossdesk-server/releases/latest/download"

# Reescribe el comando de coturn para admitir un rango de clientes.
# El compose.yaml de la release no se modifica (su actualizador rechaza los
# cambios locales): la diferencia va en un override, que reemplaza la lista
# 'command' del servicio coturn.
#
# --allowed-peer-ip va primero porque coturn procesa los filtros de peers en
# el orden en que aparecen: si se coloca después de --denied-peer-ip, la
# Release lo descarta (la release bloquea las redes privadas 10/8, 172.16/12
# y 192.168/16, justo las que usan los clientes de una red interna).
escribir_override_coturn() {
    local permitidos="$1" temporal
    temporal="$(mktemp)"
    {
        echo "services:"
        echo "  coturn:"
        echo "    command:"
        if [[ -n "$permitidos" ]]; then
            echo "      - \"--allowed-peer-ip=${permitidos}\""
        fi
        awk '
            /^  coturn:/ { en_coturn = 1; next }
            en_coturn && /^  [a-zA-Z0-9_-]+:/ { en_coturn = 0 }
            en_coturn && /^    command:/ { en_command = 1; next }
            en_command && /^      - / { print; next }
            en_command && /^ *#/ { next }
            en_command && (/^[^ ]/ || /^ [^ ]/ || /^  [^ ]/ || /^    [^ ]/) { en_command = 0 }
        ' compose.yaml
    } > "$temporal"
    mv "$temporal" compose.override.yaml
}

echo "[1/6] Preparando ${BASE}"
mkdir -p "${BASE}/data" "${BASE}/logs"
cd "${BASE}"

echo "[2/6] Instalando Docker y las herramientas necesarias (curl, openssl)"
instalar_docker openssl

echo "[3/6] Descargando compose.yaml y env.example"
curl -fsSLO "${RELEASES}/compose.yaml"
curl -fsSLO "${RELEASES}/env.example"

echo "[4/6] Configurando el .env"
cp env.example .env
# Coturn usa estas dos variables con papeles distintos:
#   --listening-ip / --relay-ip  -> INTERNAL_IP  (la IP local del contenedor)
#   --external-ip                -> EXTERNAL_IP/INTERNAL_IP (la que anuncian los clientes)
configurar_env .env "INTERNAL_IP" "${IP_INTERNA}"
configurar_env .env "EXTERNAL_IP" "${IP_EXTERNA}"
configurar_env .env "MIN_PORT" "50000"
configurar_env .env "MAX_PORT" "50200"
configurar_env .env "COTURN_AUTH_SECRET" "$(openssl rand -hex 32)"
configurar_env .env "COTURN_STATELESS_NONCE_SECRET" "$(openssl rand -hex 32)"
configurar_env .env "CROSSDESK_DATA_DIR" "${BASE}/data"
configurar_env .env "CROSSDESK_LOG_DIR" "${BASE}/logs"

echo "[5/6] Ajustando el comando de coturn"
if [[ -n "$PEERS_PERMITIDOS" ]]; then
    # coturn no entiende notación CIDR en --allowed-peer-ip: se convierte
    # al rango inicio-fin que sí acepta.
    RANGO=$(rango_cidr "$PEERS_PERMITIDOS")
    escribir_override_coturn "$RANGO"
    echo "  Clientes autorizados: ${RANGO}"
else
    rm -f compose.override.yaml
    echo "  Sin --allowed-peer-ip: solo pueden relayed los clientes públicos."
fi

echo "[6/6] Levantando el servicio"
docker compose config -q
docker compose pull --policy missing
docker compose up -d --no-build

if esperar_puerto 127.0.0.1 "${CROSSDESK_SERVER_PORT:-9099}" 30; then
    echo "El servidor CrossDesk ya responde."
else
    echo "Aviso: el servidor no respondió a tiempo; revise 'docker compose logs' dentro del contenedor." >&2
fi
