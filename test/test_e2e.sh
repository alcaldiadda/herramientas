#!/usr/bin/env bash
# Banco de pruebas end-to-end: simula un nodo Proxmox ARM64 (pct, pveam, pvesh,
# ip y dpkg simulados) y ejecuta los scripts de servicio de principio a fin.
#
#   bash test/test_e2e.sh

RAIZ_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BANCO="$(mktemp -d)"
CONTENEDOR_FAKE="${BANCO}/contenedor"
LOG="${BANCO}/log.txt"
SALIDA="${BANCO}/salida.txt"
export LOG CONTENEDOR_FAKE SALIDA
export BANCO_CONTADOR="${BANCO}/openssl-contador"

limpiar() {
    if [[ "${KEEP_BANCO:-0}" == "1" ]]; then
        echo "  (banco conservado en ${BANCO})"
        return 0
    fi
    if [[ "$(id -u)" -eq 0 ]]; then
        rm -rf "$BANCO"
    else
        sudo -n rm -rf "$BANCO" 2>/dev/null || rm -rf "$BANCO" 2>/dev/null
    fi
}
trap limpiar EXIT

fallos=0
comprobar() {
    if [[ "$2" == "$3" ]]; then
        printf '  ok   %-54s -> %s\n' "$1" "$3"
    else
        printf '  FAIL %-54s -> %s (esperado: %s)\n' "$1" "$3" "$2"
        fallos=$((fallos + 1))
    fi
}

mkdir -p "${BANCO}/bin" "${CONTENEDOR_FAKE}"

# --- Herramientas simuladas ------------------------------------------------

cat > "${BANCO}/bin/ip" << 'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
    -4)
        case "${2:-}" in
            -o) echo "2: vmbr0    inet 192.168.1.10/24 brd 192.168.1.255 scope global vmbr0" ;;
            route)
                case "${3:-}" in
                    show) echo "default via 192.168.1.1 dev vmbr0 proto kernel onlink" ;;
                    get)  echo "192.168.1.51 dev vmbr0 src 192.168.1.10 uid 0" ;;
                esac ;;
        esac ;;
    link)
        if [ "${3:-}" = "dev" ] && [ "${4:-}" = "vmbr0" ]; then
            echo "2: vmbr0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 state UP"
            exit 0
        fi
        exit 1 ;;
esac
MOCK

cat > "${BANCO}/bin/pveam" << 'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
    update) ;;
    available)
        printf '%-15s %-60s %s\n' system debian-13-standard_13.6-1_amd64.tar.zst amd64
        printf '%-15s %-60s %s\n' system debian-13-standard_13.6-1_arm64.tar.zst arm64
        printf '%-15s %-60s %s\n' system debian-13-standard_13.7-1_amd64.tar.zst amd64
        printf '%-15s %-60s %s\n' system debian-12-standard_12.7-1_arm64.tar.zst arm64 ;;
    list) echo "local /var/lib/vz/template/cache/debian-13-standard_13.6-1_arm64.tar.zst" ;;
    download) echo "downloaded ${2}" ;;
esac
MOCK

cat > "${BANCO}/bin/pvesh" << 'MOCK'
#!/usr/bin/env bash
case "${1:-}" in
    get)
        case "${2:-}" in
            /cluster/nextid) echo 101 ;;
            /storage)
                echo "storageid type content"
                echo "local dir vztmpl,iso"
                echo "datapool zfspool vztmpl,iso,rootfs" ;;
            /storage/*) echo '{"storage":"datapool","content":["vztmpl","rootfs"]}' ;;
        esac ;;
esac
MOCK

cat > "${BANCO}/bin/dpkg" << 'MOCK'
#!/usr/bin/env bash
[ "${1:-}" = "--print-architecture" ] && echo arm64
MOCK

cat > "${BANCO}/bin/openssl" << 'MOCK'
#!/usr/bin/env bash
# openssl rand -hex <bytes>: devuelve <bytes*2> caracteres hexadecimales,
# distintos en cada llamada.
bytes="${3:-16}"
contador="${BANCO_CONTADOR:-/tmp/.mock-openssl-contador}"
n=$(cat "$contador" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$contador"
printf '%0*x' $((bytes * 2)) "$n"
MOCK

cat > "${BANCO}/bin/pct" << 'MOCK'
#!/usr/bin/env bash
mkdir -p "$CONTENEDOR_FAKE"
sub="${1:-}"; shift
case "$sub" in
    status) exit 1 ;;                                  # el contenedor no existe
    create) echo "CREATE $*" >> "$LOG" ;;
    start)  echo "START $*" >> "$LOG" ;;
    list)   printf '%-10s %-10s %-10s %-20s\n' VMID Status Lock Name
            printf '%-10s %-10s %-10s %-20s\n' 101 running "" crossdesk ;;
    config) echo "hostname: crossdesk"; echo "tags: servicio-crossdesk" ;;
    set)
        # pct set <vmid> --tags <valor>: Proxmox solo admite [a-z0-9_][a-z0-9_+.-]*
        while [ $# -gt 0 ]; do
            case "$1" in
                --tags)
                    shift
                    etiqueta="${1:-}"
                    if [[ ! "$etiqueta" =~ ^[a-z0-9_][a-z0-9_+.-]*$ ]]; then
                        echo "invalid format - invalid characters in tag" >&2
                        exit 2
                    fi
                    echo "SET tags=${etiqueta}" >> "$LOG" ;;
            esac
            shift
        done ;;
    push)
        # pct push <vmid> <file> <destination> [--perms X]
        destino="${3}"
        mkdir -p "$(dirname "${CONTENEDOR_FAKE}${destino}")"
        cp "$2" "${CONTENEDOR_FAKE}${destino}"
        echo "PUSH $2 -> $destino" >> "$LOG" ;;
    exec)
        vmid="${1:-}"; shift
        [ "${1:-}" = "--" ] && shift
        if [ "${1:-}" = "sh" ]; then
            case "$*" in
                *awk*) echo "192.168.1.51" ;;          # ip_del_contenedor
                *) exit 0 ;;                           # esperar_red
            esac
        fi
        if [ "${1:-}" = "grep" ]; then
            # Rangos de clientes que hay ahora en el override
            sed -n 's/^ *- "--allowed-peer-ip=\(.*\)"$/\1/p' \
                "${CONTENEDOR_FAKE}/opt/crossdesk/compose.override.yaml" 2>/dev/null
            exit 0
        fi
        if [ "${1:-}" = "bash" ] && [ "${2:-}" = "/root/setup.sh" ]; then
            # Simula la ejecución del payload: carga la configuración y
            # registra las variables que el payload recibiría.
            set -a
            . "${CONTENEDOR_FAKE}${3:-}"
            set +a
            for variable in NPM_BASE_DIR NPM_IMAGEN NPM_MEMORIA_CONTAINER \
                           NPM_ADMIN_EMAIL NPM_ADMIN_PASSWORD \
                           CROSSDESK_BASE_DIR CROSSDESK_IP CROSSDESK_IP_EXTERNA \
                           CROSSDESK_PEERS_PERMITIDOS; do
                [ -n "${!variable:-}" ] && echo "CONFIG ${variable}=${!variable}" >> "$LOG"
            done
            exit 0
        fi
        if [ "${1:-}" = "bash" ] && [ "${2:-}" = "/root/peers.sh" ]; then
            # Simula el script de edición: aplica altas y bajas y anota el
            # resultado, como haría el script real dentro del contenedor.
            set -a
            . "${CONTENEDOR_FAKE}/root/peers.conf"
            set +a
            expande() {
                local v="$1" ip prefijo o1 o2 o3 o4 mascara red fin
                case "$v" in */*) ;; *) echo "$v"; return ;; esac
                ip="${v%%/*}"; prefijo="${v##*/}"
                IFS=. read -r o1 o2 o3 o4 <<< "$ip"
                mascara=$(( (0xFFFFFFFF << (32 - prefijo)) & 0xFFFFFFFF ))
                red=$(( ((o1 << 24) | (o2 << 16) | (o3 << 8) | o4) & mascara ))
                fin=$(( red | (mascara ^ 0xFFFFFFFF) ))
                printf '%d.%d.%d.%d-%d.%d.%d.%d' \
                    $(( (red >> 24) & 255 )) $(( (red >> 16) & 255 )) $(( (red >> 8) & 255 )) $(( red & 255 )) \
                    $(( (fin >> 24) & 255 )) $(( (fin >> 16) & 255 )) $(( (fin >> 8) & 255 )) $(( fin & 255 ))
            }
            actual=$(sed -n 's/^ *- "--allowed-peer-ip=\(.*\)"$/\1/p' \
                "${CONTENEDOR_FAKE}/opt/crossdesk/compose.override.yaml" 2>/dev/null)
            resultado=""
            for r in $actual; do
                quitar=""
                for q in $(echo "${QUITAR:-}" | tr ',' ' '); do
                    [ "$(expande "$q")" = "$r" ] && quitar="$r"
                done
                [ -n "$quitar" ] && continue
                resultado="${resultado}${resultado:+ }${r}"
            done
            for r in $(echo "${AGREGAR:-}" | tr ',' ' '); do
                [ -n "$r" ] || continue
                case " $resultado " in *" $r "*) continue ;; esac
                resultado="${resultado}${resultado:+ }${r}"
            done
            echo "PEERS QUITAR=${QUITAR:-} AGREGAR=${AGREGAR:-} RESULTADO=${resultado}" >> "$LOG"
            echo "UP --no-build" >> "$LOG"
            exit 0
        fi
        echo "EXEC $*" >> "$LOG" ;;
esac
exit 0
MOCK

chmod +x "${BANCO}/bin/"*

# --- Ejecución de los servicios -------------------------------------------

ejecutar_servicio() {
    # ejecutar_servicio <script> <entradas por línea>
    local script="$1"; shift
    : > "$LOG"
    : > "$SALIDA"
    if [[ "$(id -u)" -eq 0 ]]; then
        printf '%s\n' "$@" | env PATH="${BANCO}/bin:${PATH}" LOG="$LOG" SALIDA="$SALIDA" \
            CONTENEDOR_FAKE="$CONTENEDOR_FAKE" BANCO_CONTADOR="$BANCO_CONTADOR" \
            bash "${RAIZ_REPO}/servicios/${script}" > "$SALIDA" 2>&1
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        printf '%s\n' "$@" | sudo -n env PATH="${BANCO}/bin:${PATH}" LOG="$LOG" SALIDA="$SALIDA" \
            CONTENEDOR_FAKE="$CONTENEDOR_FAKE" BANCO_CONTADOR="$BANCO_CONTADOR" \
            bash "${RAIZ_REPO}/servicios/${script}" > "$SALIDA" 2>&1
    else
        echo "  (omitido: se necesita root o sudo sin contraseña)"
        return 1
    fi
    return 0
}

ejecutar_servicio_modo() {
    # ejecutar_servicio_modo <script> <modo> <entradas por línea>
    local script="$1" modo="$2"; shift 2
    : > "$LOG"
    : > "$SALIDA"
    if [[ "$(id -u)" -eq 0 ]]; then
        printf '%s\n' "$@" | env PATH="${BANCO}/bin:${PATH}" LOG="$LOG" SALIDA="$SALIDA" \
            CONTENEDOR_FAKE="$CONTENEDOR_FAKE" BANCO_CONTADOR="$BANCO_CONTADOR" \
            bash "${RAIZ_REPO}/servicios/${script}" "$modo" > "$SALIDA" 2>&1
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        printf '%s\n' "$@" | sudo -n env PATH="${BANCO}/bin:${PATH}" LOG="$LOG" SALIDA="$SALIDA" \
            CONTENEDOR_FAKE="$CONTENEDOR_FAKE" BANCO_CONTADOR="$BANCO_CONTADOR" \
            bash "${RAIZ_REPO}/servicios/${script}" "$modo" > "$SALIDA" 2>&1
    else
        echo "  (omitido: se necesita root o sudo sin contraseña)"
        return 1
    fi
    return 0
}

echo "=== nginx.sh con la IP escrita SIN máscara (192.168.1.51) ==="
ejecutar_servicio nginx.sh "" "192.168.1.51" "" "" "admin@example.com" "s"
comprobar "net0 con la IP en notación CIDR" \
    "1" "$(grep -c 'net0 name=eth0,bridge=vmbr0,ip=192.168.1.51/24,gw=192.168.1.1' "$LOG")"
comprobar "plantilla arm64 (no la amd64 más nueva)" \
    "1" "$(grep -c 'debian-13-standard_13.6-1_arm64.tar.zst' "$LOG")"
comprobar "la plantilla amd64 no se usa" \
    "0" "$(grep -c 'debian-13-standard_13.7-1_amd64.tar.zst' "$LOG")"
comprobar "el contenedor se creó" "1" "$(grep -c '^CREATE' "$LOG")"
comprobar "el contenedor arrancó" "1" "$(grep -c '^START' "$LOG")"
comprobar "se fijó contraseña de root" "1" "$(grep -c -- '--password 00000000000000000001' "$LOG")"
comprobar "el payload se copió al contenedor" "1" "$(grep -c 'PUSH .*setup/nginx.sh -> /root/setup.sh' "$LOG")"
comprobar "la configuración se copió separada" "1" "$(grep -c 'PUSH .* -> /root/servicio.conf' "$LOG")"
comprobar "el payload recibe la base de datos" "1" "$(grep -c 'CONFIG NPM_BASE_DIR=/opt/npm' "$LOG")"
comprobar "la imagen está fijada a una versión" "1" "$(grep -c 'CONFIG NPM_IMAGEN=jc21/nginx-proxy-manager:2.17.1' "$LOG")"
comprobar "el payload recibe el correo del administrador" \
    "1" "$(grep -c 'CONFIG NPM_ADMIN_EMAIL=admin@example.com' "$LOG")"
comprobar "el payload recibe una contraseña de administrador" \
    "1" "$(grep -cE 'CONFIG NPM_ADMIN_PASSWORD=[0-9a-f]{20}$' "$LOG")"
comprobar "el payload NO recibe la contraseña de ejemplo" \
    "0" "$(grep -c 'changeme' "$LOG")"
comprobar "la URL del panel no lleva la máscara" \
    "1" "$(grep -c 'Panel de administración: http://192.168.1.51:81' "$SALIDA")"
comprobar "se muestra el correo del administrador" \
    "1" "$(grep -c 'Usuario: admin@example.com' "$SALIDA")"
comprobar "se muestra una contraseña generada" \
    "1" "$(grep -cE 'Contraseña: [0-9a-f]{20}$' "$SALIDA")"

echo
echo "=== crossdesk.sh con una dirección de clientes válida ==="
# CTID, IP, gateway, dirección externa, rangos de clientes (lista), pool, confirmar
ejecutar_servicio crossdesk.sh "" "192.168.1.50/24" "192.168.1.1" "203.0.113.10" \
    "192.168.1.0/24" "10.0.0.0/8" "" "" "s"
comprobar "la dirección de clientes llega al payload" \
    "1" "$(grep -c 'CONFIG CROSSDESK_IP_EXTERNA=203.0.113.10' "$LOG")"
comprobar "la IP interna real se pasó al payload" \
    "1" "$(grep -c 'CONFIG CROSSDESK_IP=192.168.1.51' "$LOG")"
comprobar "el rango de clientes autorizados llega al payload" \
    "1" "$(grep -c 'CONFIG CROSSDESK_PEERS_PERMITIDOS=192.168.1.0/24' "$LOG")"
comprobar "el contenedor se creó" "1" "$(grep -c '^CREATE' "$LOG")"
comprobar "se etiquetó el contenedor (formato válido para Proxmox)" \
    "1" "$(grep -c '^SET tags=servicio-crossdesk' "$LOG")"
comprobar "el payload se copió al contenedor" "1" "$(grep -c 'PUSH .*setup/crossdesk.sh -> /root/setup.sh' "$LOG")"

echo
echo "=== crossdesk.sh con una dirección de clientes maliciosa (debe rechazarse) ==="
ejecutar_servicio crossdesk.sh "" "192.168.1.50/24" "192.168.1.1" \
    "x'; touch ${CONTENEDOR_FAKE}/inyectado; echo '" "" "" "s"
comprobar "el contenedor NO se creó (la entrada se rechazó)" \
    "0" "$(grep -c '^CREATE' "$LOG")"
comprobar "el payload no ejecutó el intento de inyección" \
    "0" "$(ls "${CONTENEDOR_FAKE}/inyectado" 2>/dev/null | wc -l)"

echo
echo "=== crossdesk.sh con un dominio como dirección (debe rechazarse) ==="
ejecutar_servicio crossdesk.sh "" "192.168.1.50/24" "192.168.1.1" "example.com" "" "" "s"
comprobar "el contenedor NO se creó (un dominio no sirve para el certificado)" \
    "0" "$(grep -c '^CREATE' "$LOG")"

echo
echo "=== crossdesk.sh en modo editar: agregar y quitar rangos ==="
mkdir -p "${CONTENEDOR_FAKE}/opt/crossdesk"
cat > "${CONTENEDOR_FAKE}/opt/crossdesk/compose.override.yaml" << 'OVERRIDE'
services:
  coturn:
    command:
      - "--allowed-peer-ip=192.168.1.0-192.168.1.255"
      - -n
      - "--listening-port=3478"
OVERRIDE
ejecutar_servicio_modo crossdesk.sh editar "192.168.1.0/24" "" "10.0.0.0/8" ""
comprobar "el contenedor se localizó por la etiqueta" \
    "1" "$(grep -c 'PEERS QUITAR=192.168.1.0/24 AGREGAR=10.0.0.0/8' "$LOG")"
comprobar "el rango quitado desaparece y el nuevo queda" \
    "1" "$(grep -c 'RESULTADO=10.0.0.0/8' "$LOG")"
comprobar "se recreó coturn con el nuevo comando" \
    "1" "$(grep -c 'UP --no-build' "$LOG")"
comprobar "se empujó el script de edición al contenedor" \
    "1" "$(grep -c 'PUSH .*setup/crossdesk-peers.sh -> /root/peers.sh' "$LOG")"
comprobar "se empujó la configuración de edición" \
    "1" "$(grep -c 'PUSH .* -> /root/peers.conf' "$LOG")"

echo
if (( fallos == 0 )); then
    echo "test_e2e.sh: todo correcto."
else
    echo "test_e2e.sh: ${fallos} fallo(s)."
    exit 1
fi
