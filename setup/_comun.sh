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

# Reescribe el comando de coturn en un compose.override.yaml, admitting varios
# rangos de clientes autorizados.
#
# El compose.yaml de la release no se modifica: su actualizador rechaza los
# cambios locales y pide llevarlos a un override. El override reemplaza la
# lista 'command' del servicio, asi que aqui se copia la del compose original
# y se anteponen los --allowed-peer-ip.
#
# --allowed-peer-ip va primero porque coturn procesa los filtros de peers en
# el orden en que aparecen: si se coloca despues de --denied-peer-ip, la
# release lo descarta (la release bloquea las redes privadas 10/8, 172.16/12
# y 192.168/16, justo las que usan los clientes de una red interna).
#
#   escribir_override_coturn <rango> [<rango>...]
escribir_override_coturn() {
    local temporal
    temporal="$(mktemp)"
    {
        echo "services:"
        echo "  coturn:"
        echo "    command:"
        for rango in "$@"; do
            [[ -n "$rango" ]] || continue
            echo "      - \"--allowed-peer-ip=${rango}\""
        done
        awk '
            /^  coturn:/ { en_coturn = 1; next }
            en_coturn && /^  [a-zA-Z0-9_-]+:/ { en_coturn = 0 }
            en_coturn && /^    command:/ { en_command = 1; next }
            en_command && /^      - / { print; next }
            en_command && /^ *#/ { next }
            en_command && (/^[^ ]/ || /^ [^ ]/ || /^  [^ ]/ || /^    [^ ]/) { en_command = 0 }
        ' compose.yaml
    } > "$temporal"
    mv "$temporal" compose.override.yaml
}

# Lee los rangos de clientes que hay ahora en el override.
rangs_del_override() {
    sed -n 's/^ *- "--allowed-peer-ip=\(.*\)"$/\1/p' compose.override.yaml 2>/dev/null || true
}

# Convierte un rango CIDR (IP/prefijo) al formato inicio-fin que acepta
# coturn en --allowed-peer-ip. Un rango IP-IP o una IP simple se devuelve
# tal cual.
#   rango_cidr 192.168.1.0/24  ->  192.168.1.0-192.168.1.255
rango_cidr() {
    local valor="${1:-}" ip prefijo o1 o2 o3 o4 mascara red fin numero
    if [[ "$valor" != */* ]]; then
        echo "$valor"
        return 0
    fi
    ip="${valor%%/*}"
    prefijo="${valor##*/}"
    IFS=. read -r o1 o2 o3 o4 <<< "$ip"
    if (( prefijo < 0 || prefijo > 32 )); then
        echo "$valor"
        return 0
    fi
    numero=$(( (o1 << 24) | (o2 << 16) | (o3 << 8) | o4 ))
    mascara=$(( (0xFFFFFFFF << (32 - prefijo)) & 0xFFFFFFFF ))
    red=$(( numero & mascara ))
    fin=$(( red | (mascara ^ 0xFFFFFFFF) ))
    printf '%d.%d.%d.%d-%d.%d.%d.%d' \
        $(( (red >> 24) & 255 )) $(( (red >> 16) & 255 )) $(( (red >> 8) & 255 )) $(( red & 255 )) \
        $(( (fin >> 24) & 255 )) $(( (fin >> 16) & 255 )) $(( (fin >> 8) & 255 )) $(( fin & 255 ))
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
