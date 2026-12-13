<#
  MiniBook X (DNN20A, BIOS V2.51): лимит заряда через бит запрета в настройках контроллера.

  Пишет только в ОЗУ EC: 0x0581 (бит 0 = запрет заряда), а в пробе ещё 0x0584-0x0587
  (ток и напряжение). Прошивка не меняется, полное выключение всё сбрасывает.

    .\charge-limit-ec.ps1 -Test                    # проба трёх способов, около 2 минут
    .\charge-limit-ec.ps1 -Limit 80 -Resume 75     # держать лимит (если проба удачна)

  Нужно: PowerShell от администратора, PawnIO, LpcIO.bin рядом, зарядка подключена.
#>
#Requires -RunAsAdministrator
param(
    [switch]$Test,
    [ValidateRange(40,95)][int]$Limit,
    [ValidateRange(20,90)][int]$Resume = 75,
    [string]$Module = "$PSScriptRoot\LpcIO.bin"
)
$ErrorActionPreference = 'Stop'
if ($Limit -and $Resume -ge $Limit) { throw '-Resume должен быть меньше -Limit' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public class MbLimit {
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
        if (addr != 0x0581 && (addr < 0x0584 || addr > 0x0587)) throw new Exception("Запрещённая запись");
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
    }
    public int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }
}
'@

$ec = New-Object MbLimit
$ec.Open([IO.File]::ReadAllBytes($Module))
$log = Join-Path $PSScriptRoot ('limit-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))

function Say($text) {
    $line = '{0:HH:mm:ss} {1}' -f (Get-Date), $text
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
function Get-Battery {
    try { Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus | Select-Object -First 1 } catch { $null }
}
function Status {
    $b = Get-Battery
    'SOC={0}% U={1} идёт_заряд={2} мощность={3} | задано: опции={4:X4} ток={5} U={6} | чип: опции={7:X4} ток={8} U={9}' -f `
        $ec.Read(0x0493), $b.Voltage, $b.Charging, $b.ChargeRate,
        $ec.Word(0x0580), $ec.Word(0x0584), $ec.Word(0x0586),
        $ec.Word(0x0590), $ec.Word(0x0594), $ec.Word(0x0596)
}
function Set-Inhibit([bool]$on) {
    $v = $ec.Read(0x0581)
    $new = if ($on) { $v -bor 1 } else { $v -band 0xFE }
    if ($new -ne $v) { $ec.Put(0x0581, $new) }
}

# Записывает значение, 30 с следит, возвращает ли EC своё, и при возврате пишет снова
function Probe($title, [scriptblock]$isOurs, [scriptblock]$apply) {
    Say "=== $title"
    Say (Status)
    & $apply
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $reverts = 0; $first = $null; $next = 5
    while ($sw.Elapsed.TotalSeconds -lt 30) {
        if (-not (& $isOurs)) {
            if ($null -eq $first) { $first = [int]$sw.ElapsedMilliseconds }
            $reverts++
            & $apply
        }
        if ($sw.Elapsed.TotalSeconds -ge $next) { Say (Status); $next += 5 }
        Start-Sleep -Milliseconds 20
    }
    Say "Итог: EC вернул своё $reverts раз; первый раз через $first мс"
}

try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E. Стоп.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { throw "Только для DNN20A V2.51, а здесь: $bios" }
    if ($ec.Read(0x0580) -ne 0x64 -or ($ec.Read(0x0581) -band 0xFE) -ne 0x5E) {
        throw ('Неожиданные опции контроллера {0:X4}. Ничего не меняю.' -f $ec.Word(0x0580))
    }

    if ($Test) {
        if (-not (Get-Battery).PowerOnline) { throw 'Подключите зарядку.' }
        try {
            Probe '1. Бит запрета заряда' { ($ec.Read(0x0581) -band 1) -eq 1 } { Set-Inhibit $true }
        } finally { Set-Inhibit $false }
        Start-Sleep 10; Say (Status)

        $oldCur = $ec.Word(0x0584)
        try {
            Probe '2. Ток заряда 0' { $ec.Word(0x0584) -eq 0 } { $ec.Put(0x0584, 0); $ec.Put(0x0585, 0) }
        } finally { $ec.Put(0x0585, $oldCur -band 0xFF); $ec.Put(0x0584, $oldCur -shr 8) }
        Start-Sleep 10; Say (Status)

        # 8300 = 0x206C; порядок байтов не даёт промежуточному значению превысить 8700
        try {
            Probe '3. Напряжение 8300' { $ec.Word(0x0586) -eq 8300 } { $ec.Put(0x0586, 0x20); $ec.Put(0x0587, 0x6C) }
        } finally { $ec.Put(0x0587, 0xFC); $ec.Put(0x0586, 0x21) }
        Start-Sleep 5; Say (Status)
        Say "Готово. Пришлите файл $log"
    }
    elseif ($Limit) {
        $hold = $false; $lastB = [datetime]::MinValue; $online = $true
        Say "Лимит $Limit %, возобновление с $Resume %. Ctrl+C - выход."
        try {
            while ($true) {
                if (((Get-Date) - $lastB).TotalSeconds -ge 3) {
                    $lastB = Get-Date
                    $b = Get-Battery
                    if ($b) { $online = $b.PowerOnline }
                    $soc = $ec.Read(0x0493)
                    $was = $hold
                    if ($soc -ge $Limit) { $hold = $true } elseif ($soc -le $Resume) { $hold = $false }
                    if ($was -and -not $hold -and $online) { Set-Inhibit $false }
                    if ($was -ne $hold) { Say (Status) }
                }
                if ($hold) { Set-Inhibit $true }
                Start-Sleep -Milliseconds 100
            }
        } finally {
            if ($hold -and $online) { Set-Inhibit $false }
            Say 'Лимит снят.'
        }
    }
    else { Say (Status) }
} finally {
    $ec.Close()
}
