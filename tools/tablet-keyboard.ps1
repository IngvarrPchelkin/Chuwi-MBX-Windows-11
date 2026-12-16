<#
.SYNOPSIS
  Складывание ноутбука без отключения клавиатуры и тачпада (Windows). НЕ ПРОВЕРЕНО на ноутбуке.

.DESCRIPTION
  По описаниям других проектов (bazmonk/minibook-dual-accelerometer) в Windows угол раскрытия считает
  драйвер двух акселерометров (mxc6655angle.dll), а при «планшетном» угле прошивка сама отключает
  клавиатуру и тачпад. Если драйвер не работает, прошивка не получает сигнала и клавиатура остаётся.
  Цена: пропадает автоповорот экрана и планшетный режим Windows.

  Без параметров: только список подходящих устройств, ничего не меняет. Пришлите вывод, если имена
  не совпали с ожидаемыми.
    -Disable   отключить найденные акселерометры (список показывается, нужно подтверждение)
    -Restore   включить обратно то, что отключил этот скрипт
    -Pattern   регулярное выражение для поиска цели при -Disable (по умолчанию MDA6655|MXC6655|MXC4005)

  Если после -Disable клавиатура всё равно отключается, верните всё через -Restore: значит, отключает
  не драйвер угла.
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$Disable, [switch]$Restore, [string]$Pattern = 'MDA6655|MXC6655|MXC4005')
$ErrorActionPreference = 'Stop'
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir | Out-Null }
$stateFile = Join-Path $dataDir 'minibook-tablet.json'

function Get-Hw($dev) {
    try { (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction Stop).Data -join ' ' } catch { '' }
}
function Find-Devices($rx) {
    foreach ($d in Get-PnpDevice) {
        $text = "$($d.InstanceId) $($d.FriendlyName)"
        $hw = ''
        if ($text -match $rx) { $hw = Get-Hw $d } elseif ($d.InstanceId -match '^(ACPI|HID|ROOT|SWD)') { $hw = Get-Hw $d; $text += " $hw" }
        if ("$text $hw" -match $rx) { [pscustomobject]@{ Status = $d.Status; Class = $d.Class; Name = $d.FriendlyName; InstanceId = $d.InstanceId; HardwareIds = $hw } }
    }
}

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

if (-not $Disable) {
    Write-Host 'Устройства, связанные с акселерометрами и планшетным режимом (ничего не меняется):'
    $all = @(Find-Devices 'MDA6655|MXC|INT33D3|PNP0C60|accelerom|angle|hinge|slate|tablet')
    if ($all.Count -eq 0) { Write-Host 'Ничего не найдено. Пришлите вывод Get-PnpDevice | Where-Object Class -eq Sensor.' }
    $all | Format-List -Property Status, Class, Name, InstanceId, HardwareIds
    Write-Host 'Чтобы сложить ноутбук без отключения клавиатуры: tablet-keyboard.ps1 -Disable (вернуть: -Restore).'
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
