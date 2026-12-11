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

for funcion in instalar_docker esperar_puerto esperar_puerto_tcp configurar_env rango_cidr escribir_override_coturn; do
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
# Los secretos solo admiten hexadecimal: cualquier otro caracter (por ejemplo
# '>') romperia la linea del .env o el comando de coturn.
SECRETO_AUTH="$(openssl rand -hex 32)"
SECRETO_NONCE="$(openssl rand -hex 32)"
if [[ ! "$SECRETO_AUTH" =~ ^[0-9a-f]+$ || ! "$SECRETO_NONCE" =~ ^[0-9a-f]+$ ]]; then
    echo "Error: los secretos generados no son hexadecimales." >&2
    exit 1
fi
configurar_env .env "COTURN_AUTH_SECRET" "${SECRETO_AUTH}"
configurar_env .env "COTURN_STATELESS_NONCE_SECRET" "${SECRETO_NONCE}"
configurar_env .env "CROSSDESK_DATA_DIR" "${BASE}/data"
configurar_env .env "CROSSDESK_LOG_DIR" "${BASE}/logs"

echo "[5/6] Ajustando el comando de coturn"
# El override se genera siempre: sin el, el comando sería el de la release.
# coturn no entiende notación CIDR en --allowed-peer-ip: cada rango se
# convierte al formato inicio-fin que sí acepta.
RANGOS=()
IFS=',' read -r -a _permitidos <<< "$PEERS_PERMITIDOS"
for rango in "${_permitidos[@]}"; do
    [[ -n "$rango" ]] || continue
    RANGOS+=("$(rango_cidr "$rango")")
done
escribir_override_coturn "${RANGOS[@]}"
if (( ${#RANGOS[@]} > 0 )); then
    echo "  Clientes autorizados: ${RANGOS[*]}"
else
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

# Coturn escucha en el puerto TURN: si no abre, es que no pudo enlazar.
if esperar_puerto_tcp "${IP_INTERNA}" "${COTURN_PORT:-3478}" 15; then
    echo "Coturn escucha en ${IP_INTERNA}:${COTURN_PORT:-3478}."
else
    echo "Aviso: coturn no está escuchando en ${IP_INTERNA}:${COTURN_PORT:-3478}." >&2
    echo "       Revise 'docker compose logs coturn' (suele ser un --listening-ip que no existe)." >&2
fi
