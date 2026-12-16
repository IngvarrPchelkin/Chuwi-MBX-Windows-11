<#
  Частота обновления экрана: показать, задать, переключить одной кнопкой.

  Как это устроено. Windows хранит частоту в параметрах режима дисплея. Скрипт читает их и меняет
  стандартным вызовом ChangeDisplaySettingsEx (так делает окно «Дополнительные параметры дисплея»).
  Ни powercfg, ни реестр, ни EC не используются, права администратора не нужны, перезагрузка не нужна.
  Частота не записывается «навсегда» сама по себе: после выхода из системы или смены режима драйвер
  может вернуть свою. Если значок minibook-tray.ps1 запущен и в его меню «Экран» заданы частоты
  для сети и батареи, значок будет их применять поверх этого скрипта.

  Примеры (обычный PowerShell, не обязательно от администратора):
    .\refresh-rate.ps1 -List                 # какие частоты есть и какая сейчас
    .\refresh-rate.ps1 -Set 60               # поставить 60 Гц
    .\refresh-rate.ps1 -Toggle               # переключить между наименьшей и наибольшей
    .\refresh-rate.ps1 -Toggle -A 60 -B 120  # переключать между 60 и 120
    .\refresh-rate.ps1 -Probe               # подбор: пробует частоты по очереди, сам возвращает прежнюю
    .\refresh-rate.ps1 -Probe -From 30 -To 100 -Seconds 10
    .\refresh-rate.ps1 -Probe -Resume       # продолжить прерванный подбор
    .\refresh-rate.ps1 -Probe -Only 66,75,91
    .\refresh-rate.ps1 -Shortcut             # ярлык «Герцовка» на рабочем столе, горячие клавиши Ctrl+Alt+H
    .\refresh-rate.ps1 -RemoveShortcut       # удалить ярлык

  Подбор (-Probe). Частоты пробуются по возрастанию, каждая включается временно (в реестр не пишется) на
  -Seconds секунд (по умолчанию 30). Y или Enter: картинка нормальная, сразу идём дальше. N или Esc, а также молчание
  (чёрный экран): частота плохая, сразу возвращается заводская (-Base, по умолчанию 50 Гц) и скрипт спрашивает,
  продолжать ли. Если нет, остаётся последняя рабочая частота, бывшая до плохой (запоминается для пользователя),
  а если рабочих не было, заводская. Результат сохраняется после каждого ответа в
  %LOCALAPPDATA%\MiniBook\minibook-refresh-good.json; прерванный подбор продолжает -Resume. -Toggle без -A и -B
  переключает между наименьшей и наибольшей из «хороших». По умолчанию пробуются все частоты из списка драйвера
  (ограничить: -From, -To, -Only). Проверку после сна скрипт не делает: усыпите ноутбук и проверьте сами
  (см. docs/11-refresh-rate.md).

  Откат: -Set с прежним значением. Что менять скрипт не умеет: разрешение, масштаб, поворот.
#>
[CmdletBinding()]
param(
    [switch]$List,
    [int]$Set = 0,
    [switch]$Toggle,
    [int]$A = 0,
    [int]$B = 0,
    [switch]$Shortcut,
    [switch]$RemoveShortcut,
    [string]$Hotkey = 'CTRL+ALT+H',
    [switch]$Probe,
    [int[]]$Only,
    [int]$From = 0,
    [int]$To = 200,
    [int]$Seconds = 30,
    [int]$Base = 50,
    [switch]$Resume
)
$ErrorActionPreference = 'Stop'
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Герцовка.lnk'

if ($RemoveShortcut) {
    Remove-Item $lnk -ErrorAction SilentlyContinue
    Write-Host 'Ярлык удалён.'; return
}
if ($Shortcut) {
    $sh = New-Object -ComObject WScript.Shell
    $l = $sh.CreateShortcut($lnk)
    $l.TargetPath = 'powershell.exe'
    $l.Arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Toggle' -f $PSCommandPath
    if ($A -gt 0 -and $B -gt 0) { $l.Arguments += " -A $A -B $B" }
    $l.WorkingDirectory = $PSScriptRoot
    $l.Hotkey = $Hotkey
    $l.Description = 'Переключить частоту обновления экрана'
    $l.Save()
    Write-Host "Ярлык создан: $lnk (горячие клавиши $Hotkey). Папку со скриптом не перемещайте."
    return
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class MbRefresh {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    public struct DevMode {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string DeviceName;
        public ushort SpecVersion, DriverVersion, Size, DriverExtra;
        public uint Fields;
        public int PositionX, PositionY;
        public uint Orientation, FixedOutput;
        public short Color, Duplex, YResolution, TTOption, Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string FormName;
        public ushort LogPixels;
        public uint BitsPerPel, PelsWidth, PelsHeight, DisplayFlags, Frequency;
        public uint IcmMethod, IcmIntent, MediaType, DitherType, Reserved1, Reserved2, PanningWidth, PanningHeight;
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string device, int mode, ref DevMode dm);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsExW(string device, ref DevMode dm, IntPtr hwnd, uint flags, IntPtr param);
    static DevMode Empty() { DevMode dm = new DevMode(); dm.Size = (ushort)Marshal.SizeOf(typeof(DevMode)); return dm; }
    public static int Current() { DevMode dm = Empty(); return EnumDisplaySettingsW(null, -1, ref dm) ? (int)dm.Frequency : 0; }
    // частоты, доступные при текущем разрешении
    public static int[] Rates() {
        DevMode now = Empty(); List<int> list = new List<int>();
        if (!EnumDisplaySettingsW(null, -1, ref now)) return list.ToArray();
        DevMode dm = Empty();
        for (int i = 0; EnumDisplaySettingsW(null, i, ref dm); i++)
            if (dm.PelsWidth == now.PelsWidth && dm.PelsHeight == now.PelsHeight && !list.Contains((int)dm.Frequency)) list.Add((int)dm.Frequency);
        list.Sort(); return list.ToArray();
    }
    // persist = false: только на время, в реестр не пишется (так безопаснее при подборе)
    public static int Apply(int hz, bool persist) {
        DevMode dm = Empty();
        if (!EnumDisplaySettingsW(null, -1, ref dm)) return -1;
        dm.Frequency = (uint)hz;
        dm.Fields = 0x400000 | 0x80000 | 0x100000;      // частота и разрешение; поворот и положение не трогаем
        return ChangeDisplaySettingsExW(null, ref dm, IntPtr.Zero, persist ? 1u : 0u, IntPtr.Zero);   // 1 = запомнить для этого пользователя
    }
}
'@

$modes = [MbRefresh]::Rates()
$now = [MbRefresh]::Current()
if (-not $modes) { throw 'Не удалось получить список частот.' }

function Set-Rate([int]$hz) {
    if ($modes -notcontains $hz) { throw "Частоты $hz Гц нет в списке: $($modes -join ', ')" }
    if ($hz -eq [MbRefresh]::Current()) { Write-Host "Уже $hz Гц."; return }
    $rc = [MbRefresh]::Apply($hz, $true)
    if ($rc -ne 0) { throw "Windows не приняла $hz Гц (код $rc)." }
    Write-Host "Частота: $hz Гц."
}

# Все файлы набора (настройки, журналы, метки) лежат в %LOCALAPPDATA%\MiniBook; старые файлы из корня переносятся сюда
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
foreach ($old in Get-ChildItem $env:LOCALAPPDATA -Filter 'minibook-*' -File -ErrorAction SilentlyContinue) {
    $new = Join-Path $dataDir $old.Name
    if (-not (Test-Path $new)) { Move-Item $old.FullName $new -ErrorAction SilentlyContinue }
}
$goodFile = Join-Path $dataDir 'minibook-refresh-good.json'
function Get-Good {
    if (-not (Test-Path $goodFile)) { return @() }
    try { @((Get-Content $goodFile -Raw | ConvertFrom-Json).Good | Where-Object { $modes -contains $_ }) } catch { @() }
}

if ($Probe) {
    try { [void][Console]::KeyAvailable } catch { throw 'Нужно обычное окно PowerShell, а не ISE или перенаправленный ввод.' }
    $orig = $now
    $factory = if ($modes -contains $Base) { $Base } else { $orig }      # заводская частота, на которую возвращаемся после плохой
    $queue = if ($Only) { @($Only | Sort-Object -Unique) } else { @($modes | Where-Object { $_ -ge $From -and $_ -le $To }) }
    $good = @(); $bad = @()
    if ($Resume -and (Test-Path $goodFile)) {
        try {
            $prev = Get-Content $goodFile -Raw | ConvertFrom-Json
            $good = @($prev.Good | ForEach-Object { [int]$_ }); $bad = @($prev.Bad | ForEach-Object { [int]$_ })
            $queue = @($queue | Where-Object { $good -notcontains $_ -and $bad -notcontains $_ })
            Write-Host ('Продолжаю прежний подбор. Уже хорошие: {0}; плохие: {1}.' -f ($good -join ', '), ($bad -join ', '))
        } catch { Write-Warning 'Прежний результат не прочитался, начинаю заново.' }
    }
    # ответ на вопрос: $true (Y, Enter, н), $false (N, Esc, т), $null (время вышло)
    function Read-Verdict([int]$sec, [scriptblock]$tick) {
        while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }      # забыть случайные нажатия
        $until = (Get-Date).AddSeconds($sec)
        while ((Get-Date) -lt $until) {
            Start-Sleep -Milliseconds 100
            if ($tick) { & $tick ([int][Math]::Ceiling(($until - (Get-Date)).TotalSeconds)) }
            if ([Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                # 'н' и 'т' это те же клавиши Y и N в русской раскладке
                if ($k.Key -eq 'Enter' -or "$($k.KeyChar)".ToLower() -in 'y', 'н') { return $true }
                if ($k.Key -eq 'Escape' -or "$($k.KeyChar)".ToLower() -in 'n', 'т') { return $false }
            }
        }
        return $null
    }
    function Save-Probe {
        @{ Date = (Get-Date).ToString('s'); Base = $factory; Good = @($good | Sort-Object -Unique); Bad = @($bad | Sort-Object -Unique) } |
            ConvertTo-Json | Set-Content $goodFile -Encoding UTF8
    }
    $queue = @($queue | Where-Object { $_ -ne $factory })
    Write-Host ''
    Write-Host '=== Подбор частоты экрана ===' -ForegroundColor Cyan
    Write-Host ("Сейчас {0} Гц, заводская {1} Гц. Каждая частота включается временно на {2} секунд." -f $orig, $factory, $Seconds)
    Write-Host '  Y или Enter: картинка нормальная, идём к следующей частоте сразу.'
    Write-Host '  N или Esc:   картинка плохая (полосы, мерцание, артефакты).'
    Write-Host '  Ничего не нажато: чёрный экран, считается плохой.'
    Write-Host ("После плохой частоты сразу возвращается {0} Гц, и скрипт спрашивает, продолжать ли подбор." -f $factory)
    Write-Host 'Если остановиться, останется последняя рабочая частота (до плохой).'
    Write-Host ''
    if ($queue.Count -eq 0) { Write-Host 'Нет частот для проверки (всё уже проверено или не подходит под -From, -To, -Only).'; return }
    Write-Host ('Будут проверены, Гц: ' + ($queue -join ', '))
    if (-not ($queue | Where-Object { $_ -lt $factory })) {
        Write-Warning ("В списке драйвера нет частот ниже {0} Гц, поэтому 30-45 Гц не проверяются. Чтобы они появились, сделайте файл: cru-edid-profile.ps1 -Range 30-145 и импортируйте его в CRU (шаг 11)." -f $factory)
    }
    Write-Host -NoNewline 'Нажмите Y или Enter, чтобы начать, N или Esc, чтобы отменить: '
    $go = Read-Verdict 300 $null
    Write-Host ''
    if (-not $go) { Write-Host 'Отменено, частота не менялась.'; return }
    $lastGood = $null
    try {
        foreach ($hz in $queue) {
            if ($modes -notcontains $hz) { Write-Host "$hz Гц: такой частоты нет в списке, пропускаю."; continue }
            if ($hz -eq $factory) { Write-Host "$hz Гц: заводская, пропускаю."; continue }
            Write-Host ("{0} Гц ... " -f $hz)
            $verdict = $null
            if ([MbRefresh]::Apply($hz, $false) -eq 0) {
                $verdict = Read-Verdict $Seconds { param($left) Write-Host -NoNewline ("`r{0} Гц: осталось {1} с, Y/Enter нормально, N/Esc плохо   " -f $hz, $left) }
                Write-Host ''
            } else { Write-Host 'Windows не приняла.' }
            if ($verdict) { Write-Host 'хорошо'; $good += $hz; $lastGood = $hz; Save-Probe; continue }
            Write-Host $(if ($null -eq $verdict) { 'плохо (нет ответа или не принята)' } else { 'плохо' })
            $bad += $hz; Save-Probe
            [void][MbRefresh]::Apply($factory, $false)
            Start-Sleep -Milliseconds 1500
            Write-Host -NoNewline ("Вернул {0} Гц. Продолжить подбор следующих частот? Y/Enter: да, N/Esc: нет, оставить последнюю рабочую ({1}). " -f $factory, $(if ($lastGood) { "$lastGood Гц" } else { "нет, остаётся $factory Гц" }))
            $again = Read-Verdict 120 $null
            Write-Host ''
            if ($false -eq $again -or $null -eq $again) { break }
        }
    } finally {
        # что бы ни случилось (ошибка, Ctrl+C), не оставляем экран на непроверенной частоте
        [void][MbRefresh]::Apply($(if ($lastGood) { $lastGood } else { $factory }), $false)
    }
    # оставляем последнюю рабочую (запоминаем для этого пользователя) или заводскую, если рабочих не нашли
    $final = if ($lastGood) { $lastGood } else { $factory }
    [void][MbRefresh]::Apply($final, $true)
    Save-Probe
    Write-Host ("Хорошие: {0}" -f $(if ($good) { ($good | Sort-Object -Unique) -join ', ' } else { 'нет' }))
    Write-Host ("Плохие: {0}" -f $(if ($bad) { ($bad | Sort-Object -Unique) -join ', ' } else { 'нет' }))
    Write-Host ("Сейчас оставлено: {0} Гц (вернуть заводскую: -Set {1}). Результат: {2}" -f $final, $factory, $goodFile)
    Write-Host 'Если подбор прервался, продолжите с -Resume. Дальше: усыпите ноутбук и проверьте хорошие частоты после пробуждения (часть вылетает именно после сна).'
    if (-not $good) { return }
    # предложить сразу собрать итоговый EDID: хорошие частоты можно оставить все или убрать лишние
    Write-Host ''
    Write-Host -NoNewline 'Создать новый EDID с подобранными частотами? Y или Enter: да, N или Esc: нет: '
    $make = Read-Verdict 120 $null
    Write-Host ''
    if (-not $make) { Write-Host 'Позже: cru-edid-profile.ps1 -InputBin исходный.bin -FromProbe -Choose (шаг 11).'; return }
    $cruScript = Join-Path $PSScriptRoot 'cru-edid-profile.ps1'
    if (-not (Test-Path $cruScript)) { Write-Warning 'Рядом нет cru-edid-profile.ps1. Запустите подбор из папки tools репозитория.'; return }
    $srcFile = Join-Path $dataDir 'minibook-edid-source.txt'
    $src = if (Test-Path $srcFile) { (Get-Content $srcFile -Raw).Trim() } else { '' }
    $answer = Read-Host $(if ($src) { "Исходный .bin с таймингом 1200x1920 (Enter = $src)" } else { 'Путь к исходному .bin с таймингом 1200x1920 (например .\90hz.bin)' })
    if ($answer) { $src = $answer.Trim('"') }
    if (-not $src -or -not (Test-Path -LiteralPath $src)) { Write-Warning 'Файл не найден. Позже: cru-edid-profile.ps1 -InputBin файл.bin -FromProbe -Choose.'; return }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $cruScript -InputBin $src -FromProbe -Choose
    Write-Host 'Дальше: в CRU Import нового файла, restart64.exe (шаг 11).'
    return
}
if ($Set -gt 0) { Set-Rate $Set; return }
if ($Toggle) {
    $g = Get-Good
    if ($A -le 0) { $A = if ($g.Count -ge 2) { ($g | Measure-Object -Minimum).Minimum } else { $modes[0] } }
    if ($B -le 0) { $B = if ($g.Count -ge 2) { ($g | Measure-Object -Maximum).Maximum } else { $modes[-1] } }
    Set-Rate $(if ($now -eq $B) { $A } else { $B })
    return
}
# по умолчанию показать
Write-Output ("Сейчас: {0} Гц. Доступно: {1}" -f $now, ($modes -join ', '))
$g = Get-Good
if ($g.Count) { Write-Output ("Хорошие по результатам подбора: {0}" -f ($g -join ', ')) }
