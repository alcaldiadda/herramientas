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
MODOS_MOSTRAR=()
for ruta in "${RUTAS_SCRIPTS[@]}"; do
  titulo=$(grep -m 1 "^# @nombre:" "$ruta" | tr -d '\r' | sed 's/^# @nombre:[[:space:]]*//' || true)
  descripcion=$(grep -m 1 "^# @descripcion:" "$ruta" | tr -d '\r' | sed 's/^# @descripcion:[[:space:]]*//' || true)
  modos=$(grep -m 1 "^# @modo:" "$ruta" | tr -d '\r' | sed 's/^# @modo:[[:space:]]*//' || true)
  if [[ -z "$titulo" ]]; then
    titulo="$(basename "$ruta")"
  fi
  NOMBRES_MOSTRAR+=("$titulo")
  DESCRIPCIONES_MOSTRAR+=("$descripcion")
  MODOS_MOSTRAR+=("$modos")
done

etiqueta_modo() {
  case "$1" in
    instalar) echo "Instalar" ;;
    editar) echo "Editar configuración" ;;
    *) echo "$1" ;;
  esac
}

banner_principal() {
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
}

banner_principal

read -rp "Selecciona una opción: " OPCION

if [[ "$OPCION" == "0" ]]; then
  exit 0
fi

if ! [[ "$OPCION" =~ ^[0-9]+$ ]] || (( OPCION < 1 || OPCION > ${#RUTAS_SCRIPTS[@]} )); then
  echo "Opción inválida."
  exit 1
fi

INDICE=$((OPCION - 1))
SCRIPT_SELECCIONADO="${RUTAS_SCRIPTS[$INDICE]}"
MODOS="${MODOS_MOSTRAR[$INDICE]}"

# Un servicio puede declarar modos (instalar, editar...). Si no declara
# ninguno, se ejecuta directamente.
if [[ -z "$MODOS" ]]; then
  [[ -x "$SCRIPT_SELECCIONADO" ]] || chmod +x "$SCRIPT_SELECCIONADO"
  exec "$SCRIPT_SELECCIONADO"
fi

while true; do
  echo ""
  echo "=== ${NOMBRES_MOSTRAR[$INDICE]} ==="
  echo ""

  ETIQUETAS_MODOS=()
  VALORES_MODOS=()
  numero=1
  for modo in ${MODOS//,/ }; do
    ETIQUETAS_MODOS+=("$(etiqueta_modo "$modo")")
    VALORES_MODOS+=("$modo")
    printf "  %d) %s\n" "$numero" "$(etiqueta_modo "$modo")"
    numero=$((numero + 1))
  done
  printf "  %d) Volver\n" "$numero"
  echo ""

  read -rp "Selecciona una opción: " OPCION_MODO

  if ! [[ "$OPCION_MODO" =~ ^[0-9]+$ ]] || (( OPCION_MODO < 1 || OPCION_MODO > numero )); then
    echo "Opción inválida."
    continue
  fi

  if (( OPCION_MODO == numero )); then
    banner_principal
    read -rp "Selecciona una opción: " OPCION
    if [[ "$OPCION" == "0" ]]; then
      exit 0
    fi
    if ! [[ "$OPCION" =~ ^[0-9]+$ ]] || (( OPCION < 1 || OPCION > ${#RUTAS_SCRIPTS[@]} )); then
      echo "Opción inválida."
      exit 1
    fi
    INDICE=$((OPCION - 1))
    SCRIPT_SELECCIONADO="${RUTAS_SCRIPTS[$INDICE]}"
    MODOS="${MODOS_MOSTRAR[$INDICE]}"
    continue
  fi

  MODO="${VALORES_MODOS[$((OPCION_MODO - 1))]}"
  [[ -x "$SCRIPT_SELECCIONADO" ]] || chmod +x "$SCRIPT_SELECCIONADO"
  exec "$SCRIPT_SELECCIONADO" "$MODO"
done
