# Despliegue de Servicios en Proxmox VE

Colección de scripts en Bash diseñada para aprovisionar y desplegar contenedores LXC sin privilegios sobre almacenamiento ZFS en Proxmox VE de forma interactiva, modular y reproducible.

## Estructura del proyecto

```text
scripts/
├── menu.sh               # Lanzador dinámico con detección automática de servicios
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
