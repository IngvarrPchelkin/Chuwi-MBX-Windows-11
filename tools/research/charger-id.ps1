<#
  MiniBook X: определить микросхему контроллера заряда. Настройки контроллера НЕ меняются.

  1) С зарядкой: снимки памяти EC и ещё одна попытка прочитать прошивку EC.
  2) Без зарядки (важно для безопасности): чтение регистров контроллера (шина B, адрес 0x09).

    powershell -NoProfile -ExecutionPolicy Bypass -File .\charger-id.ps1

  Нужно: PowerShell от администратора, PawnIO, LpcIO.bin рядом.
#>
#Requires -RunAsAdministrator
param([string]$Module = "$PSScriptRoot\LpcIO.bin")
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class MbId {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    [DllImport(Dll)] static extern int pawnio_close(IntPtr h);

    // SMBus, каналы A..F (IT5570E, таблица 7-14)
    static readonly int[] STA  = { 0x1C00,0x1C11,0x1C29,0x1C35,0x1CA0,0x1CB0 };
    static readonly int[] CTL  = { 0x1C01,0x1C12,0x1C2A,0x1C36,0x1CA1,0x1CB1 };
    static readonly int[] CMD  = { 0x1C02,0x1C13,0x1C2B,0x1C37,0x1CA2,0x1CB2 };
    static readonly int[] ADR  = { 0x1C03,0x1C14,0x1C2C,0x1C38,0x1CA3,0x1CB3 };
    static readonly int[] D0   = { 0x1C04,0x1C15,0x1C2D,0x1C39,0x1CA4,0x1CB4 };
    static readonly int[] D1   = { 0x1C05,0x1C16,0x1C2E,0x1C3A,0x1CA6,0x1CB6 };
    static readonly int[] CTL2 = { 0x1C10,0x1C21,0x1C32,0x1C3E,0x1CAA,0x1CBA };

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

    static bool Writable(int a) {
        if (a >= 0x103B && a <= 0x103E) return true;
        for (int c = 0; c < 6; c++)
            if (a == STA[c] || a == CTL[c] || a == CMD[c] || a == ADR[c] || a == D0[c] || a == D1[c]) return true;
        return false;
    }
    void Write(int addr, int val) {
        if (!Writable(addr)) throw new Exception("Запрещённая запись 0x" + addr.ToString("X4"));
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
    }

    public byte[] Block(int start, int length) {
        byte[] b = new byte[length];
        for (int i = 0; i < length; i++) b[i] = (byte)Read(start + i);
        return b;
    }

    // Чтение e-flash через ECINDAR/ECINDDR (даташит 6.4.4.9-6.4.4.13, ECINDAR3[7:6]=01b)
    public byte[] Flash(int length, int select) {
        byte[] b = new byte[length];
        int s0 = Read(0x103B), s1 = Read(0x103C), s2 = Read(0x103D), s3 = Read(0x103E);
        try {
            for (int p = 0; p < length; p += 256) {
                Lock();
                try {
                    Write(0x103E, select); Write(0x103D, p >> 16); Write(0x103C, p >> 8);
                    for (int i = 0; i < 256 && p + i < length; i++) {
                        Write(0x103B, i);
                        b[p + i] = (byte)Read(0x103F);
                    }
                } finally { Unlock(); }
                if (p % 16384 == 0) Console.WriteLine("  прошивка EC: {0} КБ", p / 1024);
            }
        } finally {
            Write(0x103B, s0); Write(0x103C, s1); Write(0x103D, s2); Write(0x103E, s3);
        }
        return b;
    }

    public bool ChannelEnabled(int c) { return (Read(CTL2[c]) & 1) != 0; }

    // Шина свободна: бит занятости снят и регистры не меняются 12 мс подряд
    bool Idle(int c) {
        Stopwatch total = Stopwatch.StartNew();
        Stopwatch calm = Stopwatch.StartNew();
        long last = -1;
        while (total.ElapsedMilliseconds < 500) {
            int sta = Read(STA[c]);
            long now = sta | (Read(ADR[c]) << 8) | (Read(CMD[c]) << 16);
            if (now != last || (sta & 1) != 0) { last = now; calm.Restart(); }
            else if (calm.ElapsedMilliseconds >= 12) {
                if (sta != 0) Write(STA[c], 0xFE);
                return true;
            }
        }
        return false;
    }

    // Только чтение с устройства (бит R/W всегда 1). Возвращает -1 при ошибке, -2 если шина занята.
    public int SmbRead(int c, int addr7, int reg, bool word) {
        if (!ChannelEnabled(c)) return -1;
        Lock();
        try {
            if (!Idle(c)) return -2;
            int oldAdr = Read(ADR[c]), oldCmd = Read(CMD[c]), oldCtl = Read(CTL[c]), old0 = Read(D0[c]), old1 = Read(D1[c]);
            Write(ADR[c], (addr7 << 1) | 1);
            Write(CMD[c], reg);
            Write(CTL[c], word ? 0x4C : 0x48);
            Stopwatch t = Stopwatch.StartNew();
            int sta = 0;
            while (t.ElapsedMilliseconds < 60) {
                sta = Read(STA[c]);
                if ((sta & 1) == 0 && (sta & 0x7E) != 0) break;
            }
            int result = -1;
            if ((sta & 1) == 0 && (sta & 0x02) != 0 && (sta & 0x7C) == 0) {
                result = Read(D0[c]);
                if (word) result |= Read(D1[c]) << 8;
            } else if ((sta & 1) != 0) {
                Write(CTL[c], 0x02); Thread.Sleep(2); Write(CTL[c], 0);
            }
            Write(STA[c], 0xFE);
            Write(D0[c], old0); Write(D1[c], old1); Write(ADR[c], oldAdr); Write(CMD[c], oldCmd); Write(CTL[c], oldCtl & 0xBD);
            Thread.Sleep(3);
            return result;
        } finally { Unlock(); }
    }

}
'@

$ec = New-Object MbId
$ec.Open([IO.File]::ReadAllBytes($Module))
$dir = Join-Path $PSScriptRoot ('id-{0:yyyyMMdd-HHmmss}' -f (Get-Date))
New-Item -ItemType Directory $dir | Out-Null
function Online { try { (Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus | Select-Object -First 1).PowerOnline } catch { $null } }

try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E. Стоп.' }

    Read-Host 'Подключите зарядку (заряд ниже 90 %, чтобы шёл ток) и нажмите Enter' | Out-Null
    Start-Sleep 15
    foreach ($i in 1..3) {
        Write-Host "Снимок памяти $i из 3"
        [IO.File]::WriteAllBytes("$dir\ram-charging-$i.bin", $ec.Block(0x0000, 0x1800))
        Start-Sleep 5
    }

    Write-Host 'Пробую прочитать прошивку EC вторым способом'
    $probe = $ec.Flash(256, 0)
    if (@($probe | Where-Object { $_ -ne 0xFF -and $_ -ne 0 }).Count -gt 16) {
        [IO.File]::WriteAllBytes("$dir\ec-flash.bin", $ec.Flash(0x20000, 0))
        Write-Host '  прочиталась' -ForegroundColor Green
    } else { Write-Host '  не читается' }

    Read-Host 'Теперь ОТКЛЮЧИТЕ зарядку и нажмите Enter' | Out-Null
    Start-Sleep 5
    if ((Online) -ne $false) { throw 'Зарядка всё ещё подключена. Чтение регистров не выполняю.' }

    $out = @()
    $failed = 0
    for ($reg = 0; $reg -le 0xFF; $reg++) {
        if ((Online) -ne $false) { $out += 'прервано: подключена зарядка'; break }
        $v = -2
        for ($n = 0; $n -lt 3 -and $v -eq -2; $n++) { $v = $ec.SmbRead(1, 0x09, $reg, $true) }
        if ($v -ge 0) { $out += ('{0:X2} = {1:X4}' -f $reg, $v); $failed = 0 }
        else { $out += ('{0:X2} = err{1}' -f $reg, $v); $failed++ }
        if ($failed -ge 40 -and $reg -lt 0x80) { $reg = 0x7F; $failed = 0 }
        if ($reg % 32 -eq 0) { Write-Host ('  регистр {0:X2}' -f $reg) }
    }
    $out | Set-Content "$dir\charger-regs.txt" -Encoding UTF8
    foreach ($k in 'FE =', 'FF =', '12 =', '15 =') { $out | Where-Object { $_.StartsWith($k) } | Write-Host }
} finally {
    $ec.Close()
    Compress-Archive -Path "$dir\*" -DestinationPath "$dir.zip" -Force
    Write-Host "Пришлите файл: $dir.zip" -ForegroundColor Green
}
