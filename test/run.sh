#!/usr/bin/env bash
# Ejecuta todas las pruebas del proyecto.
#
#   bash test/run.sh

RAIZ_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fallos=0
for prueba in "${RAIZ_REPO}"/test/test_*.sh; do
    echo "=== $(basename "$prueba") ==="
    if ! bash "$prueba"; then
        fallos=$((fallos + 1))
    fi
    echo
done

if (( fallos == 0 )); then
    echo "Todas las pruebas pasan."
else
    echo "Fallos en ${fallos} archivo(s) de pruebas."
    exit 1
fi
