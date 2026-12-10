#!/usr/bin/env bash
# @nombre: CrossDesk - Software de administración remota

set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "Este script debe ejecutarse como root en el host Proxmox."
  exit 1
fi

RUTA_BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/red.sh
source "${RUTA_BASE}/lib/red.sh"

PUENTE_RED="vmbr0"

CTID_SUGERIDO=$(pvesh get /cluster/nextid 2>/dev/null || echo "100")
GATEWAY_SUGERIDO=$(gateway_por_puente "$PUENTE_RED")

if ! validar_puente "$PUENTE_RED"; then
  exit 1
fi

echo "=== Configuración de despliegue de CrossDesk en Proxmox ==="

read -rp "ID del contenedor LXC [${CTID_SUGERIDO}]: " CTID
CTID="${CTID:-$CTID_SUGERIDO}"

if pct status "$CTID" &> /dev/null; then
  echo "Error: El contenedor $CTID ya existe."
  exit 1
fi

IP_CON_MASCARA=$(preguntar_ip_interna "$PUENTE_RED")
GATEWAY=$(preguntar_gateway)

while [[ -z "${IP_EXTERNA:-}" ]]; do
  read -rp "IP pública o dominio externo para CrossDesk: " IP_EXTERNA
done

read -rp "Nombre del pool ZFS destino [datapool]: " STORAGE_ZFS
STORAGE_ZFS="${STORAGE_ZFS:-datapool}"

echo ""
echo "Resumen:"
echo "  CTID: ${CTID} | Storage: ${STORAGE_ZFS}"
echo "  Red interna: ${IP_CON_MASCARA} (GW: ${GATEWAY}) | Puente: ${PUENTE_RED}"
echo "  Dirección externa: ${IP_EXTERNA}"
read -rp "¿Continuar con la creación e instalación? (s/N): " CONFIRMAR
if [[ ! "$CONFIRMAR" =~ ^[sS]$ ]]; then
  echo "Operación cancelada."
  exit 0
fi

HOSTNAME_CT="crossdesk"
STORAGE_PLANTILLA="local"
DISCO_GB="16"
RAM_MB="2048"
CORES="2"
DIRECTORIO_BASE="/opt/crossdesk"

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
  apt-get install -y -qq curl openssl ca-certificates

  curl -fsSL https://get.docker.com | sh

  mkdir -p ${DIRECTORIO_BASE}/data ${DIRECTORIO_BASE}/logs
  cd ${DIRECTORIO_BASE}

  curl -fsSLO https://github.com/kunkundi/crossdesk-server/releases/latest/download/compose.yaml
  curl -fsSLO https://github.com/kunkundi/crossdesk-server/releases/latest/download/env.example

  SECRETO_AUTH=\$(openssl rand -hex 32)
  SECRETO_NONCE=\$(openssl rand -hex 32)

  cp env.example .env

  sed -i 's|^EXTERNAL_IP=.*|EXTERNAL_IP=${IP_EXTERNA}|' .env
  sed -i 's|^INTERNAL_IP=.*|INTERNAL_IP=${IP_INTERNA_LIMPIA}|' .env
  sed -i 's|^MIN_PORT=.*|MIN_PORT=50000|' .env
  sed -i 's|^MAX_PORT=.*|MAX_PORT=50200|' .env
  sed -i \"s|^COTURN_AUTH_SECRET=.*|COTURN_AUTH_SECRET=\${SECRETO_AUTH}|\" .env
  sed -i \"s|^COTURN_STATELESS_NONCE_SECRET=.*|COTURN_STATELESS_NONCE_SECRET=\${SECRETO_NONCE}|\" .env
  sed -i 's|^CROSSDESK_DATA_DIR=.*|CROSSDESK_DATA_DIR=${DIRECTORIO_BASE}/data|' .env
  sed -i 's|^CROSSDESK_LOG_DIR=.*|CROSSDESK_LOG_DIR=${DIRECTORIO_BASE}/logs|' .env

  docker compose config -q
  docker compose pull
  docker compose up -d
"

echo ""
if [[ "$IP_CON_MASCARA" == "dhcp" ]]; then
  echo "Despliegue completado en el contenedor ${CTID}."
else
  echo "Despliegue completado en el contenedor ${CTID} (${IP_INTERNA_LIMPIA})."
fi
echo "Certificado raíz disponible en: ${DIRECTORIO_BASE}/data/certs/crossdesk.cn_root.crt"
