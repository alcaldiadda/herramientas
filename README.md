# Despliegue de Servicios en Proxmox VE

Colección de scripts en Bash diseñada para aprovisionar y desplegar contenedores LXC sin privilegios sobre almacenamiento ZFS en Proxmox VE de forma interactiva, modular y reproducible.

## Estructura del proyecto

```text
scripts/
├── menu.sh               # Lanzador dinámico con detección automática de servicios
├── lib/
│   └── red.sh            # Validación y normalización de los datos de red
└── servicios/
    └── *.sh              # script que isntalará el servicio
```

## Requisitos previos

- Nodo con **Proxmox VE** (acceso `root`).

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

## Agregar nuevos servicios

Para incorporar un nuevo instalador sin modificar `menu.sh`:

1. Crea un nuevo archivo `.sh` dentro de la carpeta `servicios/`.
2. Incluye la etiqueta de metadatos en las primeras líneas del archivo:
   ```bash
   #!/usr/bin/env bash
   # @nombre: Nombre descriptivo del servicio
   ```
3. Al volver a ejecutar `./menu.sh`, el servicio aparecerá listado automáticamente.

## Licencia

Este proyecto está mantenido por la Ilustre Municipalidad de Diego de Almagro (IMDA) y se distribuye bajo la **Licencia MIT**
