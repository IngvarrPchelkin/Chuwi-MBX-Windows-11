<#
.SYNOPSIS
  Планшетный режим и клавиатура: сбор сведений и (по желанию) отключение акселерометров. Часть функций НЕ ПРОВЕРЕНА на ноутбуке.

.DESCRIPTION
  Windows на этом ноутбуке сама определяет, что он сложен в планшет, включает планшетный режим и отключает
  клавиатуру и тачпад. Нужно выяснить, как именно: какие датчики и драйверы определяют положение крышки,
  и что именно отключает ввод (драйвер, служба Windows или прошивка). Эти сведения нужны и для Linux.

  Без параметров: список подходящих устройств, ничего не меняет.
    -Report         собрать полный отчёт в папку %LOCALAPPDATA%\MiniBook\tablet-report-ДАТА (только чтение):
                    система и тип корпуса, состояние планшетного режима, все связанные устройства со всеми
                    свойствами и драйверами, пакеты драйверов, службы, данные датчиков Windows, журнал событий,
                    поиск имён датчиков в таблицах ACPI.
    -AcpiTables     вместе с -Report сохранить таблицы ACPI (.aml) в папку отчёта. Это сведения о прошивке, не личные данные.
    -Watch          наблюдение в реальном времени: сложите и раскройте ноутбук, пока идёт запись. Фиксируются
                    состояние планшетного режима, показания датчиков, состояние клавиатуры и тачпада
                    в диспетчере устройств, число нажатий клавиш и движений указателя (сами клавиши не записываются).
    -Minutes        длительность наблюдения (по умолчанию 3)
    -Disable        отключить найденные акселерометры (нужно подтверждение)
    -Restore        включить обратно то, что отключил этот скрипт
    -Pattern        регулярное выражение цели для -Disable (по умолчанию MDA6655|MXC6655|MXC4005)

  Перед отправкой отчёта просмотрите файлы: имя пользователя и имя компьютера в тексте заменяются, но проверьте сами.
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$Disable, [switch]$Restore, [switch]$Report, [switch]$AcpiTables, [switch]$Watch,
      [int]$Minutes = 3, [string]$Pattern = 'MDA6655|MXC6655|MXC4005')
$ErrorActionPreference = 'Stop'
trap { Write-Host ("Ошибка: {0} (строка {1})" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber) -ForegroundColor Red; break }
Write-Host ("tablet-keyboard.ps1: PowerShell {0}, режим: {1}" -f $PSVersionTable.PSVersion, $(if ($Report) { 'отчёт' } elseif ($Watch) { 'наблюдение' } elseif ($Disable) { 'отключение' } elseif ($Restore) { 'возврат' } else { 'список' }))
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir | Out-Null }
$stateFile = Join-Path $dataDir 'minibook-tablet.json'
$broad = 'MDA6655|MXC|INT33D3|PNP0C60|INT33D5|accelerom|angle|hinge|slate|tablet|orientation|ELAN|I2C HID|keyboard|клавиатур|touchpad|сенсор|датчик|Intel.*(HID|GPIO|Serial IO|Sensor)|HID-compliant (touch|mouse|consumer)'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MbTabletNative {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int n);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplaySettingsW(string dev, int mode, byte[] dm);
    [DllImport("kernel32.dll")] public static extern uint EnumSystemFirmwareTables(uint sig, byte[] buf, uint size);
    [DllImport("kernel32.dll")] public static extern uint GetSystemFirmwareTable(uint sig, uint id, byte[] buf, uint size);
}
'@

function Get-Entities {
    # один запрос ко всем устройствам: быстро (поштучные Get-PnpDeviceProperty по сотням устройств занимали минуты)
    if (-not $script:ents) { $script:ents = @(Get-CimInstance Win32_PnPEntity) }
    $script:ents
}
function Find-Devices($rx) {
    foreach ($d in Get-Entities) {
        $hw = (@($d.HardwareID) -join ' ')
        if ("$($d.PNPDeviceID) $($d.Name) $hw" -match $rx) { [pscustomobject]@{ Status = $d.Status; Class = $d.PNPClass; Name = $d.Name; InstanceId = $d.PNPDeviceID; HardwareIds = $hw } }
    }
}

# ---------------------------------------------------------------- Restore
if ($Restore) {
    if (-not (Test-Path $stateFile)) { Write-Host 'Нечего возвращать: скрипт ничего не отключал.'; return }
    $ids = @(Get-Content $stateFile -Raw | ConvertFrom-Json)
    foreach ($id in $ids) {
        try { Enable-PnpDevice -InstanceId $id -Confirm:$false; Write-Host "Включено: $id" }
        catch { Write-Warning "Не удалось включить $id : $($_.Exception.Message)" }
    }
    Remove-Item $stateFile -ErrorAction SilentlyContinue
    Write-Host 'Готово. Если планшетный режим не вернулся, перезагрузите ноутбук.'
    return
}

# ---------------------------------------------------------------- Report / Watch helpers
$script:outDir = $null
$script:repFile = $null
function Start-Output {
    if ($script:outDir) { return }
    $script:outDir = Join-Path $dataDir ('tablet-report-' + (Get-Date).ToString('yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $script:outDir | Out-Null
    $script:repFile = Join-Path $script:outDir 'report.txt'
    Write-Host "Папка отчёта: $($script:outDir)"
}
function Mask([string]$s) {
    if ($env:USERNAME) { $s = $s -replace [regex]::Escape($env:USERNAME), '<user>' }
    if ($env:COMPUTERNAME) { $s = $s -replace [regex]::Escape($env:COMPUTERNAME), '<pc>' }
    $s
}
function Out-Rep([string]$text, [string]$file = 'report.txt') {
    $text = Mask $text
    Add-Content -Path (Join-Path $script:outDir $file) -Value $text -Encoding UTF8
    if ($file -eq 'report.txt') { Write-Host $text }
}
function Sec([string]$title) { Out-Rep ''; Out-Rep ('=' * 70); Out-Rep $title; Out-Rep ('=' * 70) }

function Get-PropLines($id) {
    foreach ($p in Get-PnpDeviceProperty -InstanceId $id -ErrorAction SilentlyContinue) {
        $v = $p.Data
        if ($v -is [byte[]]) { $v = (($v | Select-Object -First 64 | ForEach-Object { $_.ToString('X2') }) -join '') }
        elseif ($v -is [array]) { $v = ($v -join '; ') }
        '  {0} = {1}' -f $p.KeyName, $v
    }
}

function Wait-Async($op, [Type]$resultType) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $m = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $tk = $m.MakeGenericMethod($resultType).Invoke($null, @($op))
    [void]$tk.Wait(5000)
    $tk.Result
}

function Get-SlateState {
    # SM_CONVERTIBLESLATEMODE = 0x2003: 0 = планшет (slate), не 0 = ноутбук. SM_SYSTEMDOCKED = 0x2004.
    $r = [ordered]@{
        SM_CONVERTIBLESLATEMODE = [MbTabletNative]::GetSystemMetrics(0x2003)
        SM_SYSTEMDOCKED         = [MbTabletNative]::GetSystemMetrics(0x2004)
    }
    try { $r['PriorityControl.ConvertibleSlateMode'] = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -ErrorAction Stop).ConvertibleSlateMode } catch { $r['PriorityControl.ConvertibleSlateMode'] = 'нет' }
    foreach ($k in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ImmersiveShell', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\ImmersiveShell')) {
        foreach ($n in 'TabletMode', 'ConvertibleSlateMode', 'SignInMode', 'TabletPostureTaskbar') {
            try { $v = (Get-ItemProperty $k -Name $n -ErrorAction Stop).$n; $r["$($k.Substring(0,4)).ImmersiveShell.$n"] = $v } catch { }
        }
    }
    $r
}

function Get-DisplayState {
    # DEVMODEW: dmSize по смещению 68, dmDisplayOrientation 84, dmPelsWidth 172, dmPelsHeight 176, dmDisplayFrequency 184
    $dm = New-Object byte[] 220
    [BitConverter]::GetBytes([uint16]220).CopyTo($dm, 68)
    if (-not [MbTabletNative]::EnumDisplaySettingsW([NullString]::Value, -1, $dm)) { return 'нет данных' }
    $ori = [BitConverter]::ToUInt32($dm, 84)
    '{0}x{1}, {2} Гц, поворот {3} град' -f [BitConverter]::ToUInt32($dm, 172), [BitConverter]::ToUInt32($dm, 176), [BitConverter]::ToUInt32($dm, 184), ($ori * 90)
}

function Get-AccelSet {
    # все акселерометры, которые видит Windows (по Linux-проектам их два: крышка MDA6655 и основание mxc4005 по адресу 0x15)
    $list = @()
    try {
        [void][Windows.Devices.Enumeration.DeviceInformation,Windows.Devices.Enumeration,ContentType=WindowsRuntime]
        [void][Windows.Devices.Enumeration.DeviceInformationCollection,Windows.Devices.Enumeration,ContentType=WindowsRuntime]
        [void][Windows.Devices.Sensors.Accelerometer,Windows.Devices.Sensors,ContentType=WindowsRuntime]
        $sel = [Windows.Devices.Sensors.Accelerometer]::GetDeviceSelector([Windows.Devices.Sensors.AccelerometerReadingType]::Standard)
        $col = Wait-Async ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($sel)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
        foreach ($di in $col) {
            $s = Wait-Async ([Windows.Devices.Sensors.Accelerometer]::FromIdAsync($di.Id)) ([Windows.Devices.Sensors.Accelerometer])
            $list += [pscustomobject]@{ Name = $di.Name; Id = $di.Id; Sensor = $s }
        }
    } catch { $script:accelErr = $_.Exception.Message }
    $list
}

function Get-VecAngle($a, $b) {
    $dot = $a[0] * $b[0] + $a[1] * $b[1] + $a[2] * $b[2]
    $na = [math]::Sqrt($a[0] * $a[0] + $a[1] * $a[1] + $a[2] * $a[2])
    $nb = [math]::Sqrt($b[0] * $b[0] + $b[1] * $b[1] + $b[2] * $b[2])
    if ($na -eq 0 -or $nb -eq 0) { return $null }
    [math]::Acos([math]::Max(-1.0, [math]::Min(1.0, $dot / ($na * $nb)))) * 180 / [math]::PI
}

function Get-Dominant($v) {
    $ax = 'X', 'Y', 'Z'
    $i = 0
    for ($k = 1; $k -lt 3; $k++) { if ([math]::Abs($v[$k]) -gt [math]::Abs($v[$i])) { $i = $k } }
    '{0}{1}' -f $(if ($v[$i] -ge 0) { '+' } else { '-' }), $ax[$i]
}

function Get-SensorHandles {
    $h = @{}
    $h.Set = @(Get-AccelSet)
    try { [void][Windows.Devices.Sensors.Accelerometer,Windows.Devices.Sensors,ContentType=WindowsRuntime]; $h.Grav = [Windows.Devices.Sensors.Accelerometer]::GetDefault([Windows.Devices.Sensors.AccelerometerReadingType]::Gravity) } catch { }
    try { [void][Windows.Devices.Sensors.Accelerometer,Windows.Devices.Sensors,ContentType=WindowsRuntime]; $h.Acc = [Windows.Devices.Sensors.Accelerometer]::GetDefault() } catch { $h.AccErr = $_.Exception.Message }
    try { [void][Windows.Devices.Sensors.Inclinometer,Windows.Devices.Sensors,ContentType=WindowsRuntime]; $h.Inc = [Windows.Devices.Sensors.Inclinometer]::GetDefault() } catch { }
    try { [void][Windows.Devices.Sensors.SimpleOrientationSensor,Windows.Devices.Sensors,ContentType=WindowsRuntime]; $h.Simple = [Windows.Devices.Sensors.SimpleOrientationSensor]::GetDefault() } catch { }
    try { [void][Windows.Devices.Sensors.Gyrometer,Windows.Devices.Sensors,ContentType=WindowsRuntime]; $h.Gyro = [Windows.Devices.Sensors.Gyrometer]::GetDefault() } catch { }
    try {
        [void][Windows.Devices.Sensors.HingeAngleSensor,Windows.Devices.Sensors,ContentType=WindowsRuntime]
        $op = [Windows.Devices.Sensors.HingeAngleSensor]::GetDefaultAsync()
        $h.Hinge = Wait-Async $op ([Windows.Devices.Sensors.HingeAngleSensor])
    } catch { $h.HingeErr = $_.Exception.Message }
    $h
}

function Read-Sensors($h) {
    $o = [ordered]@{}
    try { if ($h.Acc) { $a = $h.Acc.GetCurrentReading(); $o.Accel = ('{0:N3} {1:N3} {2:N3}' -f $a.AccelerationX, $a.AccelerationY, $a.AccelerationZ) } } catch { $o.Accel = 'ошибка' }
    try {
        $vecs = @()
        $n = 0
        foreach ($e in $h.Set) {
            $n++
            if ($e.Sensor) {
                $a = $e.Sensor.GetCurrentReading()
                $v = @([double]$a.AccelerationX, [double]$a.AccelerationY, [double]$a.AccelerationZ)
                $vecs += , $v
                $o["Acc$n"] = ('{0:N2} {1:N2} {2:N2} ({3})' -f $v[0], $v[1], $v[2], (Get-Dominant $v))
            }
        }
        if ($vecs.Count -ge 2) {
            $ang = Get-VecAngle $vecs[0] $vecs[1]
            if ($null -ne $ang) {
                $o.AngleBetweenG = ('{0:N0}' -f $ang)
                $o.Formula = $(if ($ang -lt 45) { 'планшет' } elseif ($ang -gt 65) { 'ноутбук' } else { 'между' })
            }
        }
        if ($h.Grav) { $g = $h.Grav.GetCurrentReading(); $o.Gravity = ('{0:N2} {1:N2} {2:N2}' -f $g.AccelerationX, $g.AccelerationY, $g.AccelerationZ) }
    } catch { $o.AccSet = 'ошибка' }
    try { if ($h.Inc) { $i = $h.Inc.GetCurrentReading(); $o.Incl = ('pitch {0:N0} roll {1:N0} yaw {2:N0}' -f $i.PitchDegrees, $i.RollDegrees, $i.YawDegrees) } } catch { $o.Incl = 'ошибка' }
    try { if ($h.Simple) { $o.Orient = "$($h.Simple.GetCurrentOrientation())" } } catch { $o.Orient = 'ошибка' }
    try {
        if ($h.Hinge) {
            $op = $h.Hinge.GetCurrentReadingAsync()
            $rd = Wait-Async $op ([Windows.Devices.Sensors.HingeAngleReading])
            if ($rd) { $o.Hinge = ('{0:N1}' -f $rd.AngleInDegrees) }
        }
    } catch { $o.Hinge = 'ошибка' }
    $o
}

# ---------------------------------------------------------------- Report
function Invoke-Report {
    Start-Output
    Out-Rep "Отчёт tablet-keyboard.ps1 от $((Get-Date).ToString('s'))"
    Out-Rep 'Только чтение: ничего в системе не менялось.'

    Sec '1. Система'
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $enc = Get-CimInstance Win32_SystemEnclosure
    Out-Rep ("Windows: {0}, сборка {1}" -f $os.Caption, $os.BuildNumber)
    Out-Rep ("Модель: {0} {1}" -f $cs.Manufacturer, $cs.Model)
    Out-Rep ("BIOS: {0} ({1})" -f $bios.SMBIOSBIOSVersion, $bios.ReleaseDate)
    Out-Rep ("Тип корпуса (SMBIOS ChassisTypes): {0}  (31 = convertible, 32 = detachable, 10 = notebook)" -f ($enc.ChassisTypes -join ', '))
    Out-Rep ("PCSystemType: {0}, PCSystemTypeEx: {1}  (2 = мобильный; 8 = слейт, 9 = трансформер)" -f $cs.PCSystemType, $cs.PCSystemTypeEx)

    Sec '2. Состояние планшетного режима сейчас'
    (Get-SlateState).GetEnumerator() | ForEach-Object { Out-Rep ('  {0} = {1}' -f $_.Key, $_.Value) }
    Out-Rep '  (SM_CONVERTIBLESLATEMODE: 0 = планшет, не 0 = ноутбук)'

    Sec '3. Устройства, связанные с датчиками, планшетным режимом, клавиатурой и тачпадом'
    Write-Host 'Чтение списка устройств...'
    $all = @(Find-Devices $broad)
    $sensors = @(Find-Devices '.*' | Where-Object { $_.Class -in 'Sensor', 'HIDClass', 'Keyboard', 'Mouse' })
    $devs = @($all + $sensors | Group-Object InstanceId | ForEach-Object { $_.Group[0] })
    Write-Host ("Найдено устройств: {0}. Чтение драйверов (может занять до минуты)..." -f $devs.Count)
    $drivers = @{}
    foreach ($dr in Get-CimInstance Win32_PnPSignedDriver) { if ($dr.DeviceID) { $drivers[$dr.DeviceID] = $dr } }
    $nDev = 0
    $json = @()
    foreach ($d in $devs) {
        $nDev++
        if ($nDev % 10 -eq 0) { Write-Host ("Свойства устройств: {0} из {1}" -f $nDev, $devs.Count) }
        Out-Rep ''
        Out-Rep ("[{0}] {1}" -f $d.Class, $d.Name)
        Out-Rep ("  Состояние: {0}" -f $d.Status)
        Out-Rep ("  InstanceId: {0}" -f $d.InstanceId)
        Out-Rep ("  HardwareIds: {0}" -f $d.HardwareIds)
        $dr = $drivers[$d.InstanceId]
        if ($dr) { Out-Rep ("  Драйвер: {0}, inf {1}, версия {2}, дата {3}, поставщик {4}" -f $dr.DriverName, $dr.InfName, $dr.DriverVersion, $dr.DriverDate, $dr.DriverProviderName) }
        else { Out-Rep '  Драйвер: сведений нет' }
        Out-Rep '  Все свойства:'
        foreach ($l in Get-PropLines $d.InstanceId) { Out-Rep $l 'device-properties.txt' }
        Out-Rep ('--- ' + $d.InstanceId) 'device-properties.txt'
        $json += $d
    }
    Out-Rep ''
    Out-Rep 'Полные списки свойств каждого устройства: device-properties.txt'
    $json | ConvertTo-Json -Depth 3 | ForEach-Object { Mask $_ } | Set-Content (Join-Path $script:outDir 'devices.json') -Encoding UTF8

    Sec '4. Клавиатуры и указывающие устройства (как видит Windows)'
    foreach ($k in Get-CimInstance Win32_Keyboard) { Out-Rep ("Клавиатура: {0} | {1} | {2}" -f $k.Name, $k.Status, $k.PNPDeviceID) }
    foreach ($m in Get-CimInstance Win32_PointingDevice) { Out-Rep ("Указатель: {0} | {1} | {2}" -f $m.Name, $m.Status, $m.PNPDeviceID) }

    Sec '5. Пакеты драйверов в хранилище (pnputil), подходящие по имени'
    try {
        $oldEnc = [Console]::OutputEncoding
        try { [Console]::OutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) } catch { }
        $txt = (& pnputil.exe /enum-drivers) -join "`n"
        [Console]::OutputEncoding = $oldEnc
        $blocks = $txt -split "(?:\r?\n){2,}" | Where-Object { $_ -match 'mxc|mda|accel|sensor|angle|hinge|tablet|slate|chuwi|serialio|gpio|ishtp|hid' }
        foreach ($b in $blocks) { Out-Rep $b.Trim(); Out-Rep '' }
    } catch { Out-Rep "pnputil: $($_.Exception.Message)" }
    Out-Rep 'Файлы драйверов (только имена и версии, не копируются):'
    $store = Join-Path $env:windir 'System32\DriverStore\FileRepository'
    foreach ($dir in Get-ChildItem $store -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'mxc|mda|accel|angle|hinge|tablet|slate|sensor' }) {
        Out-Rep ("  {0}" -f $dir.Name)
        foreach ($f in Get-ChildItem $dir.FullName -File -ErrorAction SilentlyContinue) {
            $ver = ''
            try { $ver = $f.VersionInfo.FileVersion } catch { }
            Out-Rep ("    {0}  {1} байт  версия {2}" -f $f.Name, $f.Length, $ver)
        }
    }
    foreach ($f in Get-ChildItem (Join-Path $env:windir 'System32\drivers'), (Join-Path $env:windir 'System32') -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(mxc|mda|.*angle|.*hinge|.*slate)' }) {
        Out-Rep ("  {0}  {1} байт" -f $f.FullName, $f.Length)
    }

    Sec '6. Службы Windows, связанные с датчиками и планшетным режимом'
    foreach ($s in Get-CimInstance Win32_Service | Where-Object { $_.Name -match 'Sens|Sensor|Tablet|HID|Motion|Angle|Intel|Chuwi|GPIO' -or $_.DisplayName -match 'сенсор|датчик|sensor|tablet|планшет' }) {
        Out-Rep ("  {0} | {1} | {2} | запуск {3} | {4}" -f $s.Name, $s.DisplayName, $s.State, $s.StartMode, $s.PathName)
    }

    Sec '7. Датчики через API Windows (WinRT), текущие показания'
    $h = Get-SensorHandles
    Out-Rep ("  Акселерометров найдено через API Windows: {0}" -f @($h.Set).Count)
    $nn = 0
    foreach ($e in $h.Set) { $nn++; Out-Rep ("    Acc{0}: {1} | {2}" -f $nn, $e.Name, $e.Id) }
    if ($script:accelErr) { Out-Rep ("  Ошибка перечисления: {0}" -f $script:accelErr) }
    Out-Rep ("  Дисплей сейчас: {0}" -f (Get-DisplayState))
    Out-Rep '  Справка из Linux-проектов: два датчика, крышка MDA6655 (mxc6655) и основание mxc4005 по адресу 0x15 на шине 0000:00:15.0;'
    Out-Rep '  матрица установки N150 тождественная, N100 0,-1,0;1,0,0;0,0,1; планшет, если угол между векторами силы тяжести меньше 45 град, ноутбук после 65 град (Formula ниже: та же формула, гипотеза).'
    Out-Rep '  Панель физически портретная 1200x1920: в Linux альбомный вид = transform 3 (270 град), loader: panel_orientation=right_side_up.'
    Out-Rep ("  Accelerometer по умолчанию: {0}" -f $(if ($h.Acc) { 'есть' } else { 'нет ' + $h.AccErr }))
    Out-Rep ("  Inclinometer: {0}" -f $(if ($h.Inc) { 'есть' } else { 'нет' }))
    Out-Rep ("  SimpleOrientationSensor: {0}" -f $(if ($h.Simple) { 'есть' } else { 'нет' }))
    Out-Rep ("  Gyrometer: {0}" -f $(if ($h.Gyro) { 'есть' } else { 'нет' }))
    Out-Rep ("  HingeAngleSensor (угол шарнира): {0}" -f $(if ($h.Hinge) { 'есть' } else { 'нет ' + $h.HingeErr }))
    (Read-Sensors $h).GetEnumerator() | ForEach-Object { Out-Rep ('  {0}: {1}' -f $_.Key, $_.Value) }
    if ($h.Acc) { Out-Rep ("  Accelerometer.MinimumReportInterval = {0} мс" -f $h.Acc.MinimumReportInterval) }

    Sec '8. Журнал событий за двое суток, строки про датчики и планшетный режим'
    foreach ($log in 'System', 'Microsoft-Windows-Kernel-PnP/Configuration') {
        try {
            $ev = Get-WinEvent -FilterHashtable @{ LogName = $log; StartTime = (Get-Date).AddDays(-2) } -MaxEvents 5000 -ErrorAction Stop |
                Where-Object { $_.Message -match 'MDA6655|MXC|INT33D3|PNP0C60|slate|tablet|convertible|планшет|ELAN|I2C HID' } | Select-Object -First 60
            Out-Rep ("Журнал {0}: найдено {1}" -f $log, @($ev).Count)
            foreach ($e in $ev) {
                $full = (($e.Message -split "`r?`n") -join ' ')
                if ($full.Length -gt 400) { $full = $full.Substring(0, 400) }
                $fl = (($e.Properties | Select-Object -First 8 | ForEach-Object { "$($_.Value)" }) -join ';')
                Out-Rep ("  {0} id {1} {2}: {3} [{4}]" -f $e.TimeCreated.ToString('s'), $e.Id, $e.ProviderName, $full, $fl)
            }
        } catch { Out-Rep ("Журнал {0}: {1}" -f $log, $_.Exception.Message) }
    }

    Sec '9. Таблицы ACPI: где встречаются имена датчиков и переключателя'
    try {
        # Windows хранит копии таблиц ACPI в реестре (HKLM\HARDWARE\ACPI), включая DSDT и все SSDT; вызов API отдаёт только по одной таблице
        $tokens = 'MDA6655', 'MXC6655', 'MXC4005', 'INT33D3', 'INT33D5', 'INTC1070', 'INTC816', 'PNP0C60', 'MSFT0001', 'XXXX0000', 'GDIX1002'
        $lat = [Text.Encoding]::GetEncoding(28591)
        $idx = 0
        $acpiDir = Join-Path $script:outDir 'acpi'
        foreach ($k in Get-ChildItem 'HKLM:\HARDWARE\ACPI' -Recurse -ErrorAction SilentlyContinue) {
            $data = $null
            try { $data = (Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction Stop).'00000000' } catch { }
            if ($data -isnot [byte[]] -or $data.Length -lt 36) { continue }
            $sigName = [Text.Encoding]::ASCII.GetString($data, 0, 4)
            $hit = @($tokens | Where-Object { $lat.GetString($data).IndexOf($_) -ge 0 })
            Out-Rep ("  {0}  {1} байт  {2}  ({3})" -f $sigName, $data.Length, $(if ($hit.Count) { 'найдено: ' + ($hit -join ', ') } else { '-' }), $k.Name.Replace('HKEY_LOCAL_MACHINE\HARDWARE\ACPI\', ''))
            if ($AcpiTables) {
                $idx++
                if (-not (Test-Path $acpiDir)) { New-Item -ItemType Directory -Path $acpiDir | Out-Null }
                [IO.File]::WriteAllBytes((Join-Path $acpiDir ('{0:D2}-{1}.aml' -f $idx, ($sigName -replace '[^A-Za-z0-9]', '_'))), $data)
            }
        }
        if ($idx -eq 0 -and $AcpiTables) { Out-Rep 'В реестре таблицы не найдены; используйте acpidump или RW-Everything.' }
        elseif ($AcpiTables) { Out-Rep 'Таблицы сохранены в папку acpi (для разбора на Linux: iasl -d).' }
        else { Out-Rep 'Чтобы сохранить сами таблицы, добавьте -AcpiTables.' }
    } catch { Out-Rep "ACPI: $($_.Exception.Message)" }

    Out-Rep ''
    Out-Rep 'Готово. Проверьте файлы в папке отчёта и пришлите папку архивом.'
}

# ---------------------------------------------------------------- Watch
function Invoke-Watch {
    Start-Output
    $log = 'watch.log'
    Out-Rep "Наблюдение $Minutes мин. Сложите ноутбук в планшет, потом раскройте. Нажимайте клавиши и водите по тачпаду (клавиши не записываются, считается только число)." $log
    Write-Host "Наблюдение $Minutes мин. Сложите ноутбук в планшет, потом раскройте. Нажимайте клавиши и водите по тачпаду (клавиши не записываются, только число)."
    $h = Get-SensorHandles
    $watched = @(Find-Devices '.*' | Where-Object { $_.Class -in 'Keyboard', 'Mouse', 'Sensor' -or ($_.Class -eq 'HIDClass' -and $_.Name -match 'I2C|keyboard|клавиатур|touch|сенсор|мыш|mouse|pad|ELAN') -or "$($_.InstanceId) $($_.Name)" -match 'MDA6655|MXC|INT33D3|PNP0C60' })
    $prevDev = @{}
    $cycle = 0
    $stat = 'все OK'
    Out-Rep ("Отслеживаются устройства: {0}" -f $watched.Count) $log
    foreach ($w in $watched) { Out-Rep ("  {0} | {1}" -f $w.Name, $w.InstanceId) $log }
    $prevDown = New-Object bool[] 256
    $prevPt = New-Object MbTabletNative+POINT
    [void][MbTabletNative]::GetCursorPos([ref]$prevPt)
    $prevKey = ''
    $lastBeat = Get-Date
    $end = (Get-Date).AddMinutes($Minutes)
    $startTime = Get-Date
    while ((Get-Date) -lt $end) {
        $keys = 0; $btn = 0; $moved = 0
        for ($t = 0; $t -lt 10; $t++) {
            for ($vk = 1; $vk -lt 255; $vk++) {
                if ($vk -in 1, 2, 4, 5, 6) {
                    $dn = ([MbTabletNative]::GetAsyncKeyState($vk) -band 0x8000) -ne 0
                    if ($dn -and -not $prevDown[$vk]) { $btn++ }
                    $prevDown[$vk] = $dn
                } else {
                    $dn = ([MbTabletNative]::GetAsyncKeyState($vk) -band 0x8000) -ne 0
                    if ($dn -and -not $prevDown[$vk]) { $keys++ }
                    $prevDown[$vk] = $dn
                }
            }
            $pt = New-Object MbTabletNative+POINT
            [void][MbTabletNative]::GetCursorPos([ref]$pt)
            if ($pt.X -ne $prevPt.X -or $pt.Y -ne $prevPt.Y) { $moved++ }
            $prevPt = $pt
            Start-Sleep -Milliseconds 100
        }
        $slate = Get-SlateState
        $sens = Read-Sensors $h
        $disp = Get-DisplayState
        $cycle++
        if ($cycle % 3 -eq 1) {
            $bad = @()
            foreach ($w in $watched) {
                try { $cur = Get-PnpDevice -InstanceId $w.InstanceId -ErrorAction Stop; $now = ('{0}/{1}' -f $cur.Status, $cur.Problem) } catch { $now = 'нет' }
                if ($prevDev.ContainsKey($w.InstanceId) -and $prevDev[$w.InstanceId] -ne $now) { Out-Rep ('   ИЗМЕНЕНИЕ устройства {0} ({1}): {2} -> {3}' -f $w.Name, $w.Class, $prevDev[$w.InstanceId], $now) $log }
                $prevDev[$w.InstanceId] = $now
                if ($now -ne 'OK/CM_PROB_NONE') { $bad += ('{0}:{1}' -f $w.Name, $now) }
            }
            $stat = $(if ($bad.Count) { $bad -join ' ' } else { 'все OK' })
        }
        $key = ('{0}|{1}|{2}|{3}|{4}|{5}' -f ($slate.Values -join ','), $sens.Orient, $stat, $sens.Hinge, $sens.Formula, $disp)
        $active = ($keys + $btn + $moved) -gt 0
        $beat = ((Get-Date) - $lastBeat).TotalSeconds -ge 10
        if ($key -ne $prevKey -or $active -or $beat) {
            $mark = if ($key -ne $prevKey -and $prevKey -ne '') { 'ИЗМЕНЕНИЕ' } else { '         ' }
            $line = '{0} {1} slate={2} reg={3} {4} | дисплей {9} | клавиш {5}, кнопок {6}, движений {7} | {8}' -f (Get-Date).ToString('HH:mm:ss'), $mark, $slate['SM_CONVERTIBLESLATEMODE'], $slate['PriorityControl.ConvertibleSlateMode'], (($sens.GetEnumerator() | ForEach-Object { '{0}={1}' -f $_.Key, $_.Value }) -join '; '), $keys, $btn, $moved, $stat, $disp
            Out-Rep $line $log
            Write-Host (Mask $line)
            if ($key -ne $prevKey) { $full = ($slate.GetEnumerator() | ForEach-Object { '{0}={1}' -f $_.Key, $_.Value }) -join '; '; Out-Rep ('   полное состояние: ' + $full) $log }
            $prevKey = $key
            $lastBeat = Get-Date
        }
    }
    Out-Rep '--- События журнала за время наблюдения ---' $log
    try {
        Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $startTime } -ErrorAction Stop |
            Where-Object { $_.ProviderName -match 'Kernel-PnP|Kernel-Power|HID|Sensor|ACPI|Tablet' -or $_.Message -match 'MDA6655|MXC|INT33D3|slate|tablet|планшет' } |
            ForEach-Object {
                $pr = (($_.Properties | Select-Object -First 8 | ForEach-Object { "$($_.Value)" }) -join ';')
                Out-Rep ("  {0} id {1} {2}: {3} [{4}]" -f $_.TimeCreated.ToString('s'), $_.Id, $_.ProviderName, (($_.Message -split "`r?`n")[0]), $pr) $log
            }
    } catch { Out-Rep "  событий нет или журнал недоступен: $($_.Exception.Message)" $log }
    Write-Host "Запись: $(Join-Path $script:outDir $log)"
}

# ---------------------------------------------------------------- Main
if ($Report -or $Watch) {
    if ($Report) { Invoke-Report }
    if ($Watch) { Invoke-Watch }
    return
}

if (-not $Disable) {
    Write-Host 'Устройства, связанные с акселерометрами и планшетным режимом (ничего не меняется):'
    $found = @(Find-Devices 'MDA6655|MXC|INT33D3|PNP0C60|accelerom|angle|hinge|slate|tablet')
    if ($found.Count -eq 0) {
        Write-Host 'По шаблону ничего не найдено. Ниже все датчики и устройства ACPI с похожими именами; пришлите этот вывод или папку отчёта (-Report).'
        $sens = @(Get-PnpDevice -Class Sensor -ErrorAction SilentlyContinue)
        Write-Host ("Класс Sensor: {0} устройств" -f $sens.Count)
        foreach ($s in $sens) { Write-Host ("  {0} | {1} | {2}" -f $s.Status, $s.FriendlyName, $s.InstanceId) }
        $acpi = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match '^ACPI\\(MDA|MXC|INT33|PNP0C)' })
        Write-Host ("ACPI с похожими именами: {0} устройств" -f $acpi.Count)
        foreach ($s in $acpi) { Write-Host ("  {0} | {1} | {2}" -f $s.Status, $s.FriendlyName, $s.InstanceId) }
    } else { $found | Format-List -Property Status, Class, Name, InstanceId, HardwareIds | Out-String -Stream | ForEach-Object { Write-Host $_ } }
    Write-Host 'Полный сбор сведений: tablet-keyboard.ps1 -Report [-AcpiTables]; наблюдение при складывании: -Watch.'
    Write-Host 'Отключить акселерометры: -Disable (вернуть: -Restore).'
    return
}

$targets = @(Find-Devices $Pattern | Where-Object { $_.Status -eq 'OK' })
if ($targets.Count -eq 0) {
    Write-Warning "Рабочих устройств по шаблону ${Pattern} не найдено. Запустите без параметров и сверьте список."
    return
}
Write-Host 'Будут отключены:'
$targets | Format-List -Property Class, Name, InstanceId
Write-Warning 'Пропадёт автоповорот и планшетный режим Windows. Не проверено, что клавиатура после этого останется включённой.'
if ((Read-Host 'Продолжить? Введите Y') -notmatch '^[YyДд]') { Write-Host 'Отменено.'; return }
$done = @()
foreach ($t in $targets) {
    try { Disable-PnpDevice -InstanceId $t.InstanceId -Confirm:$false; $done += $t.InstanceId; Write-Host "Отключено: $($t.InstanceId)" }
    catch { Write-Warning "Не удалось отключить $($t.InstanceId) : $($_.Exception.Message)" }
}
if ($done.Count -gt 0) {
    ConvertTo-Json -InputObject $done | Set-Content $stateFile -Encoding UTF8
    Write-Host 'Сложите ноутбук и проверьте клавиатуру. Если не помогло: tablet-keyboard.ps1 -Restore.'
}
