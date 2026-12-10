#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec /usr/bin/env bash "$0" "$@"
fi

set -euo pipefail

# shellcheck source=lib/proxmox.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/proxmox.sh"

exigir_root

DIRECTORIO_SERVICIOS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/servicios"

mkdir -p "$DIRECTORIO_SERVICIOS"

mapfile -t RUTAS_SCRIPTS < <(find "$DIRECTORIO_SERVICIOS" -maxdepth 1 -type f -name "*.sh" | sort)

if [[ ${#RUTAS_SCRIPTS[@]} -eq 0 ]]; then
  echo "No se encontraron scripts en ${DIRECTORIO_SERVICIOS}"
  exit 1
fi

# Los metadatos se leen tal cual están: el menu no modifica los archivos del repo.
NOMBRES_MOSTRAR=()
DESCRIPCIONES_MOSTRAR=()
for ruta in "${RUTAS_SCRIPTS[@]}"; do
  titulo=$(grep -m 1 "^# @nombre:" "$ruta" | tr -d '\r' | sed 's/^# @nombre:[[:space:]]*//' || true)
  descripcion=$(grep -m 1 "^# @descripcion:" "$ruta" | tr -d '\r' | sed 's/^# @descripcion:[[:space:]]*//' || true)
  if [[ -z "$titulo" ]]; then
    titulo="$(basename "$ruta")"
  fi
  NOMBRES_MOSTRAR+=("$titulo")
  DESCRIPCIONES_MOSTRAR+=("$descripcion")
done

if [[ -t 1 ]]; then
  clear
fi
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
  if [[ -n "${DESCRIPCIONES_MOSTRAR[$i]}" ]]; then
    printf "     %s\n" "${DESCRIPCIONES_MOSTRAR[$i]}"
  fi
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
[[ -x "$SCRIPT_SELECCIONADO" ]] || chmod +x "$SCRIPT_SELECCIONADO"
exec "$SCRIPT_SELECCIONADO"
