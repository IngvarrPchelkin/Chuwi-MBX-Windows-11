<#
  Лимит заряда для CHUWI MiniBook X N150 (плата DNN20A, BIOS V2.51). Только программный.

  Как работает: пока нужен стоп, скрипт держит в ОЗУ EC "процент = 100". EC сам ставит
  ток заряда в 0. Настоящий процент берётся из 0x0723. Прошивка не меняется. Если скрипт
  закрыть или он упадёт, EC сразу вернёт настоящие значения и заряд пойдёт как обычно.

    .\minibook-limit.ps1                        # лимит 80 %, возобновление с 75 %
    .\minibook-limit.ps1 -Limit 70 -Resume 65
    .\minibook-limit.ps1 -Install               # автозапуск при входе в Windows
    .\minibook-limit.ps1 -Uninstall

  Во сне и при выключенном ноутбуке не работает: заряд пойдёт до 100 %.
  Нужно: администратор, PawnIO, LpcIO.bin рядом со скриптом.
#>
#Requires -RunAsAdministrator
param(
    [ValidateRange(40,95)][int]$Limit = 80,
    [ValidateRange(20,90)][int]$Resume = 75,
    [switch]$Install,
    [switch]$Uninstall,
    [string]$Module = "$PSScriptRoot\LpcIO.bin"
)
$ErrorActionPreference = 'Stop'
$task = 'MiniBook charge limit'
if ($Uninstall) {
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
    Write-Host 'Автозапуск удалён.'; return
}
if ($Resume -ge $Limit) { throw '-Resume должен быть меньше -Limit' }
if ($Install) {
    $arg = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Limit {1} -Resume {2}' -f $PSCommandPath, $Limit, $Resume
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $t = New-ScheduledTaskTrigger -AtLogOn
    $p = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -RunLevel Highest
    $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $task -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
    Start-ScheduledTask -TaskName $task
    Write-Host "Установлено и запущено. Не перемещайте скрипт. Лог: $env:LOCALAPPDATA\minibook-limit.log"
    return
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public class MbLimiter {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    [DllImport(Dll)] static extern int pawnio_close(IntPtr h);

    IntPtr h;
    Mutex mutex = new Mutex(false, @"Global\Access_ISABUS.HTP.Method");

    public void Open(byte[] module) {
        if (pawnio_open(out h) != 0) throw new Exception("PawnIO не открылся");
        if (pawnio_load(h, module, (IntPtr)module.Length) != 0) throw new Exception("LpcIO.bin не загрузился");
        Exec("ioctl_select_slot", new ulong[] { 1 }, 0);
    }
    public void Close() { pawnio_close(h); }

    ulong Exec(string name, ulong[] input, int outCount) {
        ulong[] output = new ulong[1];
        IntPtr ret;
        int rc = pawnio_execute(h, name, input, (IntPtr)input.Length, output, (IntPtr)outCount, out ret);
        if (rc != 0) throw new Exception(name + " 0x" + rc.ToString("X8"));
        return output[0];
    }
    void Cfg(int reg, int val) { Exec("ioctl_superio_outb", new ulong[] { (ulong)reg, (ulong)val }, 0); }
    void Point(int addr) {
        Cfg(0x2E, 0x11); Cfg(0x2F, (addr >> 8) & 0xFF);
        Cfg(0x2E, 0x10); Cfg(0x2F, addr & 0xFF);
        Cfg(0x2E, 0x12);
    }
    void Lock() {
        try { if (!mutex.WaitOne(5000)) throw new Exception("Порт занят другой программой"); }
        catch (AbandonedMutexException) { }
    }
    void Unlock() { mutex.ReleaseMutex(); }

    public int Read(int addr) {
        Lock();
        try { Point(addr); return (int)Exec("ioctl_superio_inb", new ulong[] { 0x2F }, 1); }
        finally { Unlock(); }
    }

    public void Put(int addr, int val) {
        if (addr != 0x0493 && addr != 0x050F) throw new Exception("Запрещённая запись");
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
    }
    public int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }

    [StructLayout(LayoutKind.Sequential)]
    struct PowerStatus { public byte AcLine, Flag, Percent, Reserved; public int Life, Full; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus s);
    public bool Plugged() { PowerStatus s; return GetSystemPowerStatus(out s) && s.AcLine == 1; }
    public int WindowsPercent() { PowerStatus s; GetSystemPowerStatus(out s); return s.Percent; }

    // Держит "100 %" заданное время; прекращает сразу при отключении зарядки
    public void Hold(int[] addr, int ms) {
        System.Diagnostics.Stopwatch t = System.Diagnostics.Stopwatch.StartNew();
        while (t.ElapsedMilliseconds < ms && Plugged()) {
            foreach (int a in addr) if (Read(a) != 100) Put(a, 100);
            Thread.Sleep(5);
        }
    }
}
'@

$log = Join-Path $env:LOCALAPPDATA 'minibook-limit.log'
function Say($text) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $text
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}

$single = New-Object System.Threading.Mutex($false, 'Global\MiniBookChargeLimit')
if (-not $single.WaitOne(0)) { throw 'Лимитер уже запущен.' }

$ec = New-Object MbLimiter
$ec.Open([IO.File]::ReadAllBytes($Module))
function Status {
    'настоящий={0}% Windows={1}% ток_задан={2} ток_чип={3} [493={4} 50F={5}]' -f `
        $ec.Read(0x0723), $ec.WindowsPercent(), $ec.Word(0x0584), $ec.Word(0x0594),
        $ec.Read(0x0493), $ec.Read(0x050F)
}
try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E. Стоп.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { throw "Только для DNN20A V2.51, а здесь: $bios" }

    $use = $null; $hold = $false; $next = [datetime]::MinValue
    Say "Старт: лимит $Limit %, возобновление с $Resume %. $(Status)"
    while ($true) {
        $real = $ec.Read(0x0723)
        $plugged = $ec.Plugged()
        $was = $hold
        if (-not $plugged -or $real -le $Resume) { $hold = $false }
        elseif ($real -ge $Limit -and $real -le 100) { $hold = $true }
        if ($was -ne $hold) { Say "$(if ($hold) {'СТОП заряда'} else {'Заряд разрешён'}): $(Status)" }

        if (-not $hold) { Start-Sleep -Seconds 2; continue }

        # почти полную батарею для подбора использовать нельзя: ток и так нулевой
        if (-not $use -and $real -ge 97) { $ec.Hold([int[]]@(0x0493, 0x050F), 2000); continue }

        if (-not $use) {
            # подбираем, какого адреса достаточно, чтобы EC обнулил ток
            foreach ($c in @(@(0x050F), @(0x0493), @(0x0493, 0x050F))) {
                $ec.Hold([int[]]$c, 6000)
                $name = ($c | ForEach-Object { '{0:X3}' -f $_ }) -join '+'
                Say "проба $name : $(Status)"
                if ($ec.Word(0x0584) -eq 0) { $use = [int[]]$c; Say "выбран $name"; break }
            }
            if (-not $use) { if ($ec.Plugged()) { throw 'EC не обнулил ток ни в одном варианте.' } else { continue } }
        }
        $ec.Hold($use, 2000)
        if ((Get-Date) -ge $next) { Say (Status); $next = (Get-Date).AddMinutes(1) }
    }
} catch {
    Say "Ошибка: $($_.Exception.Message)"
    throw
} finally {
    Say 'Остановлен, EC работает как обычно.'
    $ec.Close()
}
