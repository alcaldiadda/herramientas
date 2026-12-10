#!/usr/bin/env bash
# Payload de instalación de Nginx Proxy Manager.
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

for funcion in instalar_docker esperar_puerto; do
    if ! declare -F "$funcion" >/dev/null; then
        echo "Error: no se pudo cargar la librería común (${COMUN:-no indicada})." >&2
        exit 1
    fi
done

set -a
# shellcheck disable=SC1090
. "$CONF"
set +a

BASE="${NPM_BASE_DIR:?falta NPM_BASE_DIR}"
IMAGEN="${NPM_IMAGEN:-jc21/nginx-proxy-manager:2.17.1}"
MEMORIA="${NPM_MEMORIA_CONTAINER:-768M}"
ADMIN_EMAIL="${NPM_ADMIN_EMAIL:?falta NPM_ADMIN_EMAIL}"
ADMIN_PASSWORD="${NPM_ADMIN_PASSWORD:?falta NPM_ADMIN_PASSWORD}"

echo "[1/4] Preparando ${BASE}"
mkdir -p "${BASE}/data" "${BASE}/letsencrypt"
cd "${BASE}"

echo "[2/4] Escribiendo compose.yaml (imagen ${IMAGEN})"
cat > compose.yaml << EOF
services:
  proxy-manager:
    image: ${IMAGEN}
    restart: unless-stopped
    environment:
      INITIAL_ADMIN_EMAIL: "${ADMIN_EMAIL}"
      INITIAL_ADMIN_PASSWORD: "${ADMIN_PASSWORD}"
    ports:
      - "80:80"
      - "81:81"
      - "443:443"
    volumes:
      - ./data:/data
      - ./letsencrypt:/etc/letsencrypt
    deploy:
      resources:
        limits:
          memory: ${MEMORIA}
EOF

# El archivo contiene la contraseña del administrador: solo root debe leerlo.
chmod 600 compose.yaml

echo "[3/4] Instalando Docker"
instalar_docker

echo "[4/4] Levantando el servicio"
docker compose config -q
docker compose pull
docker compose up -d

if esperar_puerto 127.0.0.1 81 30; then
    echo "El panel de administración ya responde en el puerto 81."
else
    echo "Aviso: el panel no respondió a tiempo; revise 'docker compose logs' dentro del contenedor." >&2
fi
