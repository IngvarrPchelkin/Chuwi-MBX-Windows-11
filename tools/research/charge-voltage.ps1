<#
  MiniBook X (DNN20A, BIOS V2.51): напряжение окончания заряда вместо штатных 8700 мВ.

  EC хранит задание для контроллера заряда в своей памяти (0x0586-0x0587) и сам отправляет
  его по SMBus. Скрипт меняет только эти два байта. Это ОЗУ: после полного отключения
  питания EC всё возвращается к заводскому значению. Прошивка не меняется.
  Значения ниже 8100 и выше 8700 мВ запрещены в коде.

    .\charge-voltage.ps1                  # только показать состояние
    .\charge-voltage.ps1 -Test 8300       # проба на 5 минут, потом вернуть 8700
    .\charge-voltage.ps1 -Keep 8300       # держать постоянно (Ctrl+C вернёт 8700)
    .\charge-voltage.ps1 -Restore         # вернуть 8700

  Нужно: PowerShell от администратора, PawnIO, LpcIO.bin рядом. HWiNFO закройте.
#>
#Requires -RunAsAdministrator
param(
    [ValidateRange(8100,8700)][int]$Test,
    [ValidateRange(8100,8700)][int]$Keep,
    [switch]$Restore,
    [int]$TestSec = 300,
    [string]$Module = "$PSScriptRoot\LpcIO.bin"
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public class MbCharge {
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

    // Единственная запись: задание напряжения. Порядок байтов такой, чтобы
    // промежуточное значение никогда не превышало большего из старого и нового.
    public void SetVoltage(int mv) {
        if (mv < 8100 || mv > 8700) throw new Exception("Недопустимое напряжение " + mv);
        Lock();
        try {
            int old = Word(0x0586);
            if (mv < old) { Put(0x0586, mv >> 8); Put(0x0587, mv); }
            else          { Put(0x0587, mv);      Put(0x0586, mv >> 8); }
        } finally { Unlock(); }
    }
    void Put(int addr, int val) {
        if (addr != 0x0586 && addr != 0x0587) throw new Exception("Запрещённая запись");
        Point(addr); Cfg(0x2F, val & 0xFF);
    }
    public int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }
}
'@

$ec = New-Object MbCharge
$ec.Open([IO.File]::ReadAllBytes($Module))
$log = Join-Path $PSScriptRoot ('charge-{0:yyyyMMdd-HHmmss}.csv' -f (Get-Date))

function Get-State {
    $v = 0; $online = $null
    try {
        $b = Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus | Select-Object -First 1
        $v = $b.Voltage; $online = $b.PowerOnline
    } catch { }
    [pscustomobject]@{
        Time      = Get-Date -Format 'HH:mm:ss'
        Plugged   = $online
        SOC       = $ec.Read(0x0493)
        Battery_mV = $v
        Target_mV = $ec.Word(0x0586)
        Chip_mV   = $ec.Word(0x0596)   # что контроллер заряда ответил EC
        Current   = $ec.Word(0x0594)
    }
}

function Assert-Layout {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E. Стоп.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { throw "Проверено только для DNN20A V2.51, а здесь: $bios" }
    $t = $ec.Word(0x0586)
    if ($ec.Read(0x0580) -ne 0x64 -or $t -lt 8100 -or $t -gt 8700) {
        throw "Память EC выглядит не так, как ожидалось (задание $t). Ничего не меняю."
    }
}

try {
    Assert-Layout
    if ($Restore) { $ec.SetVoltage(8700); Start-Sleep 3; Get-State | Format-List; return }

    $mv = if ($Keep) { $Keep } else { $Test }
    if (-not $mv) { Get-State | Format-List; return }

    $reverts = 0
    $end = (Get-Date).AddSeconds($TestSec)
    try {
        $ec.SetVoltage($mv)
        while ($Keep -or (Get-Date) -lt $end) {
            Start-Sleep -Seconds 2
            $s = Get-State
            if ($s.Target_mV -ne $mv) {
                if ($s.Target_mV -lt 8100 -or $s.Target_mV -gt 8700) { throw "Неожиданное значение $($s.Target_mV)" }
                $reverts++
                $ec.SetVoltage($mv)
            }
            $s | Export-Csv -Path $log -Append -NoTypeInformation -Encoding UTF8
            Write-Host ('{0} заряд={1}% U={2} задание={3} чип={4} ток={5} перезаписей EC={6}' -f `
                $s.Time, $s.SOC, $s.Battery_mV, $s.Target_mV, $s.Chip_mV, $s.Current, $reverts)
        }
    } finally {
        $ec.SetVoltage(8700)
        Write-Host 'Возвращено 8700 мВ.'
        Write-Host "Лог: $log"
    }
} finally {
    $ec.Close()
}
