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

for funcion in instalar_docker esperar_puerto configurar_env; do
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
RELEASES="https://github.com/kunkundi/crossdesk-server/releases/latest/download"

echo "[1/5] Preparando ${BASE}"
mkdir -p "${BASE}/data" "${BASE}/logs"
cd "${BASE}"

echo "[2/5] Instalando Docker y las herramientas necesarias (curl, openssl)"
instalar_docker openssl

echo "[3/5] Descargando compose.yaml y env.example"
curl -fsSLO "${RELEASES}/compose.yaml"
curl -fsSLO "${RELEASES}/env.example"

echo "[4/5] Configurando el .env"
cp env.example .env
configurar_env .env "EXTERNAL_IP" "${IP_EXTERNA}"
configurar_env .env "INTERNAL_IP" "${IP_INTERNA}"
configurar_env .env "MIN_PORT" "50000"
configurar_env .env "MAX_PORT" "50200"
configurar_env .env "COTURN_AUTH_SECRET" "$(openssl rand -hex 32)"
configurar_env .env "COTURN_STATELESS_NONCE_SECRET" "$(openssl rand -hex 32)"
configurar_env .env "CROSSDESK_DATA_DIR" "${BASE}/data"
configurar_env .env "CROSSDESK_LOG_DIR" "${BASE}/logs"

echo "[5/5] Levantando el servicio"
docker compose config -q
docker compose pull --policy missing
docker compose up -d --no-build

if esperar_puerto 127.0.0.1 "${CROSSDESK_SERVER_PORT:-9099}" 30; then
    echo "El servidor CrossDesk ya responde."
else
    echo "Aviso: el servidor no respondió a tiempo; revise 'docker compose logs' dentro del contenedor." >&2
fi
