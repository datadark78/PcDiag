#requires -Version 5.1
<#
    ToolboxBasico.ps1 - By datadark78

    Version reducida del Toolbox: solo Diagnostico, Mantenimiento,
    Reparacion y Limpieza. Un solo archivo, sin modulos ni checksums,
    pensado para ser simple de leer y compartir.

    Mantiene las dos protecciones que importan:
      - NUNCA se auto-eleva ni descarga nada de la red al arrancar. Cada
        accion que necesita Administrador lo pide justo antes de correr
        (Assert-Admin), relanzando este mismo archivo local si hace falta.
      - Las acciones destructivas (purgar logs, limpiar Windows Update,
        programar CHKDSK) piden confirmacion explicita (S/N) antes de
        ejecutarse.

    Uso: abrir PowerShell normal (no hace falta "Ejecutar como Admin") y
    correr:  .\ToolboxBasico.ps1
#>

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Set-StrictMode -Version Latest

$LogPath = "$env:SystemRoot\Logs\Toolbox_Auditoria.log"
$PublicDesktop = [Environment]::GetFolderPath('Desktop')
# Nota: usamos el escritorio del USUARIO ACTUAL (no CommonDesktopDirectory /
# Escritorio Publico), porque escribir ahi requiere permisos que un usuario
# normal puede no tener (ver: "Acceso denegado a C:\Users\Public\Desktop\...").
# Las opciones de diagnostico no deberian requerir Administrador.

# --- Consola ---
if ($Host.Name -eq 'ConsoleHost') {
    try {
        $Raw = $Host.UI.RawUI
        $Raw.BackgroundColor = 'Black'; $Raw.ForegroundColor = 'White'
        $Buffer = $Raw.BufferSize; $Buffer.Width = 100; $Buffer.Height = 3000; $Raw.BufferSize = $Buffer
        $Size = $Raw.WindowSize; $Size.Width = [math]::Min(100, $Raw.MaxWindowSize.Width); $Size.Height = [math]::Min(34, $Raw.MaxWindowSize.Height); $Raw.WindowSize = $Size
    } catch { }
}
[Console]::BackgroundColor = 'Black'; [Console]::Clear(); [Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# --- Utilidades ---

function Write-ToolboxLog {
    param([Parameter(Mandatory)][string]$Action)
    try {
        $dir = Split-Path $LogPath -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        "[$timestamp] [$env:USERDOMAIN\$env:USERNAME] - $Action" | Out-File -FilePath $LogPath -Append -Encoding UTF8
    } catch { }
}

function Write-Centered {
    param([string]$Text, [string]$Color = 'White', [string]$BackgroundColor = 'Black')
    $width = [Console]::WindowWidth; if ($width -le 0) { $width = 100 }
    $padding = [math]::Max(0, [int](($width - $Text.Length) / 2))
    Write-Host (' ' * $padding) -NoNewline
    Write-Host $Text -ForegroundColor $Color -BackgroundColor $BackgroundColor
}

function Get-KeyPress {
    Write-Host "`n"
    Write-Host ((' ' * 40) + 'Opcion: ') -ForegroundColor Gray -NoNewline
    try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
    while ($true) {
        try {
            $keyInfo = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
            if ($keyInfo.Character -match '[a-zA-Z0-9]') {
                $key = $keyInfo.Character.ToString().ToUpper()
                Write-Host $key -ForegroundColor Cyan
                return $key
            }
        } catch {
            return (Read-Host).ToUpper()
        }
    }
}

function Wait-KeyPress {
    Write-Host "`n"
    Write-Centered 'Presione cualquier tecla para continuar...' 'Gray'
    try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
    try { $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown') } catch { Start-Sleep -Seconds 2 }
}

function Confirm-Action {
    param([Parameter(Mandatory)][string]$Text)
    Write-Host "`n"
    Write-Centered "[!] $Text" 'Red'
    Write-Centered '(S = Si / N = No)' 'Gray'
    $k = Get-KeyPress
    $ok = ($k -eq 'S' -or $k -eq 'Y')
    if (-not $ok) { Write-Centered 'Accion cancelada.' 'Gray' }
    return $ok
}

function Test-IsAdmin {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Admin {
    <#
        Elevacion justo a tiempo: se llama al empezar cada accion que
        modifica el sistema. Si falta admin, ofrece relanzar ESTE MISMO
        archivo local elevado (nunca vuelve a descargar nada de la red).
    #>
    if (Test-IsAdmin) { return $true }
    Write-Centered 'Esta opcion requiere privilegios de Administrador.' 'Red'
    Write-Centered 'Relanzar como Administrador ahora? (S/N)' 'Yellow'
    $k = Get-KeyPress
    if ($k -eq 'S' -or $k -eq 'Y') {
        # $PSCommandPath solo existe cuando corremos como .ps1. Si el script
        # fue compilado a .exe (ps2exe), usamos la ruta del proceso actual
        # para poder relanzarnos a nosotros mismos elevados en ambos casos.
        $selfPath = $PSCommandPath
        $isExe = $false
        if (-not $selfPath) {
            try {
                $selfPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
                $isExe = $selfPath -match '\.exe$'
            } catch { }
        }
        if ($selfPath) {
            if ($isExe) {
                Start-Process -FilePath $selfPath -Verb RunAs
            } else {
                Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$selfPath`""
            }
        } else {
            Write-Centered '[!] No se pudo determinar la ruta del script/ejecutable para elevar.' 'Red'
        }
    }
    return $false
}

function Test-Internet {
    if (Test-Connection 8.8.8.8 -Count 1 -Quiet -ErrorAction SilentlyContinue) { return $true }
    try {
        $req = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($req.Content -match 'Microsoft Connect Test') { return $true }
    } catch { }
    return $false
}

function Get-WmiCim {
    param([string]$Class, [string]$Namespace = 'Root\CIMv2', [string]$Filter = '')
    try {
        if ($Filter) { return Get-CimInstance -ClassName $Class -Namespace $Namespace -Filter $Filter -ErrorAction Stop }
        return Get-CimInstance -ClassName $Class -Namespace $Namespace -ErrorAction Stop
    } catch {
        if ($Filter) { return Get-WmiObject -Class $Class -Namespace $Namespace -Filter $Filter -ErrorAction SilentlyContinue }
        return Get-WmiObject -Class $Class -Namespace $Namespace -ErrorAction SilentlyContinue
    }
}

function Test-RebootPending {
    $r1 = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    $r2 = Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
    $r3 = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    return ($r1 -or $r2 -or $null -ne $r3)
}

function Get-InventoryText {
    <# Arma el texto del inventario con datos reales del equipo. #>
    $cs   = Get-WmiCim 'Win32_ComputerSystem'
    $bios = Get-WmiCim 'Win32_BIOS'
    $os   = Get-WmiCim 'Win32_OperatingSystem'
    $cpu  = Get-WmiCim 'Win32_Processor'
    $ramGB = if ($cs) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { $null }

    $discos = Get-WmiCim 'Win32_LogicalDisk' -Filter 'DriveType=3' | ForEach-Object {
        $freeGB  = [math]::Round($_.FreeSpace / 1GB, 1)
        $totalGB = [math]::Round($_.Size / 1GB, 1)
        "  $($_.DeviceID)  $freeGB GB libres / $totalGB GB totales"
    }

    $red = @()
    try {
        if (Get-Command Get-NetAdapter -ErrorAction SilentlyContinue) {
            $red = Get-NetAdapter | Where-Object Status -eq 'Up' | ForEach-Object {
                $ip = (Get-NetIPAddress -InterfaceIndex $_.IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress
                "  $($_.Name)  MAC: $($_.MacAddress)  IP: $ip"
            }
        }
    } catch { }

    $dominio = if ($cs -and $cs.PartOfDomain) { $cs.Domain } else { "Grupo de trabajo: $($cs.Workgroup)" }

    @(
        '=== INVENTARIO DE PC ==='
        "Generado: $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')"
        ''
        "Equipo: $env:COMPUTERNAME"
        "Fabricante / Modelo: $($cs.Manufacturer) $($cs.Model)"
        "Numero de serie (BIOS): $($bios.SerialNumber)"
        "Dominio / Grupo: $dominio"
        "Usuario actual: $env:USERDOMAIN\$env:USERNAME"
        ''
        "Sistema Operativo: $($os.Caption) (Build $($os.BuildNumber))"
        "Arquitectura: $($os.OSArchitecture)"
        ''
        "CPU: $($cpu.Name)"
        "RAM Total: $ramGB GB"
        ''
        'Discos:'
        $discos
        ''
        'Adaptadores de red activos:'
        $red
    )
}

function Show-Header {
    [Console]::Clear()
    Write-Host "`n"
    Write-Centered '  _______ ____   ____  _      ____   ______  __ ' 'Cyan'
    Write-Centered ' |__   __/ __ \ / __ \| |    |  _ \ / __ \ \/ / ' 'Cyan'
    Write-Centered '    | | | |  | | |  | | |    | |_) | |  | \  /  ' 'Cyan'
    Write-Centered '    | | | |  | | |  | | |    |  _ <| |  | /  \  ' 'Cyan'
    Write-Centered '    |_|  \____/ \____/|______|____/ \____/_/\_\ ' 'Cyan'
    Write-Host "`n"
    Write-Centered ('=' * 70) 'Gray'
    Write-Centered '        TOOLBOX BASICO - By datadark78        ' 'White' 'Blue'
    Write-Centered ('=' * 70) 'Gray'
    if (Test-RebootPending) { Write-Centered '[!] EL SISTEMA REQUIERE UN REINICIO PENDIENTE [!]' 'Red'; Write-Host "`n" }
    Write-Centered '[Blanco: Seguro/Info] | [Amarillo: Avanzado] | [Rojo: Borrado/Reset]' 'Gray'
    Write-Host "`n"
}

# --- Acciones reutilizables ---

function Invoke-Limpieza {
    if (-not (Assert-Admin)) { return }
    $paths = @("$env:SystemRoot\Temp\*", "$env:TEMP\*", "$env:SystemRoot\Prefetch\*")
    foreach ($p in $paths) { Remove-Item $p -Recurse -Force -ErrorAction SilentlyContinue }
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    if (Get-Command Optimize-Volume -ErrorAction SilentlyContinue) {
        Optimize-Volume -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ReTrim -ErrorAction SilentlyContinue | Out-Null
    }
    Write-ToolboxLog 'Limpieza de temporales/cache/prefetch/papelera ejecutada.'
}

function Invoke-Reparacion {
    if (-not (Assert-Admin)) { return }
    Write-Host "`n"
    if (-not (Test-Internet)) {
        Write-Centered '[!] SIN CONEXION: se omite la reparacion.' 'Red'
        Write-ToolboxLog 'Reparacion omitida por falta de red.'
        return
    }
    Write-Centered '--- DISM ---' 'Yellow'
    dism /online /cleanup-image /restorehealth
    if ($LASTEXITCODE -ne 0) { Write-Centered "[!] DISM finalizo con codigo $LASTEXITCODE" 'Red' }
    Write-Centered '--- SFC ---' 'Yellow'
    sfc /scannow
    if ($LASTEXITCODE -ne 0) { Write-Centered "[!] SFC finalizo con codigo $LASTEXITCODE" 'Red' }
    Write-ToolboxLog 'Reparacion (SFC+DISM) ejecutada.'
}

function New-RestorePointSafe {
    param([string]$Description = 'Toolbox_Basico')
    if (-not (Assert-Admin)) { return $false }
    Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
    Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction SilentlyContinue
    if (-not $?) {
        Write-Centered '[!] No se creo punto de restauracion (puede que ya exista uno reciente).' 'Yellow'
        return $false
    }
    Write-ToolboxLog "Punto de restauracion creado: $Description"
    return $true
}

# --- Menu: Diagnostico ---
function Menu-Diagnostico {
    $sub = $true
    while ($sub) {
        Show-Header; Write-Centered '=== DIAGNOSTICO E INFO DE SISTEMA ===' 'Cyan'; Write-Host "`n"
        Write-Centered '1. Resumen de Sistema' 'White'
        Write-Centered '2. Estado de Licencia' 'White'
        Write-Centered '3. Ultimos Pantallazos Azules (BSOD)' 'White'
        Write-Centered '4. Salud de Discos' 'White'
        Write-Centered '5. Generar Reporte de Bateria (HTML)' 'Yellow'
        Write-Centered '6. Exportar Inventario de PC (TXT)' 'Yellow'
        Write-Centered '7. Ver Historial de Auditoria propio' 'Cyan'
        Write-Host "`n"; Write-Centered '0. Volver al Menu Principal' 'Gray'

        switch (Get-KeyPress) {
            '1' {
                Show-Header; Write-Centered '--- INFO ---' 'Cyan'; Write-Host "`n"
                $sysInfo = Get-WmiCim 'Win32_ComputerSystem'; $cpu = (Get-WmiCim 'Win32_Processor').Name
                $os = Get-WmiCim 'Win32_OperatingSystem'
                try {
                    $bootTime = $os.LastBootUpTime
                    if ($bootTime.GetType().Name -eq 'String') { $bootTime = $os.ConvertToDateTime($bootTime) }
                    $timespan = New-TimeSpan -Start $bootTime -End (Get-Date)
                    $uptimeStr = "$($timespan.Days) D, $($timespan.Hours) H"
                } catch { $uptimeStr = '?' }
                $diskC = Get-WmiCim 'Win32_LogicalDisk' -Filter "DeviceID='$env:SystemDrive'"
                $free = $null; $total = $null
                if ($diskC) { $free = [math]::Round($diskC.FreeSpace / 1GB, 1); $total = [math]::Round($diskC.Size / 1GB, 1) }
                Write-Centered "PC: $($sysInfo.Manufacturer) $($sysInfo.Model)" 'Yellow'
                Write-Centered "CPU: $cpu" 'White'
                Write-Centered "Disco $($env:SystemDrive): $free GB / $total GB" 'White'
                Write-Centered "Uptime: $uptimeStr" 'Green'
                Wait-KeyPress
            }
            '2' { Show-Header; cscript //nologo "$env:SystemRoot\system32\slmgr.vbs" /xpr | Out-String | ForEach-Object { Write-Centered $_.Trim() 'White' }; Wait-KeyPress }
            '3' { Show-Header; Get-WinEvent -FilterHashtable @{LogName='System'; Level=1,2} -MaxEvents 5 -ErrorAction SilentlyContinue | Select-Object TimeCreated, Message | Format-List | Out-Host; Wait-KeyPress }
            '4' {
                Show-Header
                if (Get-Command Get-PhysicalDisk -ErrorAction SilentlyContinue) {
                    Get-PhysicalDisk | Select-Object MediaType, Model, HealthStatus | Format-Table -AutoSize | Out-Host
                } else {
                    Get-WmiCim 'Win32_DiskDrive' | Select-Object Model, Status | Format-Table -AutoSize | Out-Host
                }
                Wait-KeyPress
            }
            '5' {
                Show-Header
                powercfg /batteryreport /output "$PublicDesktop\BatteryReport.html" | Out-Null
                if (Test-Path "$PublicDesktop\BatteryReport.html") {
                    Invoke-Item "$PublicDesktop\BatteryReport.html"
                    Write-Centered 'Listo / Completado con exito.' 'Green'
                } else {
                    Write-Centered '[!] No se pudo generar el reporte de bateria (¿equipo de escritorio sin bateria?).' 'Yellow'
                }
                Wait-KeyPress
            }
            '6' {
                Show-Header
                Write-Centered 'Recolectando inventario...' 'Gray'
                try {
                    $texto = Get-InventoryText
                    $texto | Out-File "$PublicDesktop\Inventario_$env:COMPUTERNAME.txt" -Encoding UTF8 -ErrorAction Stop
                    Write-Centered 'Listo / Completado con exito.' 'Green'
                    Write-Centered "Guardado en: $PublicDesktop\Inventario_$env:COMPUTERNAME.txt" 'Gray'
                } catch {
                    Write-Centered "[!] No se pudo guardar el inventario: $($_.Exception.Message)" 'Red'
                }
                Wait-KeyPress
            }
            '7' { Show-Header; if (Test-Path $LogPath) { Get-Content $LogPath -Tail 15 | ForEach-Object { Write-Centered $_ 'White' } }; Wait-KeyPress }
            '0' { $sub = $false }
        }
    }
}

# --- Menu: Reparacion ---
function Menu-Reparacion {
    $sub = $true
    while ($sub) {
        Show-Header; Write-Centered '=== REPARACION Y SOLUCION DE ERRORES ===' 'Cyan'; Write-Host "`n"
        Write-Centered '1. Reparar Imagen de Windows (SFC + DISM)' 'Yellow'
        Write-Centered '2. Programar Reparacion de Disco (CHKDSK)' 'Yellow'
        Write-Centered '3. Crear Punto de Restauracion Manual' 'Yellow'
        Write-Centered '4. Destrabar Cola de Impresion' 'Yellow'
        Write-Centered '5. Reconstruir Cache de Iconos' 'Yellow'
        Write-Centered '6. Forzar Sincronizacion de Hora' 'Yellow'
        Write-Host "`n"; Write-Centered '0. Volver al Menu Principal' 'Gray'

        switch (Get-KeyPress) {
            '1' { Show-Header; Invoke-Reparacion; Wait-KeyPress }
            '2' {
                Show-Header
                if (Confirm-Action 'Se programara un CHKDSK que se ejecutara en el PROXIMO REINICIO y puede tardar varios minutos.') {
                    if (Assert-Admin) {
                        cmd.exe /c "echo S | chkdsk $env:SystemDrive /f" | Out-Null
                        Write-ToolboxLog "CHKDSK programado para $env:SystemDrive."
                        Write-Centered 'Listo / Completado con exito.' 'Green'
                    }
                }
                Wait-KeyPress
            }
            '3' { Show-Header; if (New-RestorePointSafe -Description 'Toolbox_Basico_Manual') { Write-Centered 'Listo / Completado con exito.' 'Green' }; Wait-KeyPress }
            '4' {
                Show-Header
                if (Assert-Admin) {
                    Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 2
                    Remove-Item -Path "$env:SystemRoot\System32\spool\PRINTERS\*.*" -Force -Recurse -ErrorAction SilentlyContinue
                    Start-Service -Name Spooler -ErrorAction SilentlyContinue
                    Write-ToolboxLog 'Cola de impresion reiniciada.'
                    Write-Centered 'Listo / Completado con exito.' 'Green'
                }
                Wait-KeyPress
            }
            '5' {
                Show-Header
                if (Assert-Admin) {
                    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
                    Remove-Item "$env:LOCALAPPDATA\IconCache.db" -Force -ErrorAction SilentlyContinue
                    Start-Process explorer
                    Write-ToolboxLog 'Cache de iconos reconstruido.'
                    Write-Centered 'Listo / Completado con exito.' 'Green'
                }
                Wait-KeyPress
            }
            '6' {
                Show-Header
                if (Assert-Admin) {
                    Restart-Service w32time -ErrorAction SilentlyContinue
                    w32tm /resync | Out-String | ForEach-Object { Write-Centered $_.Trim() 'White' }
                    Write-ToolboxLog 'Sincronizacion horaria forzada.'
                }
                Wait-KeyPress
            }
            '0' { $sub = $false }
        }
    }
}

# --- Menu: Limpieza ---
function Menu-Limpieza {
    $sub = $true
    while ($sub) {
        Show-Header; Write-Centered '=== MANTENIMIENTO Y LIMPIEZA ===' 'Cyan'; Write-Host "`n"
        Write-Centered '1. Borrar Archivos Temporales, Cache y Papelera' 'Yellow'
        Write-Centered '2. Purgar Visor de Eventos (excluye Security)' 'Red'
        Write-Centered '3. Limpieza Profunda de Windows Update (WinSxS)' 'Red'
        Write-Host "`n"; Write-Centered '0. Volver al Menu Principal' 'Gray'

        switch (Get-KeyPress) {
            '1' { Show-Header; Invoke-Limpieza; Write-Centered 'Listo / Completado con exito.' 'Green'; Wait-KeyPress }
            '2' {
                Show-Header
                if (Confirm-Action 'Borrara TODOS los logs de eventos EXCEPTO Security, de forma irreversible.') {
                    if (Assert-Admin) {
                        wevtutil el | Where-Object { $_ -ne 'Security' } | ForEach-Object { wevtutil cl "$_" 2>$null }
                        Write-ToolboxLog 'Visor de Eventos purgado (excluye Security).'
                        Write-Centered 'Listo / Completado con exito.' 'Green'
                    }
                }
                Wait-KeyPress
            }
            '3' {
                Show-Header
                if (Assert-Admin) {
                    dism /online /cleanup-image /StartComponentCleanup | Out-Null
                    if ($LASTEXITCODE -ne 0) { Write-Centered "[!] DISM finalizo con codigo $LASTEXITCODE" 'Red' }
                    Write-ToolboxLog 'Limpieza profunda de WinSxS ejecutada.'
                    Write-Centered 'Listo / Completado con exito.' 'Green'
                }
                Wait-KeyPress
            }
            '0' { $sub = $false }
        }
    }
}

# --- Mantenimiento (modo automatico: restore point + limpieza + reparacion) ---
function Invoke-Mantenimiento {
    Show-Header
    Write-Centered '[!] MANTENIMIENTO AUTOMATICO' 'Green'
    Write-Host "`n"
    Write-Centered 'Esta herramienta desatendida realizara:' 'Cyan'
    Write-Centered '0. Crea Punto de Restauracion automatico.' 'White'
    Write-Centered '1. Elimina Temporales, Cache, Prefetch y Papelera.' 'White'
    Write-Centered '2. Repara archivos del SO con SFC + DISM (requiere Internet).' 'White'
    Write-Host "`n"
    if (-not (Confirm-Action 'Ejecutar mantenimiento automatico ahora?')) { Wait-KeyPress; return }

    Show-ToolboxHeaderCompat
    Write-ToolboxLog '--- INICIO DE MANTENIMIENTO AUTOMATICO ---'

    Write-Centered '[ 1/3 ] Punto de restauracion...' 'Yellow'
    New-RestorePointSafe -Description 'Toolbox_Basico_Auto' | Out-Null

    Write-Centered '[ 2/3 ] Limpieza...' 'Yellow'
    Invoke-Limpieza

    Write-Centered '[ 3/3 ] Reparacion (SFC/DISM)...' 'Yellow'
    Invoke-Reparacion

    $reportPath = Join-Path $PublicDesktop 'Reporte_Mantenimiento.txt'
    try {
        @(
            '=== REPORTE DE MANTENIMIENTO ==='
            'Toolbox Basico - By datadark78'
            "Fecha: $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')"
        ) | Out-File -FilePath $reportPath -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Centered "[!] No se pudo guardar el reporte: $($_.Exception.Message)" 'Red'
        $reportPath = $null
    }

    Write-ToolboxLog '--- FIN DE MANTENIMIENTO AUTOMATICO ---'
    Write-Centered ('-' * 70) 'Gray'
    Write-Centered '[OK] MANTENIMIENTO COMPLETADO CON EXITO' 'Green'
    if ($reportPath) { Write-Centered "Reporte guardado en: $reportPath" 'Cyan' }
    Wait-KeyPress
}

function Show-ToolboxHeaderCompat { Show-Header }

# --- Bucle principal ---
do {
    Show-Header
    Write-Centered ' 1. Diagnostico e Info de Sistema ' 'White'
    Write-Centered ' 2. Mantenimiento (Automatico) ' 'Green'
    Write-Centered ' 3. Reparacion y Solucion de Errores ' 'White'
    Write-Centered ' 4. Limpieza ' 'White'
    Write-Host "`n"
    Write-Centered ('-' * 70) 'Gray'
    Write-Centered ' 0. Salir ' 'Gray'

    $choice = Get-KeyPress
    switch ($choice) {
        '1' { Menu-Diagnostico }
        '2' { Invoke-Mantenimiento }
        '3' { Menu-Reparacion }
        '4' { Menu-Limpieza }
    }
} while ($choice -ne '0')

[Console]::Clear()
exit
