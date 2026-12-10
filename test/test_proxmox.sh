#!/usr/bin/env bash
# Pruebas unitarias de lib/proxmox.sh
#
#   bash test/test_proxmox.sh

RAIZ_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/proxmox.sh
source "${RAIZ_REPO}/lib/proxmox.sh"

fallos=0
comprobar() {
    if [[ "$2" == "$3" ]]; then
        printf '  ok   %-54s -> %s\n' "$1" "$3"
    else
        printf '  FAIL %-54s -> %s (esperado: %s)\n' "$1" "$3" "$2"
        fallos=$((fallos + 1))
    fi
}

echo "es_ctid"
comprobar "100 es válido"    "0" "$(es_ctid 100 >/dev/null 2>&1; echo $?)"
comprobar "999999999 válido" "0" "$(es_ctid 999999999 >/dev/null 2>&1; echo $?)"
comprobar "99 es inválido"   "1" "$(es_ctid 99 >/dev/null 2>&1; echo $?)"
comprobar "texto inválido"   "1" "$(es_ctid abc >/dev/null 2>&1; echo $?)"

echo "elegir_plantilla (nodo arm64)"
DISPONIBLES=$'system          debian-13-standard_13.6-1_amd64.tar.zst              amd64\nsystem          debian-13-standard_13.6-1_arm64.tar.zst              arm64\nsystem          debian-13-standard_13.7-1_amd64.tar.zst              amd64\nsystem          debian-12-standard_12.7-1_arm64.tar.zst              arm64'
comprobar "elige la arm64 más nueva" \
    "debian-13-standard_13.6-1_arm64.tar.zst" "$(elegir_plantilla arm64 "$DISPONIBLES")"
comprobar "elige la amd64 más nueva" \
    "debian-13-standard_13.7-1_amd64.tar.zst" "$(elegir_plantilla amd64 "$DISPONIBLES")"
comprobar "sin plantilla para la arquitectura" \
    "1" "$(elegir_plantilla s390x "$DISPONIBLES" >/dev/null 2>&1; echo $?)"

echo "password_aleatorio"
comprobar "20 caracteres hexadecimales" \
    "0" "$([[ "$(password_aleatorio)" =~ ^[0-9a-f]{20}$ ]] && echo 0 || echo 1)"
comprobar "dos contraseñas distintas" \
    "0" "$([[ "$(password_aleatorio)" != "$(password_aleatorio)" ]] && echo 0 || echo 1)"

echo "escribir_config (valores con comillas y metacarácteres)"
archivo=$(mktemp)
escribir_config "$archivo" \
    "CLAVE_SIMPLE=valor" \
    "CLAVE_CON_ESPACIOS=un valor con espacios" \
    "CLAVE_CON_COMILLAS=un 'valor' con \"comillas\"" \
    "CLAVE_CON_COMANDO=\$(id -u)" \
    "CLAVE_CON_DOLLAR=\${HOME}"
echo "  --- archivo generado ---"
sed 's/^/    /' "$archivo"
# se carga en una shell: los valores deben recover intactos
cargado=$(bash -c "set -a; . '$archivo'; set +a; printf '%s|%s|%s|%s|%s' \"\$CLAVE_SIMPLE\" \"\$CLAVE_CON_ESPACIOS\" \"\$CLAVE_CON_COMILLAS\" \"\$CLAVE_CON_COMANDO\" \"\$CLAVE_CON_DOLLAR\"")
comprobar "los valores se recuperan intactos" \
    "valor|un valor con espacios|un 'valor' con \"comillas\"|\$(id -u)|\${HOME}" "$cargado"
comprobar "no se ejecuta el contenido" \
    "0" "$([[ "$(bash -c "set -a; . '$archivo'; set +a; printf '%s' \"\$CLAVE_CON_COMANDO\"")" == '$(id -u)' ]] && echo 0 || echo 1)"
rm -f "$archivo"

echo
if (( fallos == 0 )); then
    echo "test_proxmox.sh: todo correcto."
else
    echo "test_proxmox.sh: ${fallos} fallo(s)."
    exit 1
fi
