<#
  MiniBook X: проба паузы заряда через флаг EC 0x40 (ячейка XRAM 0x0440).

  Что делает: пишет в ячейку 0x0440 значение 0x02, несколько минут смотрит, остановится ли заряд,
  затем пишет 0x00 и смотрит, возобновится ли он. Других записей нет.
  Почему это может сработать: docs/13-ec-charge-pause.md.

  Запуск (PowerShell от администратора, из папки tools, значок в трее закрыт через «Выход»):
    powershell -NoProfile -ExecutionPolicy Bypass -File .\ec-pause-test.ps1

  Нужно: PawnIO, LpcIO.bin рядом, кабель воткнут, заряд 30–85 % и идёт заряд. Длится около 7 минут.
  Ноутбук во время пробы не должен уходить в сон: скрипт сам это запрещает до конца работы.
  Если что-то пошло не так: запустите скрипт с -Reset (только пишет 0x00 и проверяет).
  На ноутбуке ещё не запускался.
#>
#Requires -RunAsAdministrator
param(
    [string]$Module = "$PSScriptRoot\LpcIO.bin",
    [int]$Seconds = 300,       # сколько ждать остановки заряда (сторож микросхемы 140–210 с)
    [int]$ResumeSeconds = 90,  # сколько ждать возобновления после возврата
    [switch]$Reset,            # только вернуть флаг в 0x00
    [switch]$Force             # не останавливаться на другой версии EC
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

// Доступ к памяти EC через I2EC. Запись разрешена только в 0x0440 и только значения 0x00 и 0x02.
public class MbPause {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    [DllImport(Dll)] static extern int pawnio_close(IntPtr h);
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);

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
    public int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }

    public void SetFlag(int val) {
        if (val != 0x00 && val != 0x02) throw new Exception("Запрещённое значение 0x" + val.ToString("X2"));
        Lock();
        try { Point(0x0440); Cfg(0x2F, val); }
        finally { Unlock(); }
    }
}
'@

Add-Type -AssemblyName System.Windows.Forms

function OnAc { [Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Online' }
function Percent { $ec.Read(0x0723) }
function Flag { $ec.Read(0x0440) }
function Rate {
    try { (Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction Stop | Select-Object -First 1).ChargeRate }
    catch { -1 }
}
function State {
    # уставка тока, которую EC отправляет микросхеме, и ток, прочитанный обратно, мА
    '{0} %, флаг 0x{1:X2}, уставка {2} мА, ток {3} мА, Windows: {4} мВт' -f (Percent), (Flag), $ec.Word(0x0584), $ec.Word(0x0594), (Rate)
}
function Say([string]$t) {
    $line = (Get-Date -Format 'HH:mm:ss ') + $t
    Write-Host $line
    Add-Content $log $line -Encoding UTF8
}
function Restore {
    for ($i = 0; $i -lt 10; $i++) {
        $ec.SetFlag(0x00)
        Start-Sleep -Milliseconds 200
        if ((Flag) -eq 0) { return $true }
    }
    return $false
}

$log = Join-Path $PSScriptRoot ('ec-pause-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))
$ec = New-Object MbPause
$ec.Open([IO.File]::ReadAllBytes($Module))
$touched = $false
$restored = $false
# ES_CONTINUOUS | ES_SYSTEM_REQUIRED: не уходить в сон, пока скрипт работает
[void][MbPause]::SetThreadExecutionState([uint32]2147483649)
try {
    if ($ec.Read(0x2000) -ne 0x55 -or $ec.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E, проба отменена.' }

    if ($Reset) {
        $touched = $true
        if (Restore) { $restored = $true; Say 'флаг 0x40 = 0x00, заводское поведение' }
        return
    }

    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { Write-Warning "BIOS $bios, а адреса найдены для DNN20A V2.51." }
    $ver = '{0:X2}.{1:X2}' -f $ec.Read(0x0400), $ec.Read(0x0401)
    if ($ver -ne '00.12' -and -not $Force) {
        throw "Версия EC читается как $ver, ожидалось 00.12 (EC 0.18). Адреса могут не подходить, проба отменена. Пришлите это сообщение."
    }
    $m = $null
    if ([System.Threading.Mutex]::TryOpenExisting('Global\MiniBookChargeLimit', [ref]$m)) {
        $m.Dispose()
        throw 'Работает значок в трее. Закройте его через меню «Выход» и запустите пробу снова.'
    }
    if (-not (OnAc)) { throw 'Подключите зарядку.' }
    $start = Percent
    if ($start -lt 30 -or $start -gt 85) { throw "Нужен заряд 30–85 %, сейчас $start %." }
    if ((Flag) -ne 0) { throw ('Флаг 0x40 уже 0x{0:X2}, а должен быть 0x00. Запустите с -Reset и пришлите журнал.' -f (Flag)) }
    if ($ec.Word(0x0594) -eq 0) { throw 'Сейчас заряд не идёт (ток 0). Подождите минуту после подключения кабеля и повторите.' }

    Say "до пробы: BIOS $bios, EC $ver, $(State)"
    Write-Host "Будет записан флаг 0x40 = 0x02 на $Seconds с, затем возврат 0x00. Кабель не трогайте, крышку не закрывайте."
    $answer = ([string](Read-Host 'Напишите ДА (или y) и нажмите Enter')).Trim()
    if (@('да', 'da', 'y', 'yes') -notcontains $answer) {
        Write-Host "Проба не начата: получено «$answer». Ничего не менялось." -ForegroundColor Yellow
        return
    }

    # ---- проба: одна запись и наблюдение ----
    $touched = $true
    $ec.SetFlag(0x02)
    Say "запись 0x02: читается 0x$('{0:X2}' -f (Flag))"
    $t0 = Get-Date
    $stopped = $null
    while (((Get-Date) - $t0).TotalSeconds -lt $Seconds) {
        if (-not (OnAc)) { Say 'Windows видит отключение кабеля, заканчиваю'; break }
        if ((Flag) -ne 2) { Say ('EC сам сменил флаг на 0x{0:X2}, заканчиваю' -f (Flag)); break }
        $s = [int]((Get-Date) - $t0).TotalSeconds
        Say ("+{0} с: {1}" -f $s, (State))
        if ($null -eq $stopped -and $ec.Word(0x0594) -eq 0) { $stopped = $s; Say "ток заряда 0 через $s с" }
        Start-Sleep -Seconds 10
    }
    if ($null -eq $stopped) { Say 'за время пробы ток заряда до нуля не упал' }

    # ---- возврат и наблюдение за возобновлением ----
    $restored = Restore
    Say "возврат 0x00: $(if ($restored) {'выполнен'} else {'НЕ ВЫПОЛНЕН'})"
    $t1 = Get-Date
    while ($restored -and ((Get-Date) - $t1).TotalSeconds -lt $ResumeSeconds) {
        Start-Sleep -Seconds 10
        Say ("после возврата +{0} с: {1}" -f [int]((Get-Date) - $t1).TotalSeconds, (State))
    }
    Say "итог: процент $start -> $(Percent), остановка заряда: $(if ($null -ne $stopped) {"через $stopped с"} else {'нет'})"
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
# ---- возврат выполняется всегда, в том числе после ошибки и Ctrl+C ----
} finally {
    if ($touched -and -not $restored) {
        if (Restore) { Say 'флаг 0x40 возвращён в 0x00' }
        else { Write-Host 'НЕ УДАЛОСЬ вернуть флаг. Запустите скрипт с -Reset; если не поможет — выключите ноутбук и отключите зарядку на минуту.' -ForegroundColor Red }
    }
    if ($touched) { Write-Host "Пришлите файл: $log" -ForegroundColor Green }
    [void][MbPause]::SetThreadExecutionState([uint32]2147483648)
    $ec.Close()
}
