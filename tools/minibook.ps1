<#
  Единая точка входа: проверки системы и запуск остальных скриптов набора.

  Каждый скрипт в этой папке работает и сам по себе (см. docs/10-how-it-works.md). Этот скрипт ничего нового не
  делает: он проверяет, что можно продолжать, и вызывает нужный скрипт с нужными параметрами.

  Запуск (PowerShell от администратора, из папки tools):
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1               # меню
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Check        # только проверки, ничего не меняет
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Full         # проверки, затем установка, затем итог
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Install      # установка (setup.ps1 -Install)
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Status
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Uninstall

  Проверки (только чтение): права администратора, версия PowerShell, Windows 11, модель, BIOS DNN20A V2.51,
  наличие скриптов, PawnIO, модулей LpcIO.bin и IntelMSR.bin, батарея, гипервизор, запущенные ThrottleStop и HWiNFO,
  задачи планировщика, работает ли значок, частота экрана. Критичные пункты (ОШИБКА) останавливают установку.

  Коды выхода: 0 всё хорошо, 1 есть предупреждения, 2 есть ошибки.

  Эти действия лучше делать по отдельности, они не входят в -Full: подбор частоты экрана (refresh-rate.ps1 -Probe),
  проверка напряжения ThrottleStop (throttlestop-setup.ps1), любые изменения BIOS (bios-undervolt.ps1).
#>
#Requires -RunAsAdministrator
param(
    [switch]$Check,
    [switch]$Full,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Status,
    [switch]$Yes
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$script:results = @()

function Add-Check([string]$name, [string]$state, [string]$detail) {
    # state: ОК, ВНИМАНИЕ, ОШИБКА, ИНФО
    $script:results += [pscustomobject]@{ Name = $name; State = $state; Detail = $detail }
    $color = 'Gray'
    if ($state -eq 'ОК') { $color = 'Green' } elseif ($state -eq 'ВНИМАНИЕ') { $color = 'Yellow' } elseif ($state -eq 'ОШИБКА') { $color = 'Red' }
    Write-Host ('[{0,-8}] {1}: {2}' -f $state, $name, $detail) -ForegroundColor $color
}

function Invoke-MbScript([string]$file, [string[]]$arguments) {
    $path = Join-Path $here $file
    if (-not (Test-Path $path)) { throw "Нет файла $file рядом с minibook.ps1" }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $path @arguments | Out-Host   # вывод на экран, а не в результат функции
    return $LASTEXITCODE
}

function Test-System {
    $script:results = @()
    Write-Host 'Проверка системы (ничего не меняет):'
    Add-Check 'PowerShell' $(if ($PSVersionTable.PSVersion -ge [version]'5.1') { 'ОК' } else { 'ОШИБКА' }) "$($PSVersionTable.PSVersion)"
    $build = [Environment]::OSVersion.Version.Build
    Add-Check 'Windows' $(if ($build -ge 26100) { 'ОК' } else { 'ВНИМАНИЕ' }) `
        "сборка $build (проверено на 26100; 22000 и выше это Windows 11)"
    $cs = Get-CimInstance Win32_ComputerSystem
    Add-Check 'Модель' $(if ("$($cs.Manufacturer) $($cs.Model)" -match 'CHUWI|MiniBook') { 'ОК' } else { 'ВНИМАНИЕ' }) "$($cs.Manufacturer) $($cs.Model)"
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    Add-Check 'BIOS' $(if ($bios -eq 'DNN20A V2.51') { 'ОК' } else { 'ВНИМАНИЕ' }) "$bios (проверено на DNN20A V2.51; на другой версии возможны ошибки, которые не были учтены ранее)"
    foreach ($f in 'setup.ps1', 'minibook-tray.ps1', 'refresh-rate.ps1', 'throttlestop-setup.ps1', 'check-status.ps1') {
        Add-Check "Файл $f" $(if (Test-Path (Join-Path $here $f)) { 'ОК' } else { 'ОШИБКА' }) $(if (Test-Path (Join-Path $here $f)) { 'есть' } else { 'нет рядом с minibook.ps1' })
    }
    $pawn = Test-Path (Join-Path $env:ProgramFiles 'PawnIO\PawnIOLib.dll')
    Add-Check 'PawnIO' $(if ($pawn) { 'ОК' } else { 'ВНИМАНИЕ' }) $(if ($pawn) { 'установлен' } else { 'не установлен: setup.ps1 -Install поставит через winget' })
    foreach ($m in 'LpcIO.bin', 'IntelMSR.bin') {
        $have = Test-Path (Join-Path $here $m)
        Add-Check "Модуль $m" $(if ($have) { 'ОК' } else { 'ВНИМАНИЕ' }) $(if ($have) { 'есть' } else { 'нет: setup.ps1 -Install попробует скачать с проверкой суммы' })
    }
    $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
    Add-Check 'Батарея' $(if ($bat) { 'ОК' } else { 'ВНИМАНИЕ' }) $(if ($bat) { "$($bat.EstimatedChargeRemaining) %" } else { 'не найдена' })
    $hv = $cs.HypervisorPresent
    Add-Check 'Гипервизор Windows' 'ИНФО' "$hv (влияет на проверку напряжения, см. docs/03-bios-settings.md)"
    $ts = Get-Process ThrottleStop -ErrorAction SilentlyContinue
    Add-Check 'ThrottleStop' $(if ($ts) { 'ВНИМАНИЕ' } else { 'ИНФО' }) $(if ($ts) { 'запущен: он перекрывает лимиты мощности значка, снимите Speed Shift и не включайте PL1/PL2 в обоих местах' } else { 'не запущен' })
    $hw = @('HWiNFO64', 'HWiNFO32') | ForEach-Object { Get-Process -Name $_ -ErrorAction SilentlyContinue }
    Add-Check 'HWiNFO' 'ИНФО' $(if ($hw) { 'запущен (делит с нами порт EC через общий мьютекс, это нормально)' } else { 'не запущен' })
    foreach ($t in 'MiniBook charge limit', 'MiniBook charge limit watchdog', 'MiniBook ThrottleStop') {
        $has = [bool](Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue)
        Add-Check "Задача «$t»" 'ИНФО' $(if ($has) { 'есть' } else { 'нет' })
    }
    $e = $null
    $running = [System.Threading.EventWaitHandle]::TryOpenExisting('Global\MiniBookChargeLimitStop', [ref]$e)
    if ($e) { $e.Dispose() }
    Add-Check 'Значок' 'ИНФО' $(if ($running) { 'работает' } else { 'не работает' })
    if (Test-Path (Join-Path $here 'refresh-rate.ps1')) {
        $hz = (& (Join-Path $here 'refresh-rate.ps1') 2>&1 | Out-String).Trim() -split "`r?`n" | Select-Object -First 1
        Add-Check 'Частота экрана' 'ИНФО' $hz
    }
    $err = @($script:results | Where-Object State -eq 'ОШИБКА').Count
    $warn = @($script:results | Where-Object State -eq 'ВНИМАНИЕ').Count
    Write-Host ("Итого: ошибок {0}, предупреждений {1}." -f $err, $warn)
    if ($err) { return 2 }
    if ($warn) { return 1 }
    0
}

function Confirm-Step([string]$q) {
    if ($Yes) { return $true }
    (Read-Host "$q (да/нет)").Trim().ToLower() -in @('да', 'д', 'y', 'yes')
}

function Invoke-Install {
    $c = Test-System
    if ($c -ge 2) { Write-Host 'Есть ошибки: установка не начата. Исправьте их и повторите.' -ForegroundColor Red; return 2 }
    if (-not (Confirm-Step 'Установить значок с лимитом заряда и автозапуском?')) { Write-Host 'Отменено.'; return 0 }
    $a = @('-Install'); if ($Yes) { $a += '-Yes' }
    return (Invoke-MbScript 'setup.ps1' $a)
}

if ($Check) { exit (Test-System) }
if ($Status) { exit (Invoke-MbScript 'setup.ps1' @('-Status')) }
if ($Uninstall) { $a = @('-Uninstall'); if ($Yes) { $a += '-Yes' }; exit (Invoke-MbScript 'setup.ps1' $a) }
if ($Install) { exit (Invoke-Install) }
if ($Full) {
    $rc = Invoke-Install
    if ($rc -ne 0) { exit $rc }
    Write-Host ''
    Write-Host 'Установка завершена. Дальше по желанию, каждое отдельно:'
    Write-Host '  частота экрана:      refresh-rate.ps1 -List  (подбор: -Probe)   docs/11-refresh-rate.md'
    Write-Host '  ThrottleStop:        throttlestop-setup.ps1 -Check              docs/10-how-it-works.md'
    Write-Host '  отчёт о системе:     check-status.ps1'
    exit 0
}

# меню
while ($true) {
    Write-Host ''
    Write-Host 'MiniBook X: набор скриптов'
    Write-Host ' 1  Проверка системы (ничего не меняет)'
    Write-Host ' 2  Установить значок и автозапуск'
    Write-Host ' 3  Статус установки'
    Write-Host ' 4  Удалить'
    Write-Host ' 5  Частота экрана: список'
    Write-Host ' 6  Частота экрана: подбор с откатом'
    Write-Host ' 7  ThrottleStop: прочитать смещение напряжения'
    Write-Host ' 8  Отчёт о системе (check-status)'
    Write-Host ' 0  Выход'
    switch ((Read-Host 'Выбор').Trim()) {
        '1' { [void](Test-System) }
        '2' { [void](Invoke-Install) }
        '3' { [void](Invoke-MbScript 'setup.ps1' @('-Status')) }
        '4' { [void](Invoke-MbScript 'setup.ps1' @('-Uninstall')) }
        '5' { [void](Invoke-MbScript 'refresh-rate.ps1' @('-List')) }
        '6' { [void](Invoke-MbScript 'refresh-rate.ps1' @('-Probe')) }
        '7' { [void](Invoke-MbScript 'throttlestop-setup.ps1' @('-Check')) }
        '8' { [void](Invoke-MbScript 'check-status.ps1' @()) }
        '0' { exit 0 }
        default { Write-Host 'Не понял, введите номер из списка.' }
    }
}
