# Toolbox Basico

Script de mantenimiento de Windows en PowerShell, en un solo archivo
(`ToolboxBasico.ps1`). Version reducida del Toolbox modular: solo cubre
Diagnostico, Mantenimiento, Reparacion y Limpieza — sin redes, gestor de
software ni optimizaciones.

## Que hace

Un menu de consola con 4 opciones:

**1. Diagnostico e Info de Sistema** — resumen de hardware y uptime,
estado de licencia, ultimos pantallazos azules (BSOD), salud de discos,
reporte de bateria (HTML), exportar inventario de PC (TXT), e historial
de auditoria propio del script.

**2. Mantenimiento (Automatico)** — corre en secuencia: punto de
restauracion, limpieza de temporales/cache/papelera, y reparacion con
SFC + DISM. Pide una sola confirmacion antes de arrancar y deja un
reporte en el Escritorio publico al terminar.

**3. Reparacion y Solucion de Errores** — SFC + DISM, programar CHKDSK,
crear punto de restauracion manual, destrabar cola de impresion,
reconstruir cache de iconos, forzar sincronizacion de hora.

**4. Limpieza** — borrar temporales/cache/papelera, purgar el Visor de
Eventos (excluye el log de Security), limpieza profunda de WinSxS.

## Seguridad

- **No se auto-eleva al arrancar.** Corre como usuario normal; cada
  accion que necesita permisos de Administrador los pide justo antes de
  ejecutarse (`Assert-Admin`), relanzando este mismo archivo local
  elevado. Nunca descarga ni ejecuta nada desde la red para elevarse.
- **Confirmacion explicita (S/N)** antes de purgar el Visor de Eventos y
  antes de programar un CHKDSK (ambas acciones son dificiles de revertir
  o fuerzan un reinicio).
- **El log de Security nunca se toca.** La purga del Visor de Eventos
  excluye ese log a proposito, para no borrar el rastro de auditoria de
  Windows como efecto secundario de "limpiar logs".
- Guarda su propio log de auditoria en
  `C:\Windows\Logs\Toolbox_Auditoria.log` (quien corrio que accion y
  cuando).

## Requisitos

- Windows con PowerShell 5.1 o superior.
- No requiere modulos externos ni conexion a internet, salvo para la
  opcion de Reparacion (SFC/DISM) y el paso de reparacion dentro de
  Mantenimiento Automatico, que se omiten con un aviso si no hay red.

## Como correrlo

Si lo bajaste como ZIP desde GitHub, primero desbloquealo (Windows lo
marca como "de internet"):

```powershell
Unblock-File .\ToolboxBasico.ps1
```

Si hace falta, habilita la ejecucion de scripts solo para esta sesion:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

Y correlo (no hace falta abrir PowerShell como Administrador, eso se
pide solo cuando entras a una opcion que lo necesita):

```powershell
.\ToolboxBasico.ps1
```

## Relacion con Toolbox Vik

Este script comparte el diseño de seguridad del proyecto
[Toolbox Vik](https://github.com/datadark78/toolbox-vik) (elevacion justo
a tiempo, sin ejecucion remota, confirmaciones antes de acciones
destructivas), pero en un solo archivo y sin la arquitectura modular —
pensado para ser mas facil de leer, copiar o adaptar rapido.
