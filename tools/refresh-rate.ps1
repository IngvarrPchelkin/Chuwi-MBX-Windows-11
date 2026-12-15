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
    .\refresh-rate.ps1 -Shortcut             # ярлык «Герцовка» на рабочем столе, горячие клавиши Ctrl+Alt+H
    .\refresh-rate.ps1 -RemoveShortcut       # удалить ярлык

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
    [string]$Hotkey = 'CTRL+ALT+H'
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
    public static int Apply(int hz) {
        DevMode dm = Empty();
        if (!EnumDisplaySettingsW(null, -1, ref dm)) return -1;
        dm.Frequency = (uint)hz;
        dm.Fields = 0x400000 | 0x80000 | 0x100000;      // частота и разрешение; поворот и положение не трогаем
        return ChangeDisplaySettingsExW(null, ref dm, IntPtr.Zero, 1, IntPtr.Zero);   // 1 = запомнить для этого пользователя
    }
}
'@

$rates = [MbRefresh]::Rates()
$now = [MbRefresh]::Current()
if (-not $rates) { throw 'Не удалось получить список частот.' }

function Set-Rate([int]$hz) {
    if ($rates -notcontains $hz) { throw "Частоты $hz Гц нет в списке: $($rates -join ', ')" }
    if ($hz -eq [MbRefresh]::Current()) { Write-Host "Уже $hz Гц."; return }
    $rc = [MbRefresh]::Apply($hz)
    if ($rc -ne 0) { throw "Windows не приняла $hz Гц (код $rc)." }
    Write-Host "Частота: $hz Гц."
}

if ($Set -gt 0) { Set-Rate $Set; return }
if ($Toggle) {
    if ($A -le 0) { $A = $rates[0] }
    if ($B -le 0) { $B = $rates[-1] }
    Set-Rate $(if ($now -eq $B) { $A } else { $B })
    return
}
# по умолчанию показать
Write-Output ("Сейчас: {0} Гц. Доступно: {1}" -f $now, ($rates -join ', '))
