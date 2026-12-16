<#
  MiniBook X: проба разряда при подключённом кабеле (бит LEARN контроллера заряда BQ24715).
  Если работает, ноутбук с воткнутой зарядкой будет питаться от батареи, и лимитер сможет
  сам опускать заряд, например с 85 до 60 %.

  Меняется один бит одного регистра (0x12, бит 5). В конце он снимается.
  Если что-то пойдёт не так: выдерните кабель зарядки.

  Запускать, когда значок лимитера оранжевый (стоп заряда), кабель воткнут:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\learn-test.ps1

  Нужно: администратор, PawnIO, LpcIO.bin рядом. Длится около 5 минут.
#>
#Requires -RunAsAdministrator
param([string]$Module = "$PSScriptRoot\LpcIO.bin", [int]$Seconds = 300)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// Доступ к EC и SMBus. Писать можно только в служебные регистры SMBus-контроллера EC (см. Writable).
public class MbLearn {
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

    // Единственная запись в микросхему: регистр ChargeOption (0x12) контроллера 0x09
    public bool WriteOption(int value) {
        int c = 1;
        if (!ChannelEnabled(c)) return false;
        if ((value & 0xFF00) != 0x6400) throw new Exception("Неожиданное значение 0x" + value.ToString("X4"));
        Lock();
        try {
            if (!Idle(c)) return false;
            int oldAdr = Read(ADR[c]), oldCmd = Read(CMD[c]), oldCtl = Read(CTL[c]), old0 = Read(D0[c]), old1 = Read(D1[c]);
            Write(ADR[c], 0x09 << 1);
            Write(CMD[c], 0x12);
            Write(D0[c], value & 0xFF);
            Write(D1[c], value >> 8);
            Write(CTL[c], 0x4C);
            Stopwatch t = Stopwatch.StartNew();
            int sta = 0;
            while (t.ElapsedMilliseconds < 60) {
                sta = Read(STA[c]);
                if ((sta & 1) == 0 && (sta & 0x7E) != 0) break;
            }
            bool ok = (sta & 1) == 0 && (sta & 0x02) != 0 && (sta & 0x7C) == 0;
            if ((sta & 1) != 0) { Write(CTL[c], 0x02); Thread.Sleep(2); Write(CTL[c], 0); }
            Write(STA[c], 0xFE);
            Write(D0[c], old0); Write(D1[c], old1); Write(ADR[c], oldAdr); Write(CMD[c], oldCmd); Write(CTL[c], oldCtl & 0xBD);
            Thread.Sleep(3);
            return ok;
        } finally { Unlock(); }
    }
}
'@

Add-Type -AssemblyName System.Windows.Forms
function OnAc { [Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Online' }
function Percent { $ec.Read(0x0723) }
function Volt { $ec.Read(0x0491) -bor ($ec.Read(0x0492) -shl 8) }
function Option {
    $v = -2
    for ($i = 0; $i -lt 5 -and $v -lt 0; $i++) { $v = $ec.SmbRead(1, 0x09, 0x12, $true) }
    $v
}
function Say([string]$t) {
    $line = (Get-Date -Format 'HH:mm:ss ') + $t
    Write-Host $line
    Add-Content $log $line -Encoding UTF8
}

# ---- проверки перед записью: тот же EC и BIOS, кабель, заряд не идёт, нужный контроллер ----
$log = Join-Path $PSScriptRoot ('learn-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))
$ec = New-Object MbLearn
$ec.Open([IO.File]::ReadAllBytes($Module))
$touched = $false
try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { Write-Warning "BIOS $bios, а скрипт проверен на DNN20A V2.51. Возможны ошибки, которые не были учтены ранее." }
    if (-not (OnAc)) { throw 'Подключите зарядку.' }
    $start = Percent
    if ($start -lt 30) { throw "Нужно не меньше 30 %, сейчас $start %." }
    $current = ($ec.Read(0x0594) -shl 8) -bor $ec.Read(0x0595)
    if ($current -ne 0) { throw 'Сейчас идёт заряд. Дождитесь «стоп заряда» (поставьте лимит ниже текущего процента).' }
    $id = $ec.SmbRead(1, 0x09, 0xFF, $true)
    if ($id -ne 0x0010) { throw ('Не тот контроллер заряда: {0:X4}' -f $id) }
    $option = Option
    if (($option -band 0xFF00) -ne 0x6400) { throw ('Неожиданный регистр 0x12: {0:X4}' -f $option) }

    Write-Host 'Будет включён разряд при воткнутом кабеле. Во время пробы не трогайте зарядку без нужды.'
    $answer = ([string](Read-Host 'Напишите ДА (или y) и нажмите Enter')).Trim()
    if (@('да', 'da', 'y', 'yes') -notcontains $answer) {
        Write-Host "Проба не начата: получено «$answer». Ничего не менялось." -ForegroundColor Yellow
        return
    }

    $v0 = 0
    foreach ($i in 1..10) { $v0 += Volt; Start-Sleep 1 }
    $v0 = [int]($v0 / 10)
    Say "до пробы: $start %, $v0 мВ, регистр 0x12 = $('{0:X4}' -f $option)"

    # ---- проба: ставим бит LEARN и переписываем его, пока EC снимает ----
    $touched = $true
    $ok = $ec.WriteOption($option -bor 0x20)
    Say "запись бита LEARN: $ok, читается $('{0:X4}' -f (Option))"

    $rewrites = 0
    $end = (Get-Date).AddSeconds($Seconds)
    $next = Get-Date
    while ((Get-Date) -lt $end) {
        if (-not (OnAc)) { Say 'Windows видит отключение кабеля, заканчиваю'; break }
        $p = Percent
        if ($p -lt $start - 5 -or $p -lt 25) { Say "процент опустился до $p, заканчиваю"; break }
        $o = Option
        if ($o -ge 0 -and ($o -band 0x20) -eq 0 -and ($o -band 0xFF00) -eq 0x6400) {
            if ($ec.WriteOption($o -bor 0x20)) { $rewrites++ }
        }
        if ((Get-Date) -ge $next) {
            Say ('{0} %, {1} мВ, 0x12 = {2:X4}, перезаписей {3}' -f $p, (Volt), $o, $rewrites)
            $next = (Get-Date).AddSeconds(15)
        }
        Start-Sleep -Milliseconds 700
    }
    $p = Percent; $v = Volt
    Say "итог: процент $start -> $p, напряжение $v0 -> $v мВ, бит переписывали $rewrites раз"
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
# ---- откат выполняется всегда, в том числе после ошибки и Ctrl+C ----
} finally {
    if ($touched) {
        $done = $false
        for ($i = 0; $i -lt 20 -and -not $done; $i++) {
            $o = Option
            if ($o -ge 0 -and ($o -band 0x20) -eq 0) { $done = $true }
            elseif ($o -ge 0) { [void]$ec.WriteOption($o -band 0xFFDF) }
            Start-Sleep -Milliseconds 300
        }
        if ($done) { Say 'бит LEARN снят, зарядный контроллер в обычном режиме' }
        else { Write-Host 'НЕ УДАЛОСЬ снять бит. Выдерните кабель зарядки и выключите ноутбук.' -ForegroundColor Red }
        Write-Host "Пришлите файл: $log" -ForegroundColor Green
    }
    $ec.Close()
}
