#!/usr/bin/env bash
# Pruebas unitarias de lib/red.sh
#
#   bash test/test_red.sh

RAIZ_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/red.sh
source "${RAIZ_REPO}/lib/red.sh"

fallos=0
comprobar() { # comprobar <descripción> <esperado> <real>
    if [[ "$2" == "$3" ]]; then
        printf '  ok   %-54s -> %s\n' "$1" "$3"
    else
        printf '  FAIL %-54s -> %s (esperado: %s)\n' "$1" "$3" "$2"
        fallos=$((fallos + 1))
    fi
}

echo "validar_ipv4"
comprobar "IPv4 válida"                 "0" "$(validar_ipv4 192.168.1.51 >/dev/null 2>&1; echo $?)"
comprobar "octeto fuera de rango"        "1" "$(validar_ipv4 192.168.1.256 >/dev/null 2>&1; echo $?)"
comprobar "faltan octetos"               "1" "$(validar_ipv4 192.168.1 >/dev/null 2>&1; echo $?)"
comprobar "con máscara"                  "1" "$(validar_ipv4 192.168.1.51/24 >/dev/null 2>&1; echo $?)"
comprobar "vacía"                        "1" "$(validar_ipv4 '' >/dev/null 2>&1; echo $?)"
comprobar "con espacio al final"         "1" "$(validar_ipv4 '192.168.1.51 ' >/dev/null 2>&1; echo $?)"

echo "validar_prefijo (Proxmox exige 8..32)"
comprobar "/24"       "0" "$(validar_prefijo 24 >/dev/null 2>&1; echo $?)"
comprobar "/32"       "0" "$(validar_prefijo 32 >/dev/null 2>&1; echo $?)"
comprobar "/8"        "0" "$(validar_prefijo 8 >/dev/null 2>&1; echo $?)"
comprobar "/7"        "1" "$(validar_prefijo 7 >/dev/null 2>&1; echo $?)"
comprobar "/33"       "1" "$(validar_prefijo 33 >/dev/null 2>&1; echo $?)"
comprobar "no numérico" "1" "$(validar_prefijo '24a' >/dev/null 2>&1; echo $?)"

echo "validar_dominio / es_ip_o_dominio"
comprobar "dominio válido"              "0" "$(validar_dominio example.com >/dev/null 2>&1; echo $?)"
comprobar "subdominio válido"           "0" "$(validar_dominio acme.example.com >/dev/null 2>&1; echo $?)"
comprobar "dominio sin punto"           "1" "$(validar_dominio example >/dev/null 2>&1; echo $?)"
comprobar "IPv4 o dominio"              "0" "$(es_ip_o_dominio 203.0.113.10 >/dev/null 2>&1; echo $?)"
comprobar "IPv4 o dominio (dominio)"    "0" "$(es_ip_o_dominio example.com >/dev/null 2>&1; echo $?)"
comprobar "IPv4 o dominio (basura)"     "1" "$(es_ip_o_dominio 'a b' >/dev/null 2>&1; echo $?)"

echo "normalizar_ip"
comprobar "IP suelta -> IP/24"           "192.168.1.51/24" "$(normalizar_ip 192.168.1.51 vmbr0 2>/dev/null)"
comprobar "IP/16 se respeta"             "192.168.1.51/16" "$(normalizar_ip 192.168.1.51/16 vmbr0 2>/dev/null)"
comprobar "IP/24 se respeta"             "192.168.1.51/24" "$(normalizar_ip 192.168.1.51/24 vmbr0 2>/dev/null)"
comprobar "dhcp"                         "dhcp"             "$(normalizar_ip dhcp vmbr0 2>/dev/null)"
comprobar "máscara punteada -> error"    ""                "$(normalizar_ip 192.168.1.51/255.255.255.0 vmbr0 2>/dev/null)"
comprobar "prefijo 7 -> error"           ""                "$(normalizar_ip 192.168.1.51/7 vmbr0 2>/dev/null)"
comprobar "IP inválida -> error"         ""                "$(normalizar_ip 999.1.1.1/24 vmbr0 2>/dev/null)"
comprobar "texto -> error"               ""                "$(normalizar_ip hola vmbr0 2>/dev/null)"

echo "preguntar_ip_interna (entrada por stdin)"
comprobar "acepta IP suelta"             "192.168.1.51/24" "$(printf '192.168.1.51\n' | preguntar_ip_interna vmbr0 2>/dev/null)"
comprobar "reintenta y acepta"           "192.168.1.52/24" "$(printf 'basura\n192.168.1.52\n' | preguntar_ip_interna vmbr0 2>/dev/null)"
comprobar "acepta dhcp"                  "dhcp"             "$(printf 'dhcp\n' | preguntar_ip_interna vmbr0 2>/dev/null)"

echo "preguntar_gateway"
GATEWAY_SUGERIDO="192.168.1.1"
comprobar "acepta gateway"               "192.168.1.1"     "$(printf '192.168.1.1\n' | preguntar_gateway 2>/dev/null)"
comprobar "usa la sugerida"              "192.168.1.1"     "$(printf '\n' | preguntar_gateway 2>/dev/null)"
comprobar "descarta la máscara"          "192.168.1.1"     "$(printf '192.168.1.1/24\n' | preguntar_gateway 2>/dev/null)"
comprobar "reintenta gateway"            "10.0.0.1"        "$(printf 'xyz\n10.0.0.1\n' | preguntar_gateway 2>/dev/null)"

echo "validar_puente"
comprobar "puente inexistente"           "1" "$(validar_puente vmbr0-inexistente >/dev/null 2>&1; echo $?)"
puente_real=$(for iface in /sys/class/net/*/; do [[ -d "${iface}bridge" ]] && basename "${iface}"; done | head -n 1)
comprobar "puente existente (${puente_real})" "0" "$(validar_puente "$puente_real" >/dev/null 2>&1; echo $?)"

echo "dns_del_host"
comprobar "devuelve una IPv4"            "0" "$(validar_ipv4 "$(dns_del_host)" >/dev/null 2>&1; echo $?)"

echo
if (( fallos == 0 )); then
    echo "test_red.sh: todo correcto."
else
    echo "test_red.sh: ${fallos} fallo(s)."
    exit 1
fi
