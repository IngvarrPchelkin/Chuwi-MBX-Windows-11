<#
  ThrottleStop: автозапуск при входе в Windows и проверка, что напряжение действительно изменилось.

  Зачем проверка. ThrottleStop показывает выставленное смещение, но процессор может молча его игнорировать.
  Поэтому скрипт читает смещение напрямую из процессора (MSR 0x150, ядра и кэш) через подписанный модуль
  IntelMSR.bin и сравнивает с ожидаемым. Значения напряжения скрипт не пишет: отправляется только
  команда «прочитать смещение».

  Что известно про эту платформу (CHUWI MiniBook X, N150):
    - Из Windows смещение процессор не принял ни с открытыми флагами BIOS, ни без гипервизора (наш тест).
      Если проверка покажет 0 мВ после запуска профиля, значит так же и у вас: ThrottleStop тут не поможет.
    - Блокировки: защита от Plundervolt (Intel INTEL-SA-00289, CVE-2019-11157) отключает регулировку напряжения
      микрокодом и/или настройкой BIOS (у нас: Overclocking Lock, OverClocking Feature, UnderVolt Protection),
      а вендор может скрыть эти пункты. Обойти защиту из Windows нельзя и не нужно; законный путь это
      настройка BIOS (см. bios-undervolt.ps1, требует резервной копии прошивки программатором).
    - Лимиты мощности (PL1/PL2) этой блокировкой не затрагиваются.

  Команды (PowerShell от администратора), -Path это папка с ThrottleStop.exe:
    .\throttlestop-setup.ps1 -Check                              # прочитать смещения и состояние гипервизора
    .\throttlestop-setup.ps1 -Check -Expected -80                # то же и сравнить с ожидаемым (мВ, ядра и кэш)
    .\throttlestop-setup.ps1 -Install -Path C:\TS -Expected -80  # задача при входе: запуск, пауза, проверка, журнал
    .\throttlestop-setup.ps1 -Install -Path C:\TS -Ini .\my.ini  # то же, плюс положить ваш ThrottleStop.ini (старый сохранится)
    .\throttlestop-setup.ps1 -Uninstall -Path C:\TS              # убрать задачу и вернуть прежний ini, если он был
  Журнал: %LOCALAPPDATA%\MiniBook\minibook-throttlestop.log. Задача: «MiniBook ThrottleStop».

  Не включайте одновременно ThrottleStop и пункт «Андервольт» или лимиты мощности в minibook-tray.ps1:
  оба пишут в одни и те же регистры, победит тот, кто писал последним.
  Какой ключ ThrottleStop.ini отвечает за какой профиль, мы не знаем: файл ничего не придумываем, берём ваш (см. config/).
#>
#Requires -RunAsAdministrator
param(
    [switch]$Check,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Run,                 # служебный: то, что запускает задача
    [string]$Path = '',
    [string]$Ini = '',
    [Nullable[int]]$Expected = $null,
    [int]$DelaySec = 30,
    [string]$Module = "$PSScriptRoot\IntelMSR.bin"
)
$ErrorActionPreference = 'Stop'
$task = 'MiniBook ThrottleStop'
# Все файлы набора (настройки, журналы, метки) лежат в %LOCALAPPDATA%\MiniBook; старые файлы из корня переносятся сюда
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
foreach ($old in Get-ChildItem $env:LOCALAPPDATA -Filter 'minibook-*' -File -ErrorAction SilentlyContinue) {
    $new = Join-Path $dataDir $old.Name
    if (-not (Test-Path $new)) { Move-Item $old.FullName $new -ErrorAction SilentlyContinue }
}
$log = Join-Path $dataDir 'minibook-throttlestop.log'
function Log([string]$t) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $t
    Add-Content -Path $log -Value $line -Encoding UTF8
    Write-Host $t
}

function Get-TsDir {
    if (-not $Path) { throw 'Укажите папку с ThrottleStop.exe: -Path C:\ThrottleStop' }
    $p = if (Test-Path $Path -PathType Leaf) { Split-Path $Path } else { $Path }
    if (-not (Test-Path (Join-Path $p 'ThrottleStop.exe'))) { throw "В «$p» нет ThrottleStop.exe." }
    (Resolve-Path $p).Path
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
// Только чтение: команда «прочитать смещение» (0x150) и ответ. Записей значений напряжения здесь нет.
public class MbMsr {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll)] static extern int pawnio_close(IntPtr h);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    IntPtr h;
    public void Open(byte[] module) {
        if (pawnio_open(out h) != 0) throw new Exception("PawnIO не открылся (установлен ли PawnIO?)");
        if (pawnio_load(h, module, (IntPtr)module.Length) != 0) throw new Exception("IntelMSR.bin не загрузился");
    }
    public void Close() { pawnio_close(h); }
    ulong Get(uint msr) {
        ulong[] o = new ulong[1]; IntPtr r;
        int rc = pawnio_execute(h, "ioctl_read_msr", new ulong[] { msr }, (IntPtr)1, o, (IntPtr)1, out r);
        if (rc != 0) throw new Exception("Чтение MSR 0x" + msr.ToString("X") + ": 0x" + rc.ToString("X8"));
        return o[0];
    }
    void Put(uint msr, ulong v) {
        ulong[] o = new ulong[1]; IntPtr r;
        int rc = pawnio_execute(h, "ioctl_write_msr", new ulong[] { msr, v }, (IntPtr)2, o, IntPtr.Zero, out r);
        if (rc != 0) throw new Exception("Запрос к MSR 0x" + msr.ToString("X") + ": 0x" + rc.ToString("X8"));
    }
    // plane: 0 ядра, 2 кэш. Результат в мВ (отрицательный = понижение)
    public int Offset(int plane) {
        Put(0x150, 0x8000001000000000UL | ((ulong)plane << 40));
        ulong v = Get(0x150);
        if (((v >> 32) & 0xFF) != 0) throw new Exception("Процессор не отвечает на запрос напряжения, код " + ((v >> 32) & 0xFF));
        return (int)Math.Round(((int)(uint)v >> 21) / 1.024);
    }
}
'@

function Read-Offsets {
    if (-not (Test-Path $Module)) { throw "Нет $Module. Положите IntelMSR.bin (из PawnIO.Modules) рядом со скриптом." }
    $m = New-Object MbMsr
    $m.Open([IO.File]::ReadAllBytes($Module))
    try { @{ Core = $m.Offset(0); Cache = $m.Offset(2) } } finally { $m.Close() }
}

# $true, если смещения совпали с ожидаемыми (допуск 2 мВ) или ожидание не задано
function Test-Offsets {
    $hv = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
    Log "Гипервизор Windows: $hv (если True, процессор может не принять смещение; см. docs/03-bios-settings.md)"
    try { $o = Read-Offsets } catch { Log "Не удалось прочитать смещение: $($_.Exception.Message)"; return $false }
    Log ("Смещение сейчас: ядра {0} мВ, кэш {1} мВ" -f $o.Core, $o.Cache)
    if ($null -eq $Expected) { return $true }
    $ok = ([Math]::Abs($o.Core - $Expected) -le 2) -and ([Math]::Abs($o.Cache - $Expected) -le 2)
    if ($ok) { Log "Совпадает с ожидаемым ($Expected мВ): напряжение применено." }
    elseif ($o.Core -eq 0 -and $o.Cache -eq 0) {
        Log "НЕ ПРИМЕНЕНО: ожидалось $Expected мВ, процессор остался на 0. Скорее всего смещение заблокировано (Plundervolt-защита или BIOS)."
    } else { Log "НЕ СОВПАДАЕТ: ожидалось $Expected мВ. ThrottleStop мог поставить другие значения для ядер и кэша." }
    $ok
}

if ($Run) {
    $dir = Get-TsDir
    if (-not (Get-Process ThrottleStop -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath (Join-Path $dir 'ThrottleStop.exe') -WorkingDirectory $dir
        Log 'ThrottleStop запущен.'
    } else { Log 'ThrottleStop уже работал.' }
    Start-Sleep -Seconds $DelaySec
    if (-not (Test-Offsets)) { exit 2 }
    return
}

if ($Install) {
    $dir = Get-TsDir
    if ($Ini) {
        if (-not (Test-Path $Ini)) { throw "Нет файла $Ini" }
        $dst = Join-Path $dir 'ThrottleStop.ini'
        $bak = "$dst.minibook-backup"
        if ((Test-Path $dst) -and -not (Test-Path $bak)) { Copy-Item $dst $bak }
        Copy-Item $Ini $dst -Force
        Log "Файл $dst заменён вашим, прежний сохранён как $bak"
    }
    # задача лежит рядом с ThrottleStop.exe; сам скрипт и IntelMSR.bin должны остаться на месте
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $arg = '--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Run -Path "{1}" -DelaySec {2} -Module "{3}"' -f $PSCommandPath, $dir, $DelaySec, $Module
    if ($null -ne $Expected) { $arg += " -Expected $Expected" }
    $a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $arg
    $t = New-ScheduledTaskTrigger -AtLogOn -User $user
    $p = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $task -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
    Log "Задача «$task» создана: при входе запуск ThrottleStop, через $DelaySec с проверка смещения. Журнал: $log"
    return
}

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    if ($Path) {
        $dir = Get-TsDir
        $dst = Join-Path $dir 'ThrottleStop.ini'; $bak = "$dst.minibook-backup"
        if (Test-Path $bak) { Copy-Item $bak $dst -Force; Remove-Item $bak; Write-Host 'Прежний ThrottleStop.ini возвращён.' }
    }
    Write-Host 'Задача удалена. Сам ThrottleStop не удалялся и не закрывался; смещение сбросится при перезагрузке.'
    return
}

# по умолчанию -Check
if (-not (Test-Offsets)) { exit 2 }
