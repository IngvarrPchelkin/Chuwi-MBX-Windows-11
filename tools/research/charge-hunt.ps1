<#
  MiniBook X (DNN20A V2.51): какая переменная в ОЗУ EC заставляет его самому прекратить заряд.
  Каждый кандидат 20 секунд удерживается в значении, которое было при полном заряде.
  Прошивка не меняется; полное выключение сбрасывает всё.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\charge-hunt.ps1

  Зарядка подключена, заряд ниже 90 %. PowerShell от администратора, PawnIO, LpcIO.bin рядом.
#>
#Requires -RunAsAdministrator
param([string]$Module = "$PSScriptRoot\LpcIO.bin")
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

public class MbHunt {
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

    static readonly int[] Allowed = { 0x0380, 0x03AE, 0x048C, 0x0493, 0x050F, 0x055E };
    public void Put(int addr, int val) {
        if (Array.IndexOf(Allowed, addr) < 0) throw new Exception("Запрещённая запись");
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
    }
    public int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }

    // Удерживает значения ms миллисекунд; возвращает минимальный и последний заданный EC ток
    public int[] Hold(int[] addr, int[] val, int ms) {
        System.Diagnostics.Stopwatch t = System.Diagnostics.Stopwatch.StartNew();
        int min = 0xFFFF, last = 0, zero = 0, total = 0, reverts = 0;
        while (t.ElapsedMilliseconds < ms) {
            for (int i = 0; i < addr.Length; i++)
                if (Read(addr[i]) != val[i]) { reverts++; Put(addr[i], val[i]); }
            last = Word(0x0584);
            if (last < min) min = last;
            if (last == 0) zero++;
            total++;
            Thread.Sleep(5);
        }
        return new int[] { min, last, zero * 100 / total, reverts };
    }
}
'@

$ec = New-Object MbHunt
$ec.Open([IO.File]::ReadAllBytes($Module))
$log = Join-Path $PSScriptRoot ('hunt-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
function Say($text) {
    $line = '{0:HH:mm:ss} {1}' -f (Get-Date), $text
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding UTF8
}
function Status {
    $b = $null
    try { $b = Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus | Select-Object -First 1 } catch { }
    'SOC={0} идёт_заряд={1} мощность={2} ток_задан={3} ток_чип={4} [380={5:X2} 3AE={6:X2} 48C={7:X2} 55E={8:X2}]' -f `
        $ec.Read(0x0493), $b.Charging, $b.ChargeRate, $ec.Word(0x0584), $ec.Word(0x0594),
        $ec.Read(0x0380), $ec.Read(0x03AE), $ec.Read(0x048C), $ec.Read(0x055E)
}
function Try-Candidate($title, [int[]]$addr, [int[]]$val) {
    Say "=== $title"
    Say (Status)
    $old = @($addr | ForEach-Object { $ec.Read($_) })
    try {
        foreach ($part in 1..2) {
            $r = $ec.Hold($addr, $val, 10000)
            Say ('мин.ток={0} в конце={1} нулевой ток {2}% времени, EC вернул своё {3} раз' -f $r[0], $r[1], $r[2], $r[3])
            Say (Status)
        }
    } finally {
        for ($i = 0; $i -lt $addr.Length; $i++) { $ec.Put($addr[$i], $old[$i]) }
    }
    Start-Sleep 10
}

try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E. Стоп.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { throw "Только для DNN20A V2.51, а здесь: $bios" }
    if ($ec.Word(0x0586) -ne 8700 -or $ec.Word(0x0584) -eq 0) {
        throw 'Нужно, чтобы сейчас шёл заряд (зарядка подключена, ниже 90 %).'
    }
    Try-Candidate 'A: процент 100'      @(0x0493, 0x050F) @(100, 100)
    Try-Candidate 'B: 048C=00'          @(0x048C) @(0)
    Try-Candidate 'C: 0380=01'          @(0x0380) @(1)
    Try-Candidate 'D: 03AE=01'          @(0x03AE) @(1)
    Try-Candidate 'E: 055E=01'          @(0x055E) @(1)
    Try-Candidate 'F: всё вместе'       @(0x0493, 0x050F, 0x048C, 0x0380, 0x03AE, 0x055E) @(100, 100, 0, 1, 1, 1)
    Say (Status)
    Say "Готово. Пришлите файл $log"
} finally {
    $ec.Close()
}
