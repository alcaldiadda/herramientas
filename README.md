# Despliegue de Servicios en Proxmox VE

Colección de scripts en Bash diseñada para aprovisionar y desplegar contenedores LXC sin privilegios sobre almacenamiento ZFS en Proxmox VE de forma interactiva, modular y reproducible.

## Estructura del proyecto

```text
herramientas/
├── menu.sh                  # Lanzador dinámico con detección automática de servicios
├── lib/
│   ├── red.sh               # Validación y normalización de los datos de red
│   └── proxmox.sh           # Esqueleto común: CTID, pool, plantilla, creación y payload
├── setup/
│   ├── _comun.sh            # Funciones compartidas dentro del contenedor
│   ├── nginx.sh             # Payload de instalación de Nginx Proxy Manager
│   └── crossdesk.sh         # Payload de instalación de CrossDesk
├── servicios/
│   └── *.sh                 # Un script por servicio (los detecta el menú)
└── test/
    ├── run.sh               # Ejecuta todas las pruebas
    ├── test_red.sh          # Pruebas de lib/red.sh
    ├── test_proxmox.sh      # Pruebas de lib/proxmox.sh
    └── test_e2e.sh          # Pruebas de extremo a extremo con un nodo simulado
```

## Requisitos previos

- Nodo con **Proxmox VE** (acceso `root`).
- Las herramientas `pct`, `pveam` y `pvesh` (las trae Proxmox).
- Un puente de red existente en el nodo (por defecto `vmbr0`).

## Uso rápido

1. Otorga permisos de ejecución al lanzador principal:

   ```bash
   chmod +x menu.sh
   ```

2. Ejecuta el menú interactivo:

   ```bash
   ./menu.sh
   ```

3. Selecciona el servicio que deseas desplegar y completa los parámetros de red solicitados (CTID, IP estática interna, puerta de enlace y dominio/IP externa).

## Parámetros de red

La IP interna se indica en notación **CIDR**: `IP/PREFIJO` (ej. `192.168.1.51/24`), también
se admite `dhcp`. Proxmox rechaza el valor `ip=` si no viene en ese formato:

```
400 Parameter verification failed.
net0: invalid format - format error
net0.ip: invalid format - value does not look like a valid ipv4 network configuration
```

Si se escribe una IP sin máscara, `lib/red.sh` la normaliza usando el prefijo configurado en el
puente; si el valor es irrecoverable, el script lo explica y vuelve a pedir la IP en lugar de
fallar en `pct create`. La puerta de enlace se indica como IPv4 simple (sin máscara) y el script
verifica que el puente indicado exista en el nodo.

## Cómo se despliega cada servicio

1. Se valida el entorno: root, herramientas de Proxmox, puente de red, CTID libre y pool existente.
2. Se preguntan los datos de red y el pool de almacenamiento, y se normalizan.
3. Se elige la plantilla del sistema según la **arquitectura del nodo** (`arm64` en un Raspberry
   Pi, `amd64` en un PC) y se descarga si el pool no la tiene.
4. Se crea el contenedor con `pct create`, con contraseña de root generada, y se espera a que
   tome IP (en lugar de un `sleep` fijo).
5. Se copian al contenedor el payload (`setup/<servicio>.sh`) y un archivo de configuración con
   `pct push`, y se ejecutan con `pct exec`. Los valores tecleados por el usuario viajan en ese
   archivo, nunca en una línea de comandos.

### Administrador del panel (Nginx Proxy Manager)

Nginx Proxy Manager no trae cuenta por defecto desde la versión 2.13: la primera visita al
panel (puerto `81`) muestra un asistente para crearla, y las guías que mencionan
`admin@example.com` / `changeme` quedaron obsoletas. Para que el panel quede usable sin
intervención manual, el script pasa `INITIAL_ADMIN_EMAIL` e `INITIAL_ADMIN_PASSWORD` al
contenedor, con una contraseña generada al azar que se muestra al final del despliegue.

- El correo se pregunta durante el despliegue (por defecto `admin@example.com`); Nginx Proxy
  Manager lo usa para los avisos de renovación de Let's Encrypt.
- La contraseña queda anotada en el log del contenedor
  (`Creating a new user: <correo> with password: ...`), por lo que conviene cambiarla en el
  primer acceso: la aplicación no lo exige por su cuenta.
- Las variables solo se aplican cuando la base de datos no tiene ningún usuario, de modo que
  en los arranques posteriores no se vuelve a crear la cuenta.

## Pruebas

```bash
bash test/run.sh
```

`test/test_e2e.sh` simula un nodo Proxmox (herramientas `pct`, `pveam`, `pvesh`, `ip` y `dpkg`
falsas) y ejecuta los servicios de principio a fin, comprobando el `net0` generado, la
selección de plantilla y el traspaso de la configuración.

## Seguridad

- El contenedor recibe una contraseña de root aleatoria, que se muestra al final del despliegue.
- Los valores escritos por el usuario se transportan en un archivo de configuración con las
  comillas de bash (`printf %q`), de modo que no pueden inyectar comandos en el payload.
- El firewall de Proxmox **no** se activa por omisión: con reglas nuevas el contenedor quedaría
  sin acceso entrante y el panel dejaría de ser accesible. Para activarlo, añade `firewall=1` al
  `net0` y define las reglas correspondientes en el nodo.

## Agregar nuevos servicios

Para incorporar un nuevo instalador sin modificar `menu.sh`:

1. Crea un nuevo archivo `.sh` dentro de la carpeta `servicios/`.
2. Incluye la etiqueta de metadatos en las primeras líneas del archivo:
   ```bash
   #!/usr/bin/env bash
   # @nombre: Nombre descriptivo del servicio
   # @descripcion: Texto breve que muestra el menú (opcional)
   ```
3. Añade el payload de instalación en `setup/<nombre>.sh`, que se ejecutará dentro del
   contenedor con `pct exec`.
4. Al volver a ejecutar `./menu.sh`, el servicio aparecerá listado automáticamente.

## Licencia

Este proyecto es mantenido por la Ilustre Municipalidad de Diego de Almagro (IMDA) y se distribuye bajo la **Licencia MIT**
