<#
  MiniBook X: расширенный сбор данных о EC (IT5570E) и PD-контроллере ANX7447.

  Что делает:
    1) Windows: ACPI-таблицы, данные батареи, список устройств, версии.
    2) Прошивка EC из встроенной флеш (чтение), два прохода со сравнением.
    3) Для каждого состояния (без зарядки / левый порт / правый порт):
       запись того, что меняется в момент переключения, и полный снимок памяти EC.
    4) Активное чтение регистров ANX7447 и поиск других устройств на SMBus.
       Только с согласия, отключается ключом -PassiveOnly.

  Что пишется в EC (других записей код не допускает):
    - 0x103B-0x103E: адрес читаемого байта флеш;
    - регистры запуска SMBus (только в активном режиме, только операции чтения).

  Нужно: PowerShell от администратора, PawnIO (https://pawnio.eu), LpcIO.bin рядом со скриптом.
  Перед запуском: закройте HWiNFO и подобные, сохраните документы.

    Set-ExecutionPolicy -Scope Process Bypass
    .\anx-deep-probe.ps1 -PassiveOnly     # первый прогон
    .\anx-deep-probe.ps1                  # второй прогон, с активным чтением ANX7447
#>
#Requires -RunAsAdministrator
param(
    [switch]$PassiveOnly,
    [switch]$SkipFirmware,
    [int]$WatchSec = 45,
    [string]$Module = "$PSScriptRoot\LpcIO.bin"
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public class MbEc {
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
            if (a == STA[c] || a == CTL[c] || a == CMD[c] || a == ADR[c]) return true;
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
    public byte[] Flash(int length) {
        byte[] b = new byte[length];
        int s0 = Read(0x103B), s1 = Read(0x103C), s2 = Read(0x103D), s3 = Read(0x103E);
        try {
            for (int p = 0; p < length; p += 256) {
                Lock();
                try {
                    Write(0x103E, 0x40); Write(0x103D, p >> 16); Write(0x103C, p >> 8);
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

    // Шина свободна: бит занятости снят и регистры не меняются 20 мс подряд
    bool Idle(int c) {
        Stopwatch total = Stopwatch.StartNew();
        Stopwatch calm = Stopwatch.StartNew();
        long last = -1;
        while (total.ElapsedMilliseconds < 500) {
            int sta = Read(STA[c]);
            long now = sta | (Read(ADR[c]) << 8) | (Read(CMD[c]) << 16);
            if (now != last || (sta & 1) != 0) { last = now; calm.Restart(); }
            else if (calm.ElapsedMilliseconds >= 20) {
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
            int oldAdr = Read(ADR[c]), oldCmd = Read(CMD[c]), oldCtl = Read(CTL[c]);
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
            Write(ADR[c], oldAdr); Write(CMD[c], oldCmd); Write(CTL[c], oldCtl & 0xBD);
            Thread.Sleep(3);
            return result;
        } finally { Unlock(); }
    }

    // Что EC сам отправляет по SMBus и какие байты памяти меняются
    public string Watch(int seconds, bool active) {
        StringBuilder log = new StringBuilder();
        Dictionary<string,int> seen = new Dictionary<string,int>();
        int[] hits = new int[0x1800];
        byte[] prev = Block(0, 0x1800);
        int lastPd = -5;
        Stopwatch t = Stopwatch.StartNew();
        while (t.Elapsed.TotalSeconds < seconds) {
            Stopwatch s = Stopwatch.StartNew();
            while (s.ElapsedMilliseconds < 700) {
                for (int c = 0; c < 6; c++) {
                    int a = Read(ADR[c]);
                    if (a == 0) continue;
                    string key = String.Format("ch{0} addr=0x{1:X2} {2} cmd=0x{3:X2} d0=0x{4:X2} d1=0x{5:X2} sta=0x{6:X2} ctl=0x{7:X2}",
                        "ABCDEF"[c], a >> 1, (a & 1) != 0 ? "RD" : "WR", Read(CMD[c]), Read(D0[c]), Read(D1[c]),
                        Read(STA[c]), Read(CTL[c]));
                    if (!seen.ContainsKey(key)) {
                        seen[key] = 0;
                        log.AppendFormat("{0,7:F2} SMB {1}\r\n", t.Elapsed.TotalSeconds, key);
                    }
                    seen[key]++;
                }
            }
            byte[] now = Block(0, 0x1800);
            for (int i = 0; i < now.Length; i++)
                if (now[i] != prev[i] && hits[i]++ < 40)
                    log.AppendFormat("{0,7:F2} RAM {1:X4} {2:X2}->{3:X2}\r\n", t.Elapsed.TotalSeconds, i, prev[i], now[i]);
            prev = now;
            if (active && t.Elapsed.TotalSeconds - lastPd >= 5) {
                lastPd = (int)t.Elapsed.TotalSeconds;
                log.AppendFormat("{0,7:F2} PD cc={1} power={2} vbus={3}\r\n", t.Elapsed.TotalSeconds,
                    SmbRead(0, 0x2B, 0x1D, false), SmbRead(0, 0x2B, 0x1E, false), SmbRead(0, 0x2B, 0x70, true));
            }
        }
        log.Append("--- итог SMBus ---\r\n");
        foreach (KeyValuePair<string,int> p in seen) log.AppendFormat("{0} n={1}\r\n", p.Key, p.Value);
        return log.ToString();
    }
}
'@

if (-not (Test-Path $Module)) { throw "Нет файла $Module" }
$dir = Join-Path $PSScriptRoot ('probe-{0:yyyyMMdd-HHmmss}' -f (Get-Date))
New-Item -ItemType Directory $dir | Out-Null
Start-Transcript -Path "$dir\transcript.txt" | Out-Null

function Save($name, $data) { $data | Out-File -FilePath "$dir\$name" -Encoding utf8 -Width 400 }
function Try-Step($name, [scriptblock]$block) {
    Write-Host "== $name" -ForegroundColor Cyan
    try { & $block } catch { Write-Warning "$name : $($_.Exception.Message)" }
}

function Get-BatteryText {
    $t = @()
    foreach ($c in 'BatteryStatus','BatteryStaticData','BatteryFullChargedCapacity','BatteryCycleCount','BatteryRuntime') {
        try { $t += "## $c"; $t += Get-CimInstance -Namespace root\wmi -ClassName $c | Format-List * | Out-String } catch { $t += 'нет' }
    }
    $t += Get-CimInstance Win32_Battery | Format-List * | Out-String
    $t
}

Try-Step 'Система' {
    Save 'system.txt' (@(
        Get-CimInstance Win32_BIOS | Format-List * | Out-String
        Get-CimInstance Win32_BaseBoard | Format-List * | Out-String
        Get-CimInstance Win32_OperatingSystem | Select-Object Caption, BuildNumber | Format-List | Out-String
        Get-PnpDevice -PresentOnly | Sort-Object Class, FriendlyName |
            Format-Table Status, Class, FriendlyName, InstanceId -AutoSize | Out-String -Width 400
    ))
    powercfg /batteryreport /output "$dir\battery-report.html" | Out-Null
}

Try-Step 'ACPI-таблицы' {
    New-Item -ItemType Directory "$dir\acpi" | Out-Null
    $n = 0
    Get-ChildItem HKLM:\HARDWARE\ACPI -Recurse | ForEach-Object {
        foreach ($v in $_.GetValueNames()) {
            $bytes = $_.GetValue($v)
            if ($bytes -is [byte[]]) {
                $table = ($_.Name -split '\\')[3]
                [IO.File]::WriteAllBytes("$dir\acpi\$table-$n.bin", $bytes); $n++
            }
        }
    }
    Write-Host "  сохранено таблиц: $n"
}

$ec = New-Object MbEc
try {
    $ec.Open([IO.File]::ReadAllBytes($Module))
    $id1 = $ec.Read(0x2000); $id2 = $ec.Read(0x2001)
    if ($id1 -ne 0x55 -or $id2 -ne 0x70) { throw ('Это не IT5570E: {0:X2} {1:X2}' -f $id1, $id2) }

    if (-not $SkipFirmware) {
        Try-Step 'Прошивка EC (несколько минут)' {
            $a = $ec.Flash(0x20000)
            [IO.File]::WriteAllBytes("$dir\ec-flash-pass1.bin", $a)
            $b = $ec.Flash(0x20000)
            [IO.File]::WriteAllBytes("$dir\ec-flash-pass2.bin", $b)
            $diff = 0; for ($i = 0; $i -lt $a.Length; $i++) { if ($a[$i] -ne $b[$i]) { $diff++ } }
            $head = ($a[0..79] | ForEach-Object { '{0:X2}' -f $_ }) -join ' '
            Save 'ec-flash-check.txt' @("различий между проходами: $diff", "начало: $head")
            Write-Host "  различий между проходами: $diff"
        }
    }

    Save 'smbus-config.txt' (0..5 | ForEach-Object { 'канал {0}: включён={1}' -f 'ABCDEF'[$_], $ec.ChannelEnabled($_) })

    $active = $false
    if (-not $PassiveOnly) {
        Write-Host @'

АКТИВНЫЙ РЕЖИМ. Скрипт сам запустит операции чтения на шине, которой пользуется EC.
Есть небольшой риск совпасть по времени с EC: может зависнуть клавиатура, перестать
определяться зарядка или батарея. Обычно помогает полное выключение (удерживать кнопку
питания 15 с) с отключённой зарядкой. Гарантий нет.
'@ -ForegroundColor Yellow
        if ((Read-Host 'Напишите ДА, чтобы продолжить') -eq 'ДА') {
            $vid = $ec.SmbRead(0, 0x2B, 0x00, $true); $prodId = $ec.SmbRead(0, 0x2B, 0x02, $true)
            Write-Host ('  ANX: VendorID={0:X4} ProductID={1:X4}' -f $vid, $prodId)
            if ($vid -eq 0x1F29) { $active = $true }
            else { Write-Warning 'Ответ не похож на Analogix, активное чтение отключено.' }
            Save 'anx-id.txt' ('vid={0:X4} pid={1:X4}' -f $vid, $prodId)
        }
    }

    $states = @(
        @('unplugged',  'ОТКЛЮЧИТЕ зарядку'),
        @('left-port',  'ПОДКЛЮЧИТЕ зарядку в ЛЕВЫЙ порт'),
        @('gap',        'ОТКЛЮЧИТЕ зарядку'),
        @('right-port', 'ПОДКЛЮЧИТЕ зарядку в ПРАВЫЙ порт')
    )
    foreach ($s in $states) {
        $name = $s[0]
        Try-Step "Состояние $name" {
            Read-Host "Нажмите Enter и сразу после этого: $($s[1])" | Out-Null
            Save "$name-watch.txt" ($ec.Watch($WatchSec, $active))
            Save "$name-battery.txt" (Get-BatteryText)
            [IO.File]::WriteAllBytes("$dir\$name-ram.bin", $ec.Block(0x0000, 0x1800))
            foreach ($base in 0x1100,0x1600,0x1800,0x1900,0x1E00,0x2000) {
                [IO.File]::WriteAllBytes(('{0}\{1}-reg{2:X4}.bin' -f $dir, $name, $base), $ec.Block($base, 0x100))
            }
            if ($active) {
                foreach ($addr in 0x2B,0x37) {
                    $lines = @()
                    for ($reg = 0; $reg -le 0xFF; $reg++) {
                        $v = $ec.SmbRead(0, $addr, $reg, $false)
                        $lines += ('{0:X2} = {1}' -f $reg, $(if ($v -ge 0) { '{0:X2}' -f $v } else { "err$v" }))
                    }
                    Save ('{0}-anx-{1:X2}.txt' -f $name, $addr) $lines
                }
                $words = foreach ($reg in 0x00,0x02,0x04,0x06,0x08,0x0A,0x10,0x12,0x70,0x72,0x74,0x76,0x78) {
                    'reg {0:X2} = {1:X4}' -f $reg, $ec.SmbRead(0, 0x2B, $reg, $true)
                }
                Save "$name-anx-words.txt" $words
            }
        }
    }

    if ($active) {
        Try-Step 'Поиск других устройств на SMBus (батарея, зарядка)' {
            $found = @()
            foreach ($c in 0..5) {
                if (-not $ec.ChannelEnabled($c)) { continue }
                for ($addr = 0x08; $addr -le 0x77; $addr++) {
                    $v = $ec.SmbRead($c, $addr, 0x00, $false)
                    if ($v -lt 0) { continue }
                    $label = 'канал {0} адрес 0x{1:X2}' -f 'ABCDEF'[$c], $addr
                    Write-Host "  найдено: $label"
                    $found += $label
                    # 0x0B = умная батарея, 0x09 = типичный SMBus-контроллер заряда
                    if ($addr -eq 0x0B -or $addr -eq 0x09) {
                        foreach ($reg in 0x00..0x3F + 0xFE, 0xFF) {
                            $w = $ec.SmbRead($c, $addr, $reg, $true)
                            if ($w -ge 0) { $found += ('   reg {0:X2} = {1:X4}' -f $reg, $w) }
                        }
                    }
                }
            }
            Save 'smbus-scan.txt' $found
        }
    }
} finally {
    $ec.Close()
    Stop-Transcript | Out-Null
    Compress-Archive -Path "$dir\*" -DestinationPath "$dir.zip" -Force
    Write-Host "`nГотово. Пришлите файл: $dir.zip" -ForegroundColor Green
}
