#!/usr/bin/env bash
# Funciones comunes a los payloads que se ejecutan dentro del contenedor.
# El archivo se copia al contenedor con `pct push` y el payload lo carga.

# Instala Docker Engine y el plugin de compose a partir del script oficial.
# Se pueden pasar paquetes adicionales (por ejemplo "openssl").
#   instalar_docker [paquete extra...]
instalar_docker() {
    echo "[docker] Instalando Docker Engine y el plugin compose..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends curl ca-certificates "$@"
    curl -fsSL https://get.docker.com | sh
}

# Espera a que un puerto HTTP(S) responda.
#   esperar_puerto <host> <puerto> [intentos]
esperar_puerto() {
    local host="$1" puerto="${2:-}" intentos="${3:-30}" i
    for (( i = 1; i <= intentos; i++ )); do
        if curl -sk -o /dev/null --max-time 3 "https://${host}:${puerto}/" ||
            curl -s -o /dev/null --max-time 3 "http://${host}:${puerto}/"; then
            return 0
        fi
        sleep 2
    done
    return 1
}

# Actualiza o agrega una clave en un archivo .env sin romper los valores que
# contienen '|', '&' o barras invertidas.
#   configurar_env <archivo> <clave> <valor>
configurar_env() {
    local archivo="$1" clave="$2" valor="$3" temporal
    temporal="$(mktemp)"
    VALOR_A_ESCRIBIR="$valor" awk -v clave="$clave" '
        BEGIN { FS = "="; OFS = "=" }
        $1 == clave { print clave "=" ENVIRON["VALOR_A_ESCRIBIR"]; encontrado = 1; next }
        { print }
        END { if (!encontrado) print clave "=" ENVIRON["VALOR_A_ESCRIBIR"] }
    ' "$archivo" > "$temporal"
    mv "$temporal" "$archivo"
}
