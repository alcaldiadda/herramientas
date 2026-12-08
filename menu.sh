#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec /usr/bin/env bash "$0" "$@"
fi

set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
  echo "Este script debe ejecutarse como root en el host Proxmox."
  exit 1
fi

DIRECTORIO_BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIRECTORIO_SERVICIOS="${DIRECTORIO_BASE}/servicios"

mkdir -p "$DIRECTORIO_SERVICIOS"

mapfile -t RUTAS_SCRIPTS < <(find "$DIRECTORIO_SERVICIOS" -maxdepth 1 -type f -name "*.sh" | sort)

if [[ ${#RUTAS_SCRIPTS[@]} -eq 0 ]]; then
  echo "No se encontraron scripts en ${DIRECTORIO_SERVICIOS}"
  exit 1
fi

NOMBRES_MOSTRAR=()
for ruta in "${RUTAS_SCRIPTS[@]}"; do
  sed -i 's/\r$//' "$ruta"
  titulo=$(grep -m 1 "^# @nombre:" "$ruta" | sed 's/^# @nombre:[[:space:]]*//' || true)
  if [[ -z "$titulo" ]]; then
    titulo="$(basename "$ruta")"
  fi
  NOMBRES_MOSTRAR+=("$titulo")
done

clear
cat << 'EOF'
██╗███╗   ███╗██████╗  █████╗ 
██║████╗ ████║██╔══██╗██╔══██╗
██║██╔████╔██║██║  ██║███████║
██║██║╚██╔╝██║██║  ██║██╔══██║
██║██║ ╚═╝ ██║██████╔╝██║  ██║
╚═╝╚═╝     ╚═╝╚═════╝ ╚═╝  ╚═╝
EOF
echo "----------------------------------------"
echo " Ilustre Municipalidad de Diego de Almagro"
echo " Instala y despliega servicios en proxmox "
echo " Versión: 1.0 - Autor: GEPD                              "
echo "----------------------------------------"
echo ""

for i in "${!NOMBRES_MOSTRAR[@]}"; do
  printf "  %d) %s\n" "$((i + 1))" "${NOMBRES_MOSTRAR[$i]}"
done
echo "  0) Salir"
echo ""

read -rp "Selecciona una opción: " OPCION

if [[ "$OPCION" == "0" ]]; then
  exit 0
fi

if ! [[ "$OPCION" =~ ^[0-9]+$ ]] || (( OPCION < 1 || OPCION > ${#RUTAS_SCRIPTS[@]} )); then
  echo "Opción inválida."
  exit 1
fi

SCRIPT_SELECCIONADO="${RUTAS_SCRIPTS[$((OPCION - 1))]}"
chmod +x "$SCRIPT_SELECCIONADO"
exec "$SCRIPT_SELECCIONADO"
