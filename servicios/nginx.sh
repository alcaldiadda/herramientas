#!/usr/bin/env bash
# @nombre: Nginx Proxy Manager - Proxy inverso y certificados SSL

set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "Este script debe ejecutarse como root en el host Proxmox."
  exit 1
fi

RUTA_BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/red.sh
source "${RUTA_BASE}/lib/red.sh"

PUENTE_RED="vmbr0"

CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "101")
GATEWAY_SUGERIDO=$(gateway_por_puente "$PUENTE_RED")

if ! validar_puente "$PUENTE_RED"; then
  exit 1
fi

echo "=== Configuración de despliegue de Nginx Proxy Manager en Proxmox ==="

read -rp "ID del contenedor LXC [${CTID_SUGERIDO}]: " CTID
CTID="${CTID:-$CTID_SUGERIDO}"

if pct status "$CTID" &> /dev/null; then
  echo "Error: El contenedor $CTID ya existe."
  exit 1
fi

IP_CON_MASCARA=$(preguntar_ip_interna "$PUENTE_RED")
GATEWAY=$(preguntar_gateway)

read -rp "Nombre del pool ZFS destino [datapool]: " STORAGE_ZFS
STORAGE_ZFS="${STORAGE_ZFS:-datapool}"

echo ""
echo "Resumen:"
echo "  CTID: ${CTID} | Hostname: nginx-proxy | Storage: ${STORAGE_ZFS}"
echo "  Red interna: ${IP_CON_MASCARA} (GW: ${GATEWAY}) | Puente: ${PUENTE_RED}"
read -rp "¿Continuar con la creación e instalación? (s/N): " CONFIRMAR
if [[ ! "$CONFIRMAR" =~ ^[sS]$ ]]; then
  echo "Operación cancelada."
  exit 0
fi

HOSTNAME_CT="nginx-proxy"
STORAGE_PLANTILLA="local"
DISCO_GB="8"
RAM_MB="1024"
CORES="1"
DIRECTORIO_BASE="/opt/npm"

pveam update > /dev/null
ARQUITECTURA=$(dpkg --print-architecture)
PLANTILLA_NOMBRE=$(pveam available --section system | awk -v arch="$ARQUITECTURA" '$3 == arch && /debian-13-standard/ {print $2}' | sort -V | tail -n 1)

if [[ -z "$PLANTILLA_NOMBRE" ]]; then
  PLANTILLA_NOMBRE=$(pveam available --section system | awk -v arch="$ARQUITECTURA" '$3 == arch && /debian-12-standard/ {print $2}' | sort -V | tail -n 1)
fi

if [[ -z "$PLANTILLA_NOMBRE" ]]; then
  echo "Aviso: no hay plantilla Debian 13/12 para la arquitectura ${ARQUITECTURA}, se usa la última disponible."
  PLANTILLA_NOMBRE=$(pveam available --section system | awk -v arch="$ARQUITECTURA" '$3 == arch {print $2}' | sort -V | tail -n 1)
fi

if [[ -z "$PLANTILLA_NOMBRE" ]]; then
  echo "Error: no hay plantillas del sistema disponibles para la arquitectura ${ARQUITECTURA}."
  exit 1
fi

if ! pveam list "$STORAGE_PLANTILLA" | grep -q "$PLANTILLA_NOMBRE"; then
  echo "Descargando plantilla ${PLANTILLA_NOMBRE}..."
  pveam download "$STORAGE_PLANTILLA" "$PLANTILLA_NOMBRE"
fi

NET0="name=eth0,bridge=${PUENTE_RED},ip=${IP_CON_MASCARA},gw=${GATEWAY}"

echo "Creando contenedor LXC ${CTID} en ${STORAGE_ZFS}..."
echo "  net0: ${NET0}"
pct create "$CTID" "${STORAGE_PLANTILLA}:vztmpl/${PLANTILLA_NOMBRE}" \
  --hostname "$HOSTNAME_CT" \
  --storage "$STORAGE_ZFS" \
  --rootfs "${STORAGE_ZFS}:${DISCO_GB}" \
  --cores "$CORES" \
  --memory "$RAM_MB" \
  --swap 512 \
  --net0 "$NET0" \
  --nameserver "1.1.1.1" \
  --unprivileged 1 \
  --features "nesting=1,keyctl=1" \
  --onboot 1

pct start "$CTID"

echo "Esperando red en el contenedor ${CTID}..."
sleep 5

IP_INTERNA_LIMPIA="${IP_CON_MASCARA%%/*}"

pct exec "$CTID" -- bash -c "
  set -euo pipefail
  export DEBIAN_FRONTEND=noninteractive

  apt-get update -qq
  apt-get install -y -qq curl ca-certificates

  curl -fsSL https://get.docker.com | sh

  mkdir -p ${DIRECTORIO_BASE}/data ${DIRECTORIO_BASE}/letsencrypt
  cd ${DIRECTORIO_BASE}

  cat << 'EOF' > compose.yaml
services:
  npm:
    image: jc21/nginx-proxy-manager:latest
    restart: unless-stopped
    ports:
      - \"80:80\"
      - \"81:81\"
      - \"443:443\"
    volumes:
      - ./data:/data
      - ./letsencrypt:/etc/letsencrypt
EOF

  docker compose config -q
  docker compose pull
  docker compose up -d
"

echo ""
echo "Despliegue completado en el contenedor ${CTID}."
if [[ "$IP_CON_MASCARA" == "dhcp" ]]; then
  echo "Panel de administración: http://<IP-del-contenedor>:81"
else
  echo "Panel de administración: http://${IP_INTERNA_LIMPIA}:81"
fi
echo "Usuario por defecto: admin@example.com | Contraseña: changeme"
