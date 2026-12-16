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
    .\refresh-rate.ps1 -Probe -From 30 -To 100 -Seconds 8
    .\refresh-rate.ps1 -Probe -Only 66,75,91
    .\refresh-rate.ps1 -Shortcut             # ярлык «Герцовка» на рабочем столе, горячие клавиши Ctrl+Alt+H
    .\refresh-rate.ps1 -RemoveShortcut       # удалить ярлык

  Подбор (-Probe). Каждая частота включается временно (в реестр не пишется). Нажмите Y (или Enter), если картинка
  нормальная, N или Esc, если нет. Если ничего не нажать за -Seconds секунд (по умолчанию 5), частота считается
  плохой и прежняя возвращается сама: это как раз случай чёрного экрана. Результат сохраняется в
  %LOCALAPPDATA%\MiniBook\minibook-refresh-good.json, и тогда -Toggle без -A и -B переключает между наименьшей и
  наибольшей из «хороших». По умолчанию пробуются все частоты из списка драйвера (ограничить: -From, -To, -Only). Проверку после сна скрипт не делает:
  усыпите ноутбук и проверьте сами (см. docs/13-refresh-rate.md).

  Откат: -Set с прежним значением. Что менять скрипт не умеет: разрешение, масштаб, поворот.
#>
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
    [int]$Seconds = 5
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
    $orig = $now
    $queue = if ($Only) { @($Only | Sort-Object -Unique) } else { @($modes | Where-Object { $_ -ge $From -and $_ -le $To }) }
    $good = @(); $bad = @()
    Write-Host ("Подбор частоты. Сейчас {0} Гц. Y или Enter: нормально. N или Esc: плохо. Без нажатия через {1} с частота считается плохой." -f $orig, $Seconds)
    try { [void][Console]::KeyAvailable } catch { throw 'Нужно обычное окно PowerShell, а не ISE или перенаправленный ввод.' }
    foreach ($hz in $queue) {
        if ($modes -notcontains $hz) { Write-Host "$hz Гц: такой частоты нет в списке, пропускаю."; continue }
        Write-Host -NoNewline ("{0} Гц ... " -f $hz)
        if ([MbRefresh]::Apply($hz, $false) -ne 0) { Write-Host 'Windows не приняла.'; $bad += $hz; continue }
        $verdict = $null
        $until = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $until -and $null -eq $verdict) {
            Start-Sleep -Milliseconds 100
            if ([Console]::KeyAvailable) {
                $k = [Console]::ReadKey($true)
                # 'н' и 'т' это те же клавиши Y и N в русской раскладке
                if ($k.Key -eq 'Enter' -or "$($k.KeyChar)".ToLower() -in 'y', 'н') { $verdict = $true }
                elseif ($k.Key -eq 'Escape' -or "$($k.KeyChar)".ToLower() -in 'n', 'т') { $verdict = $false }
            }
        }
        if ($verdict) { Write-Host 'хорошо'; $good += $hz } else { Write-Host 'плохо или нет ответа'; $bad += $hz }
        [void][MbRefresh]::Apply($orig, $false)
        Start-Sleep -Milliseconds 700
    }
    [void][MbRefresh]::Apply($orig, $false)
    @{ Date = (Get-Date).ToString('s'); Good = $good; Bad = $bad } | ConvertTo-Json | Set-Content $goodFile -Encoding UTF8
    Write-Host ("Хорошие: {0}" -f $(if ($good) { $good -join ', ' } else { 'нет' }))
    Write-Host ("Плохие: {0}" -f $(if ($bad) { $bad -join ', ' } else { 'нет' }))
    Write-Host "Сохранено: $goodFile."
    Write-Host 'Дальше: усыпите ноутбук и проверьте хорошие частоты после пробуждения (часть вылетает именно после сна).'
    Write-Host 'Итоговый файл только с нужными частотами: cru-edid-profile.ps1 -InputBin исходный.bin -SourceHz 50 -FromProbe -Choose (шаг 13).'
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
