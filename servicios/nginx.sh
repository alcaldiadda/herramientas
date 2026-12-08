#!/usr/bin/env bash
# @nombre: Nginx Proxy Manager - Proxy inverso y certificados SSL

set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "Este script debe ejecutarse como root en el host Proxmox."
  exit 1
fi

CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "101")
GATEWAY_SUGERIDO=$(ip route | awk '/default/ {print $3; exit}')

echo "=== Configuración de despliegue de Nginx Proxy Manager en Proxmox ==="

read -rp "ID del contenedor LXC [${CTID_SUGERIDO}]: " CTID
CTID="${CTID:-$CTID_SUGERIDO}"

if pct status "$CTID" &> /dev/null; then
  echo "Error: El contenedor $CTID ya existe."
  exit 1
fi

while [[ -z "${IP_CON_MASCARA:-}" ]]; do
  read -rp "IP interna estática con máscara (ej. 192.168.1.51/24): " IP_CON_MASCARA
done

while [[ -z "${GATEWAY:-}" ]]; do
  read -rp "Puerta de enlace / Gateway [${GATEWAY_SUGERIDO}]: " GATEWAY
  GATEWAY="${GATEWAY:-$GATEWAY_SUGERIDO}"
done

read -rp "Nombre del pool ZFS destino [datapool]: " STORAGE_ZFS
STORAGE_ZFS="${STORAGE_ZFS:-datapool}"

echo ""
echo "Resumen:"
echo "  CTID: ${CTID} | Hostname: nginx-proxy | Storage: ${STORAGE_ZFS}"
echo "  Red interna: ${IP_CON_MASCARA} (GW: ${GATEWAY})"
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
PUENTE_RED="vmbr0"
DIRECTORIO_BASE="/opt/npm"

pveam update > /dev/null
PLANTILLA_NOMBRE=$(pveam available --section system | awk '/debian-13-standard/ {print $2}' | sort -V | tail -n 1)

if [[ -z "$PLANTILLA_NOMBRE" ]]; then
  PLANTILLA_NOMBRE=$(pveam available --section system | awk '/debian-12-standard/ {print $2}' | sort -V | tail -n 1)
fi

if ! pveam list "$STORAGE_PLANTILLA" | grep -q "$PLANTILLA_NOMBRE"; then
  echo "Descargando plantilla ${PLANTILLA_NOMBRE}..."
  pveam download "$STORAGE_PLANTILLA" "$PLANTILLA_NOMBRE"
fi

echo "Creando contenedor LXC ${CTID} en ${STORAGE_ZFS}..."
pct create "$CTID" "${STORAGE_PLANTILLA}:vztmpl/${PLANTILLA_NOMBRE}" \
  --hostname "$HOSTNAME_CT" \
  --storage "$STORAGE_ZFS" \
  --rootfs "${STORAGE_ZFS}:${DISCO_GB}" \
  --cores "$CORES" \
  --memory "$RAM_MB" \
  --swap 512 \
  --net0 "name=eth0,bridge=${PUENTE_RED},ip=${IP_CON_MASCARA},gw=${GATEWAY}" \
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
echo "Panel de administración: http://${IP_INTERNA_LIMPIA}:81"
echo "Usuario por defecto: admin@example.com | Contraseña: changeme"
