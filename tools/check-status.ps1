# Проверка состояния CHUWI MiniBook X после настройки.
# Запуск (PowerShell 5.1 или 7, от имени администратора):
#   Set-ExecutionPolicy -Scope Process Bypass -Force
#   .\tools\check-status.ps1
# Скрипт только читает данные и ничего не меняет.

# Параметров нет. Откатывать нечего: настройки только читаются.
$ErrorActionPreference = 'SilentlyContinue'

function Write-Section($title) {
    Write-Host ''
    Write-Host "=== $title ===" -ForegroundColor Cyan
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host 'Запустите PowerShell от имени администратора.' -ForegroundColor Yellow
}

Write-Section 'Система'
$bios = Get-CimInstance Win32_BIOS
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
Write-Host ("Модель:      {0} {1}" -f $cs.Manufacturer, $cs.Model)
Write-Host ("BIOS:        {0} ({1})" -f $bios.SMBIOSBIOSVersion, $bios.ReleaseDate.ToString('dd.MM.yyyy'))
Write-Host ("Windows:     {0}, сборка {1}" -f $os.Caption, $os.BuildNumber)

Write-Section 'Время загрузки BIOS'
$post = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power').FwPOSTTime
if ($post) {
    Write-Host ("Последний запуск BIOS: {0:N1} с" -f ($post / 1000))
    if ($post -gt 60000) {
        Write-Host 'Похоже, при последнем запуске вы были в меню BIOS. Перезагрузитесь без входа в BIOS для честного замера.' -ForegroundColor Yellow
    }
}

Write-Section 'Режимы сна (powercfg /a)'
powercfg /a

Write-Section 'Гибернация после сна, минут (0 = выключено)'
$sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
$hib = '9d7815a6-7ee4-497e-8888-515a05f02364'
$q = powercfg /q SCHEME_CURRENT $sub $hib
$vals = @($q | Select-String '0x([0-9a-fA-F]{8})\s*$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
# Последние две строки вывода — текущие значения: от сети, затем от батареи
$ac = $null; $dc = $null
if ($vals.Count -ge 2) { $ac = $vals[-2]; $dc = $vals[-1] }
if ($ac) { Write-Host ("От сети:     {0}" -f ([Convert]::ToInt32($ac, 16) / 60)) }
if ($dc) { Write-Host ("От батареи:  {0}" -f ([Convert]::ToInt32($dc, 16) / 60)) }

Write-Section 'Память'
Get-CimInstance Win32_PhysicalMemory | ForEach-Object {
    Write-Host ("{0}: {1} ГБ, {2}, номинал {3} MT/s, работает {4} MT/s" -f $_.DeviceLocator, ($_.Capacity / 1GB), $_.Manufacturer, $_.Speed, $_.ConfiguredClockSpeed)
}

Write-Section 'Виртуализация и защита'
Write-Host ("Гипервизор запущен (Hyper-V): {0}" -f $cs.HypervisorPresent)
$dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard
if ($dg) {
    $vbs = @{0 = 'выключена'; 1 = 'включена, не работает'; 2 = 'работает'}[[int]$dg.VirtualizationBasedSecurityStatus]
    Write-Host ("Безопасность на основе виртуализации (VBS): {0}" -f $vbs)
    Write-Host ("Целостность памяти (HVCI) работает: {0}" -f ($dg.SecurityServicesRunning -contains 2))
}
$vdb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config').VulnerableDriverBlocklistEnable
Write-Host ("Список заблокированных уязвимых драйверов: {0}" -f $(if ($vdb -eq 0) { 'выключен' } else { 'включён' }))

Write-Section 'Что проверить вручную'
Write-Host 'RW-Everything -> командное окно: rdmsr 0xE2 и rdmsr 0x1A2 (расшифровка в docs/06-verification.md)'
Write-Host 'HWiNFO -> датчики: PL1/PL2 Power Limit, CPU Package Power, температура'
Write-Host ''
