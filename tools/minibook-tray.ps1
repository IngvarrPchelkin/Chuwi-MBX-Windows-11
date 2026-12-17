<#
  Лимит заряда для CHUWI MiniBook X N150 (плата DNN20A, BIOS V2.51). Значок в трее.

  Пока нужен стоп, скрипт держит в ОЗУ EC "процент = 100": EC сам ставит ток заряда в 0.
  Настоящий остаток ёмкости возвращается в ячейку, которую читает Windows.
  Прошивка не меняется. После выхода из скрипта EC работает как обычно.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1             # запуск
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Install    # автозапуск
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Uninstall
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Stop       # попросить работающий значок выйти

  Сторож: задача планировщика раз в 5 минут запускает значок, если он аварийно завершился.
  После «Выход» из меню сторож молчит до следующего входа в Windows. Без сторожа: -Install -NoWatchdog.
  Обычная установка со всем нужным: setup.ps1.

  Во сне и при выключенном ноутбуке лимит не действует.
  Нужно: администратор, PawnIO, LpcIO.bin рядом со скриптом.
  Для лимитов мощности, температуры и ватт: ещё IntelMSR.bin из того же архива PawnIO.Modules.

  Как устроен файл: разделы помечены строками "===== N. ... =====".
  Что и куда пишется и как это откатить: docs/10-how-it-works.md
  Установка и удаление: docs/09-install.md
#>
#Requires -RunAsAdministrator
param(
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Stop,
    [switch]$NoWatchdog,
    [switch]$Task,            # служебный: запуск из планировщика, без лишних окон
    [switch]$FromLogon,       # служебный: запуск задачей «при входе»
    [switch]$FromWatchdog,    # служебный: запуск сторожем
    [string]$Module = "$PSScriptRoot\LpcIO.bin"
)
# =====  1. Автозапуск: задача планировщика "MiniBook charge limit"  =====
$ErrorActionPreference = 'Stop'
$taskName = 'MiniBook charge limit'                 # запуск при входе в Windows
$watchName = 'MiniBook charge limit watchdog'       # сторож: раз в 5 минут поднимает значок, если он упал
$mutexName = 'Global\MiniBookChargeLimit'          # занят, пока значок работает
$stopName = 'Global\MiniBookChargeLimitStop'       # сигнал «выйди сам и верни всё на место»
# Все файлы набора (настройки, журналы, метки) лежат в %LOCALAPPDATA%\MiniBook; старые файлы из корня переносятся сюда
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
foreach ($old in Get-ChildItem $env:LOCALAPPDATA -Filter 'minibook-*' -File -ErrorAction SilentlyContinue) {
    $new = Join-Path $dataDir $old.Name
    if (-not (Test-Path $new)) { Move-Item $old.FullName $new -ErrorAction SilentlyContinue }
}
$stopMark = Join-Path $dataDir 'minibook-limit.stopped'
$failMark = Join-Path $dataDir 'minibook-limit.failed'
# $true, если мьютекс освободился за отведённое время, то есть значок больше не работает
function Wait-Free([int]$ms) {
    $m = New-Object System.Threading.Mutex($false, $mutexName)
    try {
        try { $free = $m.WaitOne($ms) } catch [System.Threading.AbandonedMutexException] { $free = $true }
        if ($free) { $m.ReleaseMutex() }
        $free
    } finally { $m.Dispose() }
}
function Stop-Running {
    try {
        $e = [System.Threading.EventWaitHandle]::OpenExisting($stopName)
        [void]$e.Set(); $e.Dispose()
        if (Wait-Free 20000) { return $true }
    } catch { }        # значок не запущен или это старая версия без сигнала
    Stop-ScheduledTask -TaskName $watchName -ErrorAction SilentlyContinue
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Wait-Free 5000
}
function Test-Autostart {
    $t = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    [bool]($t -and $t.Actions[0].Arguments -like "*$PSCommandPath*")
}
# Две задачи: при входе (сбрасывает метку «вышли из меню») и сторож (метку уважает).
# Метка нужна, чтобы после «Выход» из меню сторож не возвращал значок до следующего входа в Windows.
function Register-Autostart([bool]$withWatchdog = $true) {
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $p = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -Priority 3
    # conhost --headless: окно консоли не создаётся совсем (с одним -WindowStyle Hidden оно на миг мигает синим); требует проверки
    $argBase = '--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Task' -f $PSCommandPath
    $a = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$argBase -FromLogon"
    $logon = New-ScheduledTaskTrigger -AtLogOn -User $user
    Register-ScheduledTask -TaskName $taskName -Action $a -Trigger $logon -Principal $p -Settings $s -Force | Out-Null
    Unregister-ScheduledTask -TaskName $watchName -Confirm:$false -ErrorAction SilentlyContinue
    if (-not $withWatchdog) { return }
    try {
        $a2 = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "$argBase -FromWatchdog"
        $every = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
        Register-ScheduledTask -TaskName $watchName -Action $a2 -Trigger $every -Principal $p -Settings $s -Force | Out-Null
    } catch { Write-Warning "Сторож не создался ($($_.Exception.Message)). Работает только запуск при входе." }
}
function Remove-Autostart {
    foreach ($n in $taskName, $watchName) { Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue }
}
if ($Stop) {
    if (Stop-Running) { Write-Host 'Значок остановлен.'; return }
    Write-Warning 'Значок не отвечает. Выйдите из него через меню.'; exit 1
}
if ($Uninstall) {
    if (-not (Stop-Running)) { Write-Warning 'Значок не отвечает. Выйдите из него через меню и повторите.'; exit 1 }
    Remove-Autostart
    Remove-Item $stopMark, $failMark -ErrorAction SilentlyContinue
    Write-Host 'Автозапуск удалён.'; return
}
if ($Install) {
    if (-not (Stop-Running)) { Write-Warning 'Значок не отвечает. Выйдите из него через меню и повторите.'; exit 1 }
    Remove-Item $stopMark, $failMark -ErrorAction SilentlyContinue
    Register-Autostart (-not $NoWatchdog)
    Start-ScheduledTask -TaskName $taskName
    Write-Host 'Автозапуск установлен, значок запущен. Папку со скриптом не перемещайте.'; return
}
# Метка «вышли из меню»: её ставит пункт «Выход», сбрасывает вход в Windows или ручной запуск, уважает сторож
if ($FromWatchdog) { if (Test-Path $stopMark) { return } }
else { Remove-Item $stopMark, $failMark -ErrorAction SilentlyContinue }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// Всё общение с EC (ITE IT5570E) идёт через подписанный модуль LpcIO и порты SuperIO 0x2E/0x2F.
// Разрешённые для записи адреса перечислены в Put, PutSmb и PutFan. Подробно: docs/10-how-it-works.md
public class MbEngine {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    [DllImport(Dll)] static extern int pawnio_close(IntPtr h);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("winmm.dll")] static extern int timeBeginPeriod(int ms);
    [DllImport("winmm.dll")] static extern int timeEndPeriod(int ms);
    [StructLayout(LayoutKind.Sequential)]
    struct PowerThrottle { public uint Version, ControlMask, StateMask; }
    [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr h, int cls, ref PowerThrottle info, int size);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    // Процесс управляет зарядом: при полной загрузке процессора он не должен голодать (иначе EC снимает удержание и заряд идёт до 100 %).
    // Высокий приоритет процесса и выключение режима экономии (EcoQoS). Задача планировщика по умолчанию стартует с пониженным приоритетом.
    public static string Boost() {
        string r;
        try { System.Diagnostics.Process.GetCurrentProcess().PriorityClass = System.Diagnostics.ProcessPriorityClass.High; r = "приоритет High"; }
        catch (Exception e) { r = "приоритет не изменён: " + e.Message; }
        try {
            PowerThrottle p = new PowerThrottle(); p.Version = 1; p.ControlMask = 1; p.StateMask = 0;   // 1 = EXECUTION_SPEED, 0 = не ограничивать
            r += SetProcessInformation(GetCurrentProcess(), 4, ref p, 12) ? ", режим экономии процесса выключен" : ", режим экономии выключить не удалось";
        } catch (Exception e) { r += ", режим экономии: " + e.Message; }
        return r;
    }
    long holdTick;
    public int Stalls; public long MaxStallMs;
    [StructLayout(LayoutKind.Sequential)]
    struct PowerStatus { public byte AcLine, Flag, Percent, Reserved; public int Life, Full; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus s);

    [DllImport("powrprof.dll")] static extern uint PowerSetActiveOverlayScheme(Guid scheme);
    [DllImport("powrprof.dll")] static extern uint PowerGetEffectiveOverlayScheme(out Guid scheme);
    public static uint SetOverlay(string guid) { return PowerSetActiveOverlayScheme(new Guid(guid)); }
    public static string GetOverlay() {
        Guid g;
        return PowerGetEffectiveOverlayScheme(out g) == 0 ? g.ToString() : "";
    }

    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
    // не даём уснуть (system) и погасить экран (screen)
    public static void Awake(bool screen, bool system) {
        SetThreadExecutionState(0x80000000u | (system ? 1u : 0u) | (screen ? 2u : 0u));
    }

    IntPtr h;
    Mutex mutex = new Mutex(false, @"Global\Access_ISABUS.HTP.Method");

    // порог начала заряда: 0 = на 5 % ниже лимита
    public volatile int Start_;
    // кулер: 0 авто, 1 не тише, 2 не громче, 3 постоянный %, 4 держать об/мин
    public volatile int FanMode, FanValue = 50;
    public volatile int FanRpm, FanPercent, TempCpu, TempBoard;
    public volatile bool FanHot;
    public volatile int[] Curve;          // кривая по температуре: пары (температура, процент) подряд
    public volatile int CurveOut;         // процент, который сейчас ставит кривая
    int curvePwm = -1, curveTemp;
    System.Diagnostics.Stopwatch curveClock = System.Diagnostics.Stopwatch.StartNew();
    static int CurvePercent(int[] c, int t) {
        int n = c.Length / 2;
        if (t <= c[0]) return c[1];
        for (int i = 1; i < n; i++) {
            if (t <= c[2 * i]) {
                int t0 = c[2 * i - 2], p0 = c[2 * i - 1], t1 = c[2 * i], p1 = c[2 * i + 1];
                return t1 == t0 ? p1 : p0 + (p1 - p0) * (t - t0) / (t1 - t0);
            }
        }
        return c[2 * n - 1];
    }
    int fanEc = -1, fanWritten = -1, rpmDuty = -1, rpmWanted;
    System.Diagnostics.Stopwatch rpmClock = System.Diagnostics.Stopwatch.StartNew();

    // ---- кулер: регистр ШИМ 0x1809, датчики и тахометр ----
    void PutFan(int duty) {
        // только этот регистр и только в пределах 30..72 %
        duty = Math.Max(0x4C, Math.Min(0xB8, duty));
        Lock();
        try { Point(0x1809); Cfg(0x2F, duty); }
        finally { Unlock(); }
    }
    // Тахометр: старший байт читаем до и после младшего, чтобы не поймать «разорванное» значение
    int ReadTach() {
        for (int k = 0; k < 3; k++) {
            int hi = Read(0x181F), lo = Read(0x181E), hi2 = Read(0x181F);
            if (hi == hi2) return (hi << 8) | lo;
        }
        return -1;
    }
    bool rpmSpike; int spikes, ecOverrides;
    void Sense() {
        TempCpu = Read(0x0470);
        TempBoard = Read(0x0415);
        int tach = ReadTach();
        if (tach >= 0) {
            int rpm = (tach == 0 || tach == 0xFFFF) ? 0 : 1875000 / tach;
            // одиночный скачок больше 30 % не принимаем сразу: если он настоящий, повторится на следующем замере
            if (FanRpm > 1000 && Math.Abs(rpm - FanRpm) > FanRpm * 3 / 10 && !rpmSpike) {
                rpmSpike = true;
                if (++spikes <= 30) Log("Кулер: скачок оборотов " + FanRpm + " -> " + rpm + ", ШИМ=" + Read(0x1809) + ", режим=" + FanMode);
            } else { rpmSpike = false; FanRpm = rpm; }
        }
        FanPercent = (Read(0x1809) * 100 + 127) / 255;
    }
    void FanRestore() {
        if (fanWritten < 0) return;
        // если уже тепло, оставляем максимум: EC сам снизит
        PutFan(TempCpu >= 60 || fanEc < 0x4C ? 0xB8 : fanEc);
        fanWritten = -1; rpmDuty = -1; FanHot = false;
    }
    void FanApply() {
        int mode = FanMode;
        if (mode == 0) { FanRestore(); return; }
        int cur = Read(0x1809);
        if (cur != fanWritten) {
            fanEc = cur;                         // это значение поставил сам EC
            if (fanWritten >= 0 && ++ecOverrides <= 30)
                Log("Кулер: EC изменил ШИМ " + fanWritten + " -> " + cur + " (режим " + mode + ", задано " + FanValue + ")");
        }
        int t = TempCpu;
        if (t >= 75 || t <= 0 || t > 110) FanHot = true;
        else if (t <= 65) FanHot = false;
        int target = Math.Max(0x4C, Math.Min(0xB8, FanValue * 255 / 100));
        if (mode == 4) {
            // подбираем ШИМ по тахометру, раз в полторы секунды
            if (rpmDuty < 0 || rpmWanted != FanValue) { rpmDuty = cur; rpmWanted = FanValue; }
            int err = FanValue - FanRpm;
            if (!FanHot && Math.Abs(err) > 150 && rpmClock.ElapsedMilliseconds >= 2000) {
                // далеко от цели шагаем крупно, рядом мелко: так обороты не раскачиваются
                int big = Math.Abs(err) > 600 ? 8 : 2;
                int step = Math.Max(-big, Math.Min(big, err / 150));
                if (step == 0) step = Math.Sign(err);
                rpmDuty = Math.Max(0x4C, Math.Min(0xB8, rpmDuty + step));
                rpmClock.Restart();
            }
            target = Math.Max(0x4C, Math.Min(0xB8, rpmDuty));
        } else rpmDuty = -1;
        if (mode == 5) {
            // по кривой: рост сразу, снижение не чаще раза в секунду и только когда температура ниже на 2 градуса (без раскачки)
            int[] c = Curve;
            if (c == null || c.Length < 4) { FanRestore(); return; }
            int want = Math.Max(0x4C, Math.Min(0xB8, (CurvePercent(c, t) * 255 + 50) / 100));
            if (curvePwm < 0) { curvePwm = cur; curveTemp = t; }
            if (want >= curvePwm) { if (want > curvePwm) curveTemp = t; curvePwm = want; }
            else if (t <= curveTemp - 2 && curveClock.ElapsedMilliseconds >= 1000) { curvePwm = Math.Max(want, curvePwm - 2); curveClock.Restart(); }
            target = curvePwm;
            CurveOut = (curvePwm * 100 + 127) / 255;
        } else curvePwm = -1;
        if (mode == 1) target = Math.Max(target, fanEc);
        else if (mode == 2) target = Math.Min(target, fanEc);
        if (FanHot) target = 0xB8;               // перегрев: всегда максимум
        if (cur != target) PutFan(target);
        fanWritten = target;
    }
    // пауза основного цикла: читаем датчики и держим обороты
    void Idle(int ms) {
        System.Diagnostics.Stopwatch w = System.Diagnostics.Stopwatch.StartNew();
        Sense();
        do {
            FanApply();
            Thread.Sleep(FanMode == 0 ? 200 : 50);
        } while (!stop && w.ElapsedMilliseconds < ms);
    }

    public void Open(byte[] module) {
        if (pawnio_open(out h) != 0) throw new Exception("PawnIO не открылся");
        if (pawnio_load(h, module, (IntPtr)module.Length) != 0) throw new Exception("LpcIO.bin не загрузился");
        Exec("ioctl_select_slot", new ulong[] { 1 }, 0);
    }
    public void Close() { pawnio_close(h); }

    // ---- доступ к EC: выбрать 16-битный адрес XRAM и прочитать или записать байт ----
    // Мьютекс Access_ISABUS.HTP.Method общий с HWiNFO и другими мониторами, чтобы не мешать друг другу.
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

    // Разрешены только эти четыре байта
    void Put(int addr, int val) {
        if (addr != 0x0493 && addr != 0x050F && addr != 0x048F && addr != 0x0490)
            throw new Exception("Запрещённая запись");
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
    }

    // ---- разряд от сети: бит LEARN контроллера заряда BQ24715 (SMBus EC, канал B, адрес 0x09)
    const int SmbSta = 0x1C11, SmbCtl = 0x1C12, SmbCmd = 0x1C13, SmbAdr = 0x1C14, SmbD0 = 0x1C15, SmbD1 = 0x1C16, SmbOn = 0x1C21;
    const int Normal = 0x645E, Learn = 0x647E;    // регистр 0x12: обычное значение и с битом LEARN

    public volatile bool AllowDischarge, Discharging;
    public volatile int DischargeUp = 2, DischargeDown = 3;     // разряд начинается при лимит+Up и идёт до лимит-Down
    System.Diagnostics.Stopwatch learnClock = System.Diagnostics.Stopwatch.StartNew();

    void PutSmb(int addr, int val) {
        if (addr != SmbSta && addr != SmbCtl && addr != SmbCmd && addr != SmbAdr && addr != SmbD0 && addr != SmbD1)
            throw new Exception("Запрещённая запись");
        Point(addr); Cfg(0x2F, val & 0xFF);
    }
    // ждём, пока EC не пользуется шиной
    bool SmbIdle() {
        System.Diagnostics.Stopwatch total = System.Diagnostics.Stopwatch.StartNew();
        System.Diagnostics.Stopwatch calm = System.Diagnostics.Stopwatch.StartNew();
        long last = -1;
        while (total.ElapsedMilliseconds < 200) {
            int sta = Read(SmbSta);
            long now = sta | (Read(SmbAdr) << 8) | (Read(SmbCmd) << 16);
            if (now != last || (sta & 1) != 0) { last = now; calm.Restart(); }
            else if (calm.ElapsedMilliseconds >= 12) { if (sta != 0) PutSmb(SmbSta, 0xFE); return true; }
        }
        return false;
    }
    // value < 0: чтение слова, иначе запись. Возвращает прочитанное (или 0 после записи), -1 при неудаче
    int Smb(int reg, int value) {
        if ((Read(SmbOn) & 1) == 0) return -1;
        Lock();
        try {
            if (!SmbIdle()) return -1;
            int oldAdr = Read(SmbAdr), oldCmd = Read(SmbCmd), oldCtl = Read(SmbCtl), old0 = Read(SmbD0), old1 = Read(SmbD1);
            PutSmb(SmbAdr, (0x09 << 1) | (value < 0 ? 1 : 0));
            PutSmb(SmbCmd, reg);
            if (value >= 0) { PutSmb(SmbD0, value & 0xFF); PutSmb(SmbD1, value >> 8); }
            PutSmb(SmbCtl, 0x4C);
            System.Diagnostics.Stopwatch t = System.Diagnostics.Stopwatch.StartNew();
            int sta = 0;
            while (t.ElapsedMilliseconds < 60) { sta = Read(SmbSta); if ((sta & 1) == 0 && (sta & 0x7E) != 0) break; }
            int result = -1;
            if ((sta & 1) == 0 && (sta & 0x02) != 0 && (sta & 0x7C) == 0)
                result = value < 0 ? (Read(SmbD0) | (Read(SmbD1) << 8)) : 0;
            else if ((sta & 1) != 0) { PutSmb(SmbCtl, 0x02); Thread.Sleep(2); PutSmb(SmbCtl, 0); }
            PutSmb(SmbSta, 0xFE);
            PutSmb(SmbD0, old0); PutSmb(SmbD1, old1); PutSmb(SmbAdr, oldAdr); PutSmb(SmbCmd, oldCmd); PutSmb(SmbCtl, oldCtl & 0xBD);
            return result;
        } finally { Unlock(); }
    }
    // EC снимает бит примерно раз в секунду, поэтому ставим его снова. Пишем только из известного состояния
    void DischargeStep() {
        if (learnClock.ElapsedMilliseconds < 300) return;
        learnClock.Restart();
        if (Smb(0x12, -1) == Normal) Smb(0x12, Learn);
    }
    void DischargeStop() {
        Discharging = false;
        for (int i = 0; i < 20; i++) {
            int v = Smb(0x12, -1);
            if (v == Normal) return;
            if (v == Learn) Smb(0x12, Normal);
            Thread.Sleep(100);
        }
        Log("Не удалось подтвердить снятие бита разряда; EC снимает его сам. Если разряд продолжается, выдерните кабель.");
    }

    // Команды из меню
    public volatile int Limit = 80;       // 0 = без лимита
    public volatile bool FullOnce;        // один раз зарядить до 100 %
    // Состояние для значка
    public volatile int Real = -1;
    public volatile bool Plugged, Holding;
    public volatile int Current;
    public volatile int Millivolts;
    public volatile string Error;

    public string LogFile;
    volatile bool stop;
    Thread worker;

    public void Log(string text) {
        try { File.AppendAllText(LogFile, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss ") + text + "\r\n", Encoding.UTF8); }
        catch (IOException) { }
    }
    bool OnAc() { PowerStatus s; return GetSystemPowerStatus(out s) && s.AcLine == 1; }
    int Word(int addr) { return (Read(addr) << 8) | Read(addr + 1); }
    string State() {
        PowerStatus s; GetSystemPowerStatus(out s);
        return String.Format("настоящий={0}% Windows={1}% ток_задан={2} ток_чип={3} [493={4} 50F={5} остаток={6}]",
            Read(0x0723), s.Percent, Word(0x0584), Word(0x0594), Read(0x0493), Read(0x050F),
            Read(0x048F) | (Read(0x0490) << 8));
    }

    public void Start() {
        worker = new Thread(Run);
        worker.IsBackground = true;
        worker.Start();
    }
    public void Stop() {
        stop = true;
        if (worker != null) worker.Join(8000);
        try { if (Discharging) DischargeStop(); } catch (Exception e) { Log("Разряд: " + e.Message); }
        try { Release(); } catch (Exception e) { Log("Не удалось вернуть значения: " + e.Message); }
        try { FanRestore(); } catch (Exception e) { Log("Не удалось вернуть кулер: " + e.Message); }
        pawnio_close(h);
    }

    // Держит "100 %" для EC и настоящий остаток для Windows
    int ticks, samples, leaks, asks;

    void Hold(int[] addr, int ms) {
        int full = Read(0x0488) | (Read(0x0489) << 8);
        if (full < 2000 || full > 4500) throw new Exception("Неожиданная полная ёмкость " + full);
        System.Diagnostics.Stopwatch t = System.Diagnostics.Stopwatch.StartNew();
        int real = Read(0x0723), i = 0;
        timeBeginPeriod(2);
        try {
            while (!stop && t.ElapsedMilliseconds < ms && OnAc()) {
                // провал по времени: если поток не получал процессор дольше 1,5 с, EC мог снять удержание и заряд мог идти
                long nowT = System.Diagnostics.Stopwatch.GetTimestamp();
                if (holdTick != 0) {
                    long gapMs = (nowT - holdTick) * 1000 / System.Diagnostics.Stopwatch.Frequency;
                    if (gapMs > 1500) {
                        Stalls++; if (gapMs > MaxStallMs) MaxStallMs = gapMs;
                        if (Stalls <= 5 || Stalls % 50 == 0) Log("Поток удержания не работал " + gapMs + " мс (процессор перегружен?), провалов " + Stalls + ": " + State());
                    }
                }
                holdTick = nowT;
                // каждый проход проверяем только две главные ячейки, остальное реже: меньше нагрузка на порт
                foreach (int a in addr) if (Read(a) != 100) Put(a, 100);
                if (++i % 16 == 0) real = Read(0x0723);
                if (i % 2 == 0 && real >= 1 && real < 100) {
                    int rc = full * real / 100;
                    if ((Read(0x048F) | (Read(0x0490) << 8)) != rc) { Put(0x048F, rc & 0xFF); Put(0x0490, rc >> 8); }
                }
                // замер: идёт ли заряд, пока мы его держим
                if (++ticks % 8 == 0) {
                    samples++;
                    // заряд считаем только если ток есть и в чипе (0x0594); одно лишь «задание» тока в регистре EC (0x0584)
                    // без тока в чипе заряда не даёт: так бывает сразу после перезагрузки или входа в разряд
                    int asked = Word(0x0584);
                    if (asked != 0 && Word(0x0594) != 0) { leaks++; if (leaks <= 5 || leaks % 100 == 0) Log("Заряд идёт при удержании (" + leaks + "): " + State()); }
                    else if (asked != 0) { asks++; if (asks <= 2 || asks % 500 == 0) Log("EC просит ток, но в чипе 0, заряда нет (" + asks + "): " + State()); }
                }
                if (ticks % 2 == 1) FanApply();      // чаще, чтобы перехватывать смену ШИМ со стороны EC
                if (Discharging) DischargeStep();
                Thread.Sleep(4);
            }
        } finally { timeEndPeriod(2); }
    }

    // ---- лимит заряда ----
    // Release: вернуть настоящие значения, когда удержание больше не нужно.
    // EC сам не всегда перечитывает подменённые ячейки, поэтому возвращаем настоящие значения
    void Release() {
        int real = Read(0x0723);
        if (real < 1 || real > 100) return;
        Put(0x050F, real);
        Put(0x0493, real);
        int full = Read(0x0488) | (Read(0x0489) << 8);
        if (full >= 2000 && full <= 4500) {
            int rc = full * real / 100;
            Put(0x048F, rc & 0xFF); Put(0x0490, rc >> 8);
        }
    }

    // ---- главный цикл (отдельный поток) ----
    // Решает, держать ли заряд (Holding), нужен ли разряд, и пишет лог.
    void Run() {
        Thread.CurrentThread.Priority = ThreadPriority.Highest;
        int lastLimit = -1, lastStart = -1, start = 0, charging = 0, failures = 0, lastFan = 0, lastValue = 0;
        bool cycle = false;              // идёт заряд от порога начала до лимита
        DateTime fanReport = DateTime.MaxValue;
        bool fullSeenAc = false, lastZero = false;
        DateTime next = DateTime.MinValue;
        int dischargeFrom = 0;
        DateTime dischargeSince = DateTime.MinValue;
        bool dischargeFailed = false;
        try { if (Smb(0x12, -1) == Learn) { Log("Бит разряда остался с прошлого запуска, снимаю"); DischargeStop(); } }
        catch (Exception e) { Log("Разряд: " + e.Message); }
        try { Release(); Log("Старт: " + State()); }   // на случай, если прошлый запуск прервали
        catch (Exception e) { Log("Ошибка при старте: " + e.Message); }
        while (!stop) {
            try {
                int real = Read(0x0723);
                if (real > 100) throw new Exception("Неожиданный процент " + real);
                if (real == 0 && Real != 0) Log("ВНИМАНИЕ: EC сообщает 0 %: " + State());
                if (real != 0 && lastZero) Log("Процент вернулся: " + State());
                lastZero = real == 0;
                Real = real;
                Plugged = OnAc();
                Current = Word(0x0594);
                Millivolts = Read(0x0491) | (Read(0x0492) << 8);

                // разовый режим "до 100 %" заканчивается, когда зарядку отключили
                if (FullOnce && Plugged) fullSeenAc = true;
                if (FullOnce && !Plugged && fullSeenAc) FullOnce = false;
                if (!FullOnce) fullSeenAc = false;

                int limit = FullOnce ? 0 : Limit;
                bool was = Holding;
                int from = Start_;
                if (limit != lastLimit || from != lastStart) { Holding = false; cycle = false; lastLimit = limit; lastStart = from; }
                if (!Plugged || limit == 0) { Holding = false; cycle = false; }
                else if (real >= Math.Min(limit + 1, 100)) { Holding = true; cycle = false; }
                else if (from == 0 || from > limit - 5) { if (real <= limit - 5) Holding = false; }
                else { if (real <= from) cycle = true; Holding = !cycle; }

                // разряд от сети: начинаем при лимит+DischargeUp и выше, заканчиваем на лимит-DischargeDown (ниже порога возобновления заряда лимит-5, чтобы заряд не включался заново)
                if (!Plugged) dischargeFailed = false;
                bool can = AllowDischarge && Plugged && limit > 0 && !dischargeFailed;
                int floor = Math.Max(limit - DischargeDown, 25);
                if (Discharging && (!can || real <= floor)) {
                    DischargeStop();
                    Log("Разряд закончен: " + State());
                } else if (!Discharging && can && real >= limit + DischargeUp && real > floor) {
                    if (Smb(0xFF, -1) == 0x0010 && Smb(0x12, -1) == Normal) {
                        Discharging = true; dischargeFrom = real; dischargeSince = DateTime.Now;
                        Log("Разряд от сети до " + floor + " %: " + State());
                    }
                }
                // если за 10 минут заряд не упал, значит не работает: прекращаем до отключения кабеля
                if (Discharging && (DateTime.Now - dischargeSince).TotalMinutes >= 10) {
                    if (real >= dischargeFrom - 1) { dischargeFailed = true; DischargeStop(); Log("Разряд не идёт, выключаю до переподключения кабеля"); }
                    else { dischargeFrom = real; dischargeSince = DateTime.Now; }
                }
                if (Discharging) Holding = true;

                if (FanMode != lastFan || FanValue != lastValue) { lastFan = FanMode; lastValue = FanValue; fanReport = DateTime.Now.AddSeconds(8); }
                if (DateTime.Now >= fanReport) {
                    fanReport = lastFan == 0 ? DateTime.MaxValue : DateTime.Now.AddMinutes(5);
                    Log("Кулер: режим=" + lastFan + " задано=" + lastValue + (lastFan == 5 ? " по кривой=" + CurveOut + "%" : "") + " в регистре=" + FanPercent + "% обороты=" + FanRpm + " темп=" + TempCpu + (FanHot ? " ПЕРЕГРЕВ, максимум" : ""));
                }
                if (was != Holding) {
                    if (!Holding) Release();
                    Log((Holding ? "СТОП заряда: " : "Заряд разрешён: ") + State());
                    start = real; charging = 0;
                }
                if (!Holding) { holdTick = 0; failures = 0; Error = null; Idle(1000); continue; }
                Sense();

                Hold(new int[] { 0x0493, 0x050F }, 1000);
                if (Discharging) start = Read(0x0723);   // процент и должен меняться

                // если "настоящий" процент поехал вслед за подменой, отпускаем и перечитываем
                if (Math.Abs(Read(0x0723) - start) > 5) {
                    Log("ВНИМАНИЕ: процент в 0723 изменился с " + start + ": " + State());
                    Release(); Thread.Sleep(3000); Holding = false; continue;
                }
                if (Word(0x0584) != 0) charging++; else charging = 0;
                if (charging == 5) Log("ВНИМАНИЕ: ток не нулевой при удержании: " + State());
                if (DateTime.Now >= next) {
                    Log(State() + (samples > 0 ? " заряд шёл в " + (100 * leaks / samples) + " % замеров (" + samples + ")": "") + (Stalls > 0 ? " провалов потока " + Stalls + ", максимум " + MaxStallMs + " мс" : ""));
                    samples = 0; leaks = 0;
                    next = DateTime.Now.AddMinutes(5);
                }
                failures = 0; Error = null;
            } catch (Exception e) {
                failures++;
                Error = e.Message;
                Holding = false; lastLimit = -1;
                Log("Ошибка " + failures + ": " + e.Message);
                try { if (Discharging) DischargeStop(); Release(); FanRestore(); } catch (Exception) { }
                for (int i = 0; i < 100 && !stop; i++) Thread.Sleep(100);
            }
        }
    }
}

// Датчики и лимиты мощности процессора через подписанный модуль IntelMSR
// PL1/PL2 (MSR 0x610), температура (0x1A2, 0x1B1), энергия (0x606, 0x611), андервольт (0x150).
public class MbCpu {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);

    IntPtr h;
    ulong lastEnergy;
    System.Diagnostics.Stopwatch clock;

    public void Open(byte[] module) {
        if (pawnio_open(out h) != 0) throw new Exception("PawnIO не открылся");
        if (pawnio_load(h, module, (IntPtr)module.Length) != 0) throw new Exception("IntelMSR.bin не загрузился");
    }
    ulong Get(uint msr) {
        ulong[] output = new ulong[1];
        IntPtr ret;
        int rc = pawnio_execute(h, "ioctl_read_msr", new ulong[] { msr }, (IntPtr)1, output, (IntPtr)1, out ret);
        if (rc != 0) throw new Exception("Чтение MSR 0x" + msr.ToString("X") + ": 0x" + rc.ToString("X8"));
        return output[0];
    }
    double PowerUnit() { return 1.0 / (1 << (int)(Get(0x606) & 0xF)); }
    public double Pl1() { return (Get(0x610) & 0x7FFF) * PowerUnit(); }
    public double Pl2() { return ((Get(0x610) >> 32) & 0x7FFF) * PowerUnit(); }
    public bool Locked() { return (Get(0x610) >> 63) != 0; }
    // меняются только поля мощности и биты включения
    public void SetLimits(double pl1, double pl2) {
        if (pl1 < 4 || pl1 > 35 || pl2 < pl1 || pl2 > 45) throw new Exception("Лимиты вне допустимых: PL1 4-35, PL2 от PL1 до 45 Вт");
        ulong v = Get(0x610);
        if ((v >> 63) != 0) throw new Exception("Регистр лимитов заблокирован прошивкой или другой программой (до перезагрузки)");
        double unit = PowerUnit();
        v = (v & ~0x7FFFUL) | (ulong)Math.Round(pl1 / unit) | (1UL << 15);
        v = (v & ~(0x7FFFUL << 32)) | ((ulong)Math.Round(pl2 / unit) << 32) | (1UL << 47);
        Set(0x610, v);
    }
    void Set(uint msr, ulong value) {
        ulong[] output = new ulong[1];
        IntPtr ret;
        int rc = pawnio_execute(h, "ioctl_write_msr", new ulong[] { msr, value }, (IntPtr)2, output, IntPtr.Zero, out ret);
        if (rc != 0) throw new Exception("Запись MSR 0x" + msr.ToString("X") + ": 0x" + rc.ToString("X8"));
    }
    // смещение напряжения: 0 = ядра, 2 = кэш; значения в мВ, только вниз
    public int Offset(int plane) {
        Set(0x150, 0x8000001000000000UL | ((ulong)plane << 40));
        ulong v = Get(0x150);
        if (((v >> 32) & 0xFF) != 0) throw new Exception("Процессор не отвечает на запрос напряжения, код " + ((v >> 32) & 0xFF));
        return (int)Math.Round(((int)(uint)v >> 21) / 1.024);
    }
    public void SetOffset(int plane, int mv) {
        if (mv > 0 || mv < -125) throw new Exception("Смещение только от -125 до 0 мВ");
        uint code = (uint)((int)Math.Round(mv * 1.024) << 21);
        Set(0x150, 0x8000001100000000UL | ((ulong)plane << 40) | code);
    }
    public int Temperature() {
        int tj = (int)((Get(0x1A2) >> 16) & 0xFF);
        return tj - (int)((Get(0x1B1) >> 16) & 0x7F);
    }
    // средняя мощность процессора с прошлого вызова, Вт (-1 на первом)
    public double Watts() {
        ulong e = Get(0x611) & 0xFFFFFFFF;
        double unit = 1.0 / (1 << (int)((Get(0x606) >> 8) & 0x1F));
        double watts = -1;
        if (clock != null && clock.Elapsed.TotalSeconds > 0.2)
            watts = ((e - lastEnergy) & 0xFFFFFFFF) * unit / clock.Elapsed.TotalSeconds;
        lastEnergy = e;
        clock = System.Diagnostics.Stopwatch.StartNew();
        return watts;
    }
}

// Настройки активной схемы питания напрямую, без запуска powercfg
// Только чтение. Изменения делает PowerShell командой powercfg.
public static class MbPower {
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr guid);
    [DllImport("powrprof.dll")] static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, out uint value);
    [DllImport("powrprof.dll")] static extern uint PowerReadDCValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, out uint value);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);

    public static string Scheme() {
        IntPtr p;
        if (PowerGetActiveScheme(IntPtr.Zero, out p) != 0) return "";
        Guid g = (Guid)Marshal.PtrToStructure(p, typeof(Guid));
        LocalFree(p);
        return g.ToString();
    }
    public static int Value(string sub, string setting, bool ac) {
        Guid scheme = new Guid(Scheme()), a = new Guid(sub), b = new Guid(setting);
        uint v;
        uint rc = ac ? PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref a, ref b, out v)
                     : PowerReadDCValueIndex(IntPtr.Zero, ref scheme, ref a, ref b, out v);
        return rc == 0 ? (int)v : -1;
    }
}

// Сон и пробуждение: события приходят из потока системы, поэтому только складываем их в очередь, разбирает PowerShell
public static class MbPowerWatch {
    public static System.Collections.Concurrent.ConcurrentQueue<object[]> Events = new System.Collections.Concurrent.ConcurrentQueue<object[]>();
    static bool started;
    public static void Start() {
        if (started) return;
        started = true;
        Microsoft.Win32.SystemEvents.PowerModeChanged += delegate(object s, Microsoft.Win32.PowerModeChangedEventArgs e) {
            Events.Enqueue(new object[] { DateTime.Now, e.Mode.ToString() });
        };
    }
}

public class MbCounters {
    [StructLayout(LayoutKind.Explicit)]
    public struct Value { [FieldOffset(0)] public uint Status; [FieldOffset(8)] public double Number; }
    [DllImport("pdh.dll")] static extern uint PdhOpenQuery(IntPtr source, IntPtr user, out IntPtr query);
    [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhAddEnglishCounterW(IntPtr query, string path, IntPtr user, out IntPtr counter);
    [DllImport("pdh.dll")] static extern uint PdhCollectQueryData(IntPtr query);
    [DllImport("pdh.dll")] static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, IntPtr type, out Value value);

    IntPtr query, perf, load;

    public MbCounters() {
        PdhOpenQuery(IntPtr.Zero, IntPtr.Zero, out query);
        PdhAddEnglishCounterW(query, @"\Processor Information(_Total)\% Processor Performance", IntPtr.Zero, out perf);
        PdhAddEnglishCounterW(query, @"\Processor Information(_Total)\% Processor Time", IntPtr.Zero, out load);
        PdhCollectQueryData(query);
    }
    double Get(IntPtr counter) {
        Value v;
        return PdhGetFormattedCounterValue(counter, 0x200 | 0x8000, IntPtr.Zero, out v) == 0 ? v.Number : -1;
    }
    // [производительность % от базовой, загрузка %] с прошлого вызова
    public double[] Read() {
        PdhCollectQueryData(query);
        return new double[] { Get(perf), Get(load) };
    }
}

// Частота обновления основного экрана
public class MbScreen {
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

    static DevMode Empty() {
        DevMode dm = new DevMode();
        dm.Size = (ushort)Marshal.SizeOf(typeof(DevMode));
        return dm;
    }
    public static int Current() {
        DevMode dm = Empty();
        return EnumDisplaySettingsW(null, -1, ref dm) ? (int)dm.Frequency : 0;
    }
    public static int[] Rates() {
        DevMode now = Empty();
        System.Collections.Generic.List<int> list = new System.Collections.Generic.List<int>();
        if (!EnumDisplaySettingsW(null, -1, ref now)) return list.ToArray();
        DevMode dm = Empty();
        for (int i = 0; EnumDisplaySettingsW(null, i, ref dm); i++) {
            if (dm.PelsWidth == now.PelsWidth && dm.PelsHeight == now.PelsHeight && !list.Contains((int)dm.Frequency))
                list.Add((int)dm.Frequency);
        }
        list.Sort();
        return list.ToArray();
    }
    public static bool Set(int hz) {
        DevMode dm = Empty();
        if (!EnumDisplaySettingsW(null, -1, ref dm)) return false;
        if (dm.Frequency == hz) return true;
        dm.Frequency = (uint)hz;
        dm.Fields = 0x400000 | 0x80000 | 0x100000;   // частота и разрешение, поворот не трогаем
        return ChangeDisplaySettingsExW(null, ref dm, IntPtr.Zero, 1, IntPtr.Zero) == 0;
    }
}
'@

[void][MbEngine]::SetProcessDPIAware()   # чтобы значок рисовался в настоящих пикселях

# =====  3. Запуск: проверки и загрузка настроек  =====
# Другой BIOS: только предупреждение (один раз на версию). Другой чип EC: один раз спрашиваем подтверждение, потому что запись в чужой EC опасна.
$single = New-Object System.Threading.Mutex($false, $mutexName)
try { $mine = $single.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
if (-not $mine) {
    if (-not $Task) { [void][Windows.Forms.MessageBox]::Show('Лимитер уже запущен. Закройте прежний.', 'MiniBook') }
    return
}
$stopEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, $stopName)
[void]$stopEvent.Reset()

$cfg = Join-Path $dataDir 'minibook-limit.json'
$engine = New-Object MbEngine
$engine.LogFile = Join-Path $dataDir 'minibook-limit.log'
$engine.Log('Приоритет: ' + [MbEngine]::Boost())
# чтобы журнал не рос бесконечно: больше 2 МБ переносим в .old
if ((Test-Path $engine.LogFile) -and (Get-Item $engine.LogFile).Length -gt 2097152) {
    Move-Item $engine.LogFile "$($engine.LogFile).old" -Force -ErrorAction SilentlyContinue
}
try {
    $engine.Open([IO.File]::ReadAllBytes($Module))
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    $ecMark = Join-Path $dataDir 'minibook-ec-confirmed.txt'
    if ($engine.Read(0x2000) -ne 0x55 -or $engine.Read(0x2001) -ne 0x70) {
        $engine.Log('Чип EC не IT5570E')
        if (-not (Test-Path $ecMark)) {
            $ans = [Windows.Forms.MessageBox]::Show("Чип EC не IT5570E: карта регистров может не подойти, запись в чужой EC опасна.`n`nВсё равно запустить? (на ваш риск)", 'MiniBook: предупреждение', 'YesNo', 'Warning', 'Button2')
            if ($ans -ne 'Yes') { throw 'Запуск отменён: чип EC не IT5570E.' }
            Set-Content $ecMark (Get-Date).ToString('s')
        }
    }
    if ($bios -ne 'DNN20A V2.51') {
        $engine.Log("Предупреждение: BIOS $bios, проверено на DNN20A V2.51")
        $biosMark = Join-Path $dataDir 'minibook-bios-warned.txt'
        if (-not ((Test-Path $biosMark) -and ((Get-Content $biosMark -ErrorAction SilentlyContinue) -eq $bios))) {
            Set-Content $biosMark $bios
            [void][Windows.Forms.MessageBox]::Show("BIOS $bios, а скрипт проверен на DNN20A V2.51. Возможны ошибки, которые не были учтены ранее. Значок продолжит работу.", 'MiniBook: предупреждение')
        }
    }
} catch {
    $engine.Log("Не запустился: $($_.Exception.Message)")
    # сторож повторяет попытки, поэтому окно показываем один раз за вход
    if (-not ($FromWatchdog -and (Test-Path $failMark))) {
        Set-Content $failMark (Get-Date).ToString('s')
        [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'MiniBook: лимит не запущен')
    }
    return
}
Remove-Item $failMark -ErrorAction SilentlyContinue
$st = @{ Limit = 80; Start = 0; Icon = 'ring'; HzAc = 0; HzDc = 0; BrightDc = 0; Pl1 = 0; Pl2 = 0
    Hud = $false; HudX = 40; HudY = 40; Calib = 0; HzSplit = $false; HzOne = 0; StayAwake = $false
    FanMode = 0; FanValue = 50; HudFields = 'temp,power,freq,fan,battery'; ChartFields = 'temp,power,rpm,battery'
    Profiles = @(); LidBefore = -1; Discharge = $true; DischargeUp = 2; DischargeDown = 3; FanCurve = $null; Uv = 0; UvStart = $false; FanProfiles = $null; FanCurveName = '' }
if (Test-Path $cfg) {
    try {
        $json = Get-Content $cfg -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in @($st.Keys)) { if ($null -ne $json.$k) { $st[$k] = $json.$k } }
        if ($null -eq $json.HzSplit -and ($st.HzAc -or $st.HzDc)) { $st.HzSplit = $true }
    } catch { }
}
# кривая кулера: процент ШИМ -> обороты, копится сама из замеров (см. Step-Sensors) и кнопкой «Измерить» в окне кулера
$script:fanCurve = @{}
if ($st.FanCurve -is [pscustomobject]) {
    foreach ($fp in $st.FanCurve.PSObject.Properties) { try { $script:fanCurve[[int]$fp.Name] = [int]$fp.Value } catch { } }
}
$script:fanCurveDirty = $false
# стартовые кривые кулера (значения ориентировочные, не измерялись: подправьте под себя в редакторе)
if (-not @($st.FanProfiles | Where-Object { $_ }).Count) {
    $st.FanProfiles = @(
        @{ Name = 'Тихий'; Points = @(@{ T = 40; P = 30 }, @{ T = 55; P = 30 }, @{ T = 65; P = 40 }, @{ T = 75; P = 55 }, @{ T = 85; P = 72 }) },
        @{ Name = 'Баланс'; Points = @(@{ T = 40; P = 30 }, @{ T = 50; P = 35 }, @{ T = 60; P = 45 }, @{ T = 70; P = 60 }, @{ T = 80; P = 72 }) },
        @{ Name = 'Холодный'; Points = @(@{ T = 35; P = 40 }, @{ T = 50; P = 50 }, @{ T = 60; P = 60 }, @{ T = 70; P = 72 }) })
}
if ([int]$st.Limit -eq 0 -or ([int]$st.Limit -ge 30 -and [int]$st.Limit -le 99)) { $engine.Limit = [int]$st.Limit }
$engine.Start_ = [int]$st.Start
$engine.FanValue = [int]$st.FanValue
$engine.FanMode = [int]$st.FanMode
$engine.AllowDischarge = [bool]$st.Discharge
$engine.DischargeUp = [Math]::Max(1, [Math]::Min(10, [int]$st.DischargeUp))
$engine.DischargeDown = [Math]::Max(1, [Math]::Min(4, [int]$st.DischargeDown))     # не глубже 4: на лимит-5 заряд возобновляется
# частоты, которых больше нет в списке драйвера (например, после смены EDID в CRU), сбрасываем
$validHz = @([MbScreen]::Rates())
if ($validHz.Count) {
    foreach ($k in 'HzOne', 'HzAc', 'HzDc') {
        if ([int]$st[$k] -and $validHz -notcontains [int]$st[$k]) { $engine.Log("Частоты $($st[$k]) Гц ($k) нет в списке драйвера, сброшена"); $st[$k] = 0 }
    }
}
if (@('digits', 'bar', 'ring', 'cell', 'plate', 'pie') -notcontains $st.Icon) { $st.Icon = 'ring' }
$st.Profiles = @($st.Profiles | Where-Object { $_ })

# IntelMSR.bin нужен только для мощности, температуры и лимитов; без него остальное работает
$cpu = $null
$msrModule = Join-Path $PSScriptRoot 'IntelMSR.bin'
$script:stock = $null
if (Test-Path $msrModule) {
    try {
        $cpu = New-Object MbCpu
        $cpu.Open([IO.File]::ReadAllBytes($msrModule))
        $script:stock = @($cpu.Pl1(), $cpu.Pl2())
        $engine.Log(('Лимиты мощности при запуске: PL1={0} PL2={1} Вт, блокировка={2}' -f $script:stock[0], $script:stock[1], $cpu.Locked()))
    } catch { $engine.Log("IntelMSR: $($_.Exception.Message)"); $cpu = $null }
}

$icon = New-Object Windows.Forms.NotifyIcon
$menu = New-Object Windows.Forms.ContextMenuStrip
$history = Join-Path $dataDir 'minibook-runtime.csv'
$script:test = $null
$script:window = $null

# =====  4. Меню значка: заряд  =====
# Настройки значка хранятся в %LOCALAPPDATA%\MiniBook\minibook-limit.json
function Save-Settings {
    $st.Limit = $engine.Limit; $st.Start = $engine.Start_
    $curveOut = [ordered]@{}
    foreach ($k in ($script:fanCurve.Keys | Sort-Object)) { $curveOut[[string]$k] = $script:fanCurve[$k] }
    $st.FanCurve = $curveOut
    $st | ConvertTo-Json -Depth 5 | Set-Content $cfg -Encoding UTF8
}
function Set-Limit([int]$value) {
    $engine.FullOnce = $false
    $st.Calib = 0
    $engine.Limit = $value
    Save-Settings
}
function Ask-Number([string]$prompt, [int]$min, [int]$max, [string]$now) {
    $text = [Microsoft.VisualBasic.Interaction]::InputBox("$prompt (от $min до $max):", 'MiniBook', $now)
    $value = 0
    if ([int]::TryParse($text, [ref]$value) -and $value -ge $min -and $value -le $max) { return $value }
    if ($text) { [void][Windows.Forms.MessageBox]::Show("Нужно число от $min до $max.", 'MiniBook') }
    return $null
}
function Add-Item($owner, [string]$text, $tag, [scriptblock]$click) {
    $item = New-Object Windows.Forms.ToolStripMenuItem $text
    $item.Tag = $tag
    if ($click) { $item.add_Click($click) }
    [void]$owner.Add($item)
    $item
}

$chargeMenu = Add-Item $menu.Items 'Заряд батареи' $null $null
$limits = @()
foreach ($v in 60, 70, 80, 90, 0) {
    $text = if ($v) { "Лимит $v %" } else { 'Без лимита (всегда до 100 %)' }
    $limits += Add-Item $chargeMenu.DropDownItems $text $v { param($sender, $e) Set-Limit ([int]$sender.Tag) }
}
$ownLimit = Add-Item $chargeMenu.DropDownItems 'Свой лимит...' $null {
    $value = Ask-Number 'Лимит заряда, %' 30 99 $(if ($engine.Limit) { $engine.Limit } else { 80 })
    if ($null -ne $value) { Set-Limit $value }
}
[void]$chargeMenu.DropDownItems.Add('-')
$startMenu = Add-Item $chargeMenu.DropDownItems 'Начинать заряд при...' $null $null
$starts = @()
foreach ($v in 0, 40, 50, 60, 70) {
    $text = if ($v) { "$v % и ниже" } else { 'На 5 % ниже лимита (обычный режим)' }
    $starts += Add-Item $startMenu.DropDownItems $text $v { param($sender, $e) $engine.Start_ = [int]$sender.Tag; Save-Settings }
}
[void](Add-Item $startMenu.DropDownItems 'Другое значение...' $null {
    $value = Ask-Number 'Начинать заряд при, % (минимум на 5 % ниже лимита)' 20 94 '40'
    if ($null -ne $value) { $engine.Start_ = $value; Save-Settings }
})
$once = Add-Item $chargeMenu.DropDownItems 'Зарядить до 100 % один раз' $null { $engine.FullOnce = -not $engine.FullOnce }
# действие крышки от сети: на время «не засыпать» ставим «ничего», потом возвращаем прежнее
function Set-LidAc([int]$value) {
    $ErrorActionPreference = 'Continue'
    $scheme = Get-Scheme
    powercfg /setacvalueindex $scheme SUB_BUTTONS LIDACTION $value 2>&1 | Out-Null
    powercfg /setactive $scheme
}
function Set-Stay([bool]$on) {
    if ($on) {
        if ([int]$st.LidBefore -lt 0) {
            $st.LidBefore = [MbPower]::Value('4f971e89-eebd-4455-a8de-9e59040e7347', '5ca83367-6e45-459f-a27b-476b1d01c936', $true)
        }
        Set-LidAc 0
    } elseif ([int]$st.LidBefore -ge 0) {
        Set-LidAc ([int]$st.LidBefore)
        $st.LidBefore = -1
    }
}
$stayItem = Add-Item $chargeMenu.DropDownItems 'От сети не засыпать, в том числе с закрытой крышкой' $null {
    $st.StayAwake = -not $st.StayAwake
    Set-Stay $st.StayAwake
    Save-Settings
    if ($st.StayAwake) {
        $icon.ShowBalloonTip(10000, 'MiniBook', 'На зарядке ноутбук не уснёт, и лимит будет действовать. Не убирайте его в сумку включённым.', 'Info')
    }
}
$dischargeItem = Add-Item $chargeMenu.DropDownItems 'Выше лимита: разряжать от сети' $null {
    $st.Discharge = -not $st.Discharge; $engine.AllowDischarge = $st.Discharge; Save-Settings
}
[void]$chargeMenu.DropDownItems.Add('-')
[void](Add-Item $chargeMenu.DropDownItems 'Батарея и тест автономности...' $null { Show-Battery })
[void](Add-Item $chargeMenu.DropDownItems 'Журнал питания: сон, выключение, расход за ночь...' $null { Show-PowerLog })
$calibItem = Add-Item $chargeMenu.DropDownItems 'Калибровка батареи...' $null {
    if ($st.Calib) { $st.Calib = 0; $engine.FullOnce = $false; Save-Settings; return }
    $answer = [Windows.Forms.MessageBox]::Show(
        "Полный цикл в 3 шага, займёт несколько часов:`n1. заряд до 100 %;`n2. вы отключаете кабель и разряжаете до 7 %;`n3. подключаете и заряжаете до 100 % без перерыва.`n`nОн может уточнить показания процента. Ёмкость не восстанавливает и износ не показывает. Чаще раза в 2-3 месяца не нужен.`n`nНачать?",
        'MiniBook: калибровка', 'YesNo', 'Question')
    if ($answer -eq 'Yes') { $st.Calib = 1; $engine.FullOnce = $true; Save-Settings }
}

# =====  5. Меню: производительность (меняет активную схему электропитания)  =====
# Режим работы: сразу задаёт и ползунок «Режим питания», и предел частоты в схеме «Сбалансированная»
$presets = @(
    @{ Name = 'Тихий (0,8 ГГц)'; Max = 99; Min = 5; MHz = 800; Boost = 0; Epp = 80; Overlay = '961cc777-2547-4f9d-8174-7d86181b8a7a' },
    @{ Name = 'Сбалансированный (буст по необходимости)'; Max = 100; Min = 5; MHz = 0; Boost = 2; Epp = 50; Overlay = '00000000-0000-0000-0000-000000000000' },
    @{ Name = 'Производительный (всегда максимум)'; Max = 100; Min = 100; MHz = 0; Boost = 2; Epp = 0; Overlay = 'ded574b5-45a0-4f42-8737-46345c09c238' })
function Get-Scheme { [MbPower]::Scheme() }
# значение настройки в активной схеме: для сети или для батареи
$guids = @{ PROCTHROTTLEMAX = 'bc5038f7-23e0-4960-96da-33abaf5935ec'; PROCTHROTTLEMIN = '893dee8e-2bef-41e0-89c6-b55d0929964c'
    PROCFREQMAX = '75b0ae3f-bce0-45a7-8c89-c9611c25e100'; PERFBOOSTMODE = 'be337238-0d82-4146-a960-4f3749d470c7'
    PERFEPP = '36687f9e-e3a5-4dbf-b1dc-15eb381c6863'; CPMAXCORES = 'ea062031-0e34-4ff1-9b6d-eb1059334028' }
function Get-Setting([string]$name) {
    [MbPower]::Value('54533251-82be-4824-96c1-47b60b740d00', $guids[$name], [bool]$engine.Plugged)
}
function Set-Preset($p) {
    $ErrorActionPreference = 'Continue'   # не всякая настройка есть в любой схеме
    $scheme = Get-Scheme
    $values = @{ PROCTHROTTLEMAX = $p.Max; PROCTHROTTLEMIN = $p.Min; PROCFREQMAX = $p.MHz; PERFBOOSTMODE = $p.Boost; PERFEPP = $p.Epp }
    foreach ($name in $values.Keys) {
        powercfg /setacvalueindex $scheme SUB_PROCESSOR $name $values[$name] 2>&1 | Out-Null
        powercfg /setdcvalueindex $scheme SUB_PROCESSOR $name $values[$name] 2>&1 | Out-Null
    }
    powercfg /setactive $scheme
    [void][MbEngine]::SetOverlay($p.Overlay)
    $now = Get-Setting 'PROCTHROTTLEMAX'
    $mhz = Get-Setting 'PROCFREQMAX'
    $limitText = if ($mhz -gt 0) { "потолок $mhz МГц" } else { 'без потолка частоты' }
    $note = "$($p.Name): максимум процессора $now %, $limitText."
    if (Get-Process ThrottleStop -ErrorAction SilentlyContinue) {
        $note += ' Запущен ThrottleStop: галочка Speed Shift в окне TPL перекрывает режим, снимите её.'
    }
    $icon.ShowBalloonTip(7000, 'MiniBook', $note, $(if ($now -eq $p.Max -and $mhz -eq $p.MHz) { 'Info' } else { 'Warning' }))
}
$modeMenu = Add-Item $menu.Items 'Производительность' $null $null
$modes = @()
foreach ($p in $presets) {
    $modes += Add-Item $modeMenu.DropDownItems $p.Name $p { param($sender, $e) Set-Preset $sender.Tag }
}
function Set-Custom([int]$mhz) {
    Set-Preset @{ Name = 'Пользовательский'; Max = 100; Min = 5; MHz = $mhz; Boost = 2; Epp = 50; Overlay = '00000000-0000-0000-0000-000000000000' }
}
$customMenu = Add-Item $modeMenu.DropDownItems 'Пользовательский (потолок частоты)' $null $null
$customs = @()
foreach ($v in 1200, 1600, 2000, 2400, 2800) {
    $customs += Add-Item $customMenu.DropDownItems ('{0:N1} ГГц' -f ($v / 1000)) $v { param($sender, $e) Set-Custom ([int]$sender.Tag) }
}
$customOther = Add-Item $customMenu.DropDownItems 'Другое значение...' $null {
    $text = [Microsoft.VisualBasic.Interaction]::InputBox('Потолок частоты в МГц, от 800 до 3600:', 'MiniBook', '1800')
    $value = 0
    if ([int]::TryParse($text, [ref]$value) -and $value -ge 800 -and $value -le 3600) { Set-Custom $value }
    elseif ($text) { [void][Windows.Forms.MessageBox]::Show('Нужно число от 800 до 3600.', 'MiniBook') }
}

# ---- процессор
function Set-Cpu([hashtable]$values) {
    $ErrorActionPreference = 'Continue'
    $scheme = Get-Scheme
    foreach ($name in $values.Keys) {
        powercfg /setacvalueindex $scheme SUB_PROCESSOR $name $values[$name] 2>&1 | Out-Null
        powercfg /setdcvalueindex $scheme SUB_PROCESSOR $name $values[$name] 2>&1 | Out-Null
    }
    powercfg /setactive $scheme
}
[void]$modeMenu.DropDownItems.Add('-')
$tune = Add-Item $modeMenu.DropDownItems 'Тонкая настройка (выбор режима выше её перезапишет):' $null $null
$tune.Enabled = $false
$cpuMenu = $modeMenu
$turbo = Add-Item $cpuMenu.DropDownItems 'Турбо-буст (без него только 0,8 ГГц)' $null {
    $on = (Get-Setting 'PERFBOOSTMODE') -ne 0
    Set-Cpu @{ PERFBOOSTMODE = $(if ($on) { 0 } else { 2 }) }
}
$eppMenu = Add-Item $cpuMenu.DropDownItems 'Как охотно повышать частоту (EPP)' $null $null
$epps = @()
foreach ($p in @(@(80, 'Неохотно (экономия)'), @(50, 'Обычно'), @(0, 'Сразу (производительность)'))) {
    $epps += Add-Item $eppMenu.DropDownItems $p[1] $p[0] { param($sender, $e) Set-Cpu @{ PERFEPP = [int]$sender.Tag } }
}
$coreMenu = Add-Item $cpuMenu.DropDownItems 'Активные ядра' $null $null
function Set-Cores([int]$percent) {
    if ($percent -le 25) {
        $answer = [Windows.Forms.MessageBox]::Show(
            "С одним ядром ноутбук почти повиснет, вернуть настройку будет трудно. Она сохраняется и после перезагрузки.`n`nВсё равно оставить 1 ядро?",
            'MiniBook: внимание', 'YesNo', 'Warning', 'Button2')
        if ($answer -ne 'Yes') { return }
    }
    Set-Cpu @{ CPMAXCORES = $percent; CPMINCORES = $percent }
}
$cores = @()
foreach ($v in 100, 75, 50, 25) {
    $text = if ($v -eq 25) { '1 из 4 (ноутбук почти повиснет)' } else { '{0} из 4' -f ($v / 25) }
    $cores += Add-Item $coreMenu.DropDownItems $text $v { param($sender, $e) Set-Cores ([int]$sender.Tag) }
}
$cores[3].ForeColor = [Drawing.Color]::Red
[void](Add-Item $cpuMenu.DropDownItems 'Лимит мощности PL1 / PL2...' $null { Show-Power })
# пункт «Андервольт...» убран из меню: на этом ноутбуке процессор смещение из Windows не принимает.
# Код окна (раздел 9) оставлен на случай, если путь через BIOS заработает; чтобы вернуть пункт: Add-Item $cpuMenu.DropDownItems 'Андервольт...' $null { Show-Undervolt }
$cpuMenu.add_DropDownOpening({
    try {
        $turbo.Checked = (Get-Setting 'PERFBOOSTMODE') -ne 0
        $epp = Get-Setting 'PERFEPP'
        foreach ($i in $epps) { $i.Checked = $epp -eq [int]$i.Tag }
        $max = Get-Setting 'CPMAXCORES'
        foreach ($i in $cores) { $i.Checked = $max -eq [int]$i.Tag }
    } catch { }
})

# =====  6. Меню: охлаждение, экран, оверлей, профили  =====
# ---- кулер
$fanMenu = Add-Item $menu.Items 'Охлаждение' $null $null
$fans = @()
function Set-Fan([int]$mode, [int]$value) {
    if ($mode -eq 5) {
        $cv = Find-FanCurve ([string]$st.FanCurveName)
        if ($cv) { Set-FanCurve $cv; return }
        $mode = 0; $value = 0
    }
    $engine.FanValue = $value; $engine.FanMode = $mode
    $st.FanMode = $mode; $st.FanValue = $value; Save-Settings
}
foreach ($p in @(
        @('0 0', 'Авто (управляет прошивка)'),
        @('2 35', 'Тише: не выше 35 % (до 75 °C)'),
        @('2 45', 'Тише: не выше 45 % (до 75 °C)'),
        @('1 55', 'Холоднее: не ниже 55 %'),
        @('3 72', 'Максимум (72 %)'))) {
    $fans += Add-Item $fanMenu.DropDownItems $p[1] $p[0] {
        param($sender, $e)
        $x = ([string]$sender.Tag).Split(' ')
        Set-Fan ([int]$x[0]) ([int]$x[1])
    }
}
$fanCustom = Add-Item $fanMenu.DropDownItems 'Свои обороты...' $null { Show-FanDialog }
# ---- кривая кулера по температуре процессора (как в Argus Monitor): точки «температура -> процент», между ними прямая
function Get-FanProfiles { @($st.FanProfiles | Where-Object { $_ }) }
function Find-FanCurve([string]$name) { Get-FanProfiles | Where-Object { $_.Name -eq $name } | Select-Object -First 1 }
function ConvertTo-CurveArray($points) {
    $o = New-Object System.Collections.Generic.List[int]
    foreach ($pt in @($points | Sort-Object { [int]$_.T })) { $o.Add([int]$pt.T); $o.Add([int]$pt.P) }
    $o.ToArray()
}
function Set-FanCurve($c) {
    $engine.Curve = [int[]](ConvertTo-CurveArray $c.Points)
    $engine.FanMode = 5; $st.FanMode = 5; $st.FanCurveName = [string]$c.Name
    Save-Settings
}
function Save-FanProfile([string]$name, $points) {
    $clean = @($points | Sort-Object { [int]$_.T } | ForEach-Object { @{ T = [int]$_.T; P = [int]$_.P } })
    $list = @(Get-FanProfiles | Where-Object { $_.Name -ne $name })
    $st.FanProfiles = $list + @(@{ Name = $name; Points = $clean })
    if ($engine.FanMode -eq 5 -and $st.FanCurveName -eq $name) { Set-FanCurve (Find-FanCurve $name) } else { Save-Settings }
}
function Load-CurvePoints([string]$name) {
    $script:cvPts.Clear()
    $c = Find-FanCurve $name
    if ($c) { foreach ($pt in @($c.Points | Sort-Object { [int]$_.T })) { [void]$script:cvPts.Add(@{ T = [int]$pt.T; P = [int]$pt.P }) } }
    $script:cvSel = -1
    $script:cvPanel.Invalidate()
}
function Fill-CurveCombo([string]$select) {
    $script:cvCombo.Items.Clear()
    foreach ($c in Get-FanProfiles) { [void]$script:cvCombo.Items.Add([string]$c.Name) }
    $i = $script:cvCombo.Items.IndexOf($select)
    if ($i -lt 0 -and $script:cvCombo.Items.Count) { $i = 0 }
    $script:cvCombo.SelectedIndex = $i
}
function Get-PlotRect {
    $w = $script:cvPanel.ClientSize.Width; $h = $script:cvPanel.ClientSize.Height
    @{ L = [int](48 * $script:cvScale); T = [int](12 * $script:cvScale); R = $w - [int](14 * $script:cvScale); B = $h - [int](32 * $script:cvScale) }
}
function Get-PointXY($pt) {
    $r = Get-PlotRect
    @(($r.L + ($pt.T - $script:cvTmin) * ($r.R - $r.L) / ($script:cvTmax - $script:cvTmin)), ($r.B - ($pt.P - $script:cvPmin) * ($r.B - $r.T) / ($script:cvPmax - $script:cvPmin)))
}
function Get-XYPoint([int]$mx, [int]$my) {
    $r = Get-PlotRect
    $t = $script:cvTmin + ($mx - $r.L) * ($script:cvTmax - $script:cvTmin) / ($r.R - $r.L)
    $p = $script:cvPmin + ($r.B - $my) * ($script:cvPmax - $script:cvPmin) / ($r.B - $r.T)
    @{ T = [int][Math]::Max($script:cvTmin, [Math]::Min($script:cvTmax, [Math]::Round($t))); P = [int][Math]::Max($script:cvPmin, [Math]::Min($script:cvPmax, [Math]::Round($p))) }
}
function Update-CurveInfo {
    $sel = ''
    if ($script:cvSel -ge 0 -and $script:cvSel -lt $script:cvPts.Count) { $q = $script:cvPts[$script:cvSel]; $sel = "Точка: $($q.T) °C -> $($q.P) %.   " }
    $act = if ($engine.FanMode -eq 5) { "Включена кривая «$($st.FanCurveName)», ШИМ по кривой $($engine.CurveOut) %" } else { 'Кривая не включена' }
    $script:cvInfo.Text = "$sel$act.`nСейчас: $($engine.TempCpu) °C, кулер $($engine.FanPercent) %, $($engine.FanRpm) об/мин."
}
function Show-CurveEditor {
    if ($script:cvWin -and -not $script:cvWin.IsDisposed) { $script:cvWin.Activate(); return }
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $script:cvScale = $scale
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: кривая кулера по температуре'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $f.StartPosition = 'CenterScreen'
    $f.ClientSize = New-Object Drawing.Size ([int](720 * $scale)), ([int](520 * $scale))
    $lbl = New-Object Windows.Forms.Label
    $lbl.Text = 'Кривая:'; $lbl.SetBounds([int](12 * $scale), [int](14 * $scale), [int](70 * $scale), [int](24 * $scale))
    $combo = New-Object Windows.Forms.ComboBox
    $combo.DropDownStyle = 'DropDownList'
    $combo.SetBounds([int](84 * $scale), [int](10 * $scale), [int](260 * $scale), [int](28 * $scale))
    $panel = New-Object Windows.Forms.Panel
    $panel.SetBounds([int](12 * $scale), [int](46 * $scale), [int](696 * $scale), [int](360 * $scale))
    $panel.BorderStyle = 'FixedSingle'
    [void]([Windows.Forms.Panel].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($panel, $true))
    $info = New-Object Windows.Forms.Label
    $info.SetBounds([int](12 * $scale), [int](412 * $scale), [int](696 * $scale), [int](46 * $scale))
    $hint = New-Object Windows.Forms.Label
    $hint.ForeColor = [Drawing.Color]::DimGray
    $hint.Text = 'Точку можно тянуть мышью. Щелчок по пустому месту добавляет точку, правая кнопка по точке удаляет. До 10 точек, 30-72 %. Выше 75 °C кулер всегда на максимуме, кривая этого не меняет.'
    $hint.SetBounds([int](12 * $scale), [int](458 * $scale), [int](696 * $scale), [int](44 * $scale))
    $btns = @{}
    $x = 360
    foreach ($b in @(@('on', 'Включить', 90), @('save', 'Сохранить', 90), @('as', 'Сохранить как...', 130), @('del', 'Удалить', 80))) {
        $bt = New-Object Windows.Forms.Button
        $bt.Text = $b[1]
        $bt.SetBounds([int]($x * $scale), [int](9 * $scale), [int]($b[2] * $scale), [int](30 * $scale))
        $x += $b[2] + 6
        $btns[$b[0]] = $bt
        $f.Controls.Add($bt)
    }
    foreach ($c in @($lbl, $combo, $panel, $info, $hint)) { $f.Controls.Add($c) }

    $script:cvPts = New-Object System.Collections.ArrayList
    $script:cvSel = -1; $script:cvDrag = $false
    $script:cvPanel = $panel; $script:cvInfo = $info; $script:cvCombo = $combo
    $script:cvTmin = 30; $script:cvTmax = 90; $script:cvPmin = 30; $script:cvPmax = 72
    $panel.add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $g.Clear([Drawing.Color]::White)
        $r = Get-PlotRect
        $grid = New-Object Drawing.Pen ([Drawing.Color]::Gainsboro), 1
        $txt = New-Object Drawing.SolidBrush ([Drawing.Color]::DimGray)
        $fnt = New-Object Drawing.Font 'Segoe UI', 8.5
        for ($t = $script:cvTmin; $t -le $script:cvTmax; $t += 10) {
            $xy = Get-PointXY @{ T = $t; P = $script:cvPmin }
            $g.DrawLine($grid, [single]$xy[0], [single]$r.T, [single]$xy[0], [single]$r.B)
            $g.DrawString("$t", $fnt, $txt, [single]($xy[0] - 8), [single]($r.B + 4))
        }
        foreach ($p in 30, 40, 50, 60, 72) {
            $xy = Get-PointXY @{ T = $script:cvTmin; P = $p }
            $g.DrawLine($grid, [single]$r.L, [single]$xy[1], [single]$r.R, [single]$xy[1])
            $g.DrawString("$p %", $fnt, $txt, [single]($r.L - 38), [single]($xy[1] - 8))
        }
        $g.DrawString('°C', $fnt, $txt, [single]($r.R - 18), [single]($r.B + 16))
        # зона максимума
        $hot = Get-PointXY @{ T = 75; P = $script:cvPmax }
        $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(40, 220, 60, 60))), [single]$hot[0], [single]$r.T, [single]($r.R - $hot[0]), [single]($r.B - $r.T))
        # текущая температура
        $tn = [Math]::Max($script:cvTmin, [Math]::Min($script:cvTmax, [int]$engine.TempCpu))
        $cur = Get-PointXY @{ T = $tn; P = $script:cvPmin }
        $g.DrawLine((New-Object Drawing.Pen ([Drawing.Color]::SeaGreen), 2), [single]$cur[0], [single]$r.T, [single]$cur[0], [single]$r.B)
        # линия кривой: слева и справа от крайних точек горизонтально
        if ($script:cvPts.Count -ge 1) {
            $pts = New-Object System.Collections.Generic.List[Drawing.PointF]
            $first = Get-PointXY @{ T = $script:cvTmin; P = $script:cvPts[0].P }
            $pts.Add((New-Object Drawing.PointF ([single]$first[0]), ([single]$first[1])))
            foreach ($q in $script:cvPts) { $xy = Get-PointXY $q; $pts.Add((New-Object Drawing.PointF ([single]$xy[0]), ([single]$xy[1]))) }
            $lastQ = $script:cvPts[$script:cvPts.Count - 1]
            $end = Get-PointXY @{ T = $script:cvTmax; P = $lastQ.P }
            $pts.Add((New-Object Drawing.PointF ([single]$end[0]), ([single]$end[1])))
            if ($pts.Count -ge 2) { $g.DrawLines((New-Object Drawing.Pen ([Drawing.Color]::SteelBlue), 2.5), $pts.ToArray()) }
            for ($i = 0; $i -lt $script:cvPts.Count; $i++) {
                $xy = Get-PointXY $script:cvPts[$i]
                $brush = if ($i -eq $script:cvSel) { [Drawing.Brushes]::OrangeRed } else { [Drawing.Brushes]::SteelBlue }
                $g.FillEllipse($brush, [single]($xy[0] - 6), [single]($xy[1] - 6), 12, 12)
                $g.DrawEllipse([Drawing.Pens]::White, [single]($xy[0] - 6), [single]($xy[1] - 6), 12, 12)
            }
        }
    })
    $panel.add_MouseDown({
        param($sender, $e)
        $hit = -1
        for ($i = 0; $i -lt $script:cvPts.Count; $i++) {
            $xy = Get-PointXY $script:cvPts[$i]
            if ([Math]::Abs($xy[0] - $e.X) -le 10 -and [Math]::Abs($xy[1] - $e.Y) -le 10) { $hit = $i; break }
        }
        if ($e.Button -eq 'Right') {
            if ($hit -ge 0 -and $script:cvPts.Count -gt 2) { $script:cvPts.RemoveAt($hit); $script:cvSel = -1 }
        } elseif ($hit -ge 0) { $script:cvSel = $hit; $script:cvDrag = $true }
        elseif ($script:cvPts.Count -lt 10) {
            $n = Get-XYPoint $e.X $e.Y
            $dup = $false
            foreach ($q in $script:cvPts) { if ($q.T -eq $n.T) { $dup = $true } }
            if (-not $dup) {
                [void]$script:cvPts.Add($n)
                $sorted = @($script:cvPts | Sort-Object { [int]$_.T })
                $script:cvPts.Clear(); foreach ($q in $sorted) { [void]$script:cvPts.Add($q) }
                for ($i = 0; $i -lt $script:cvPts.Count; $i++) { if ($script:cvPts[$i].T -eq $n.T) { $script:cvSel = $i } }
                $script:cvDrag = $true
            }
        }
        Update-CurveInfo; $script:cvPanel.Invalidate()
    })
    $panel.add_MouseMove({
        param($sender, $e)
        if (-not $script:cvDrag -or $script:cvSel -lt 0) { return }
        $n = Get-XYPoint $e.X $e.Y
        $i = $script:cvSel
        $lo = if ($i -gt 0) { $script:cvPts[$i - 1].T + 1 } else { $script:cvTmin }
        $hi = if ($i -lt $script:cvPts.Count - 1) { $script:cvPts[$i + 1].T - 1 } else { $script:cvTmax }
        $script:cvPts[$i] = @{ T = [int][Math]::Max($lo, [Math]::Min($hi, $n.T)); P = $n.P }
        Update-CurveInfo; $script:cvPanel.Invalidate()
    })
    $panel.add_MouseUp({ $script:cvDrag = $false })
    $combo.add_SelectedIndexChanged({ if ($script:cvCombo.SelectedItem) { Load-CurvePoints ([string]$script:cvCombo.SelectedItem); Update-CurveInfo } })
    $btns['save'].add_Click({
        $name = [string]$script:cvCombo.SelectedItem
        if ($name) { Save-FanProfile $name $script:cvPts; $icon.ShowBalloonTip(3000, 'MiniBook', "Кривая «$name» сохранена.", 'Info') }
    })
    $btns['on'].add_Click({
        $name = [string]$script:cvCombo.SelectedItem
        if (-not $name) { return }
        Save-FanProfile $name $script:cvPts
        Set-FanCurve (Find-FanCurve $name)
        Update-CurveInfo
    })
    $btns['as'].add_Click({
        $name = ([Microsoft.VisualBasic.Interaction]::InputBox('Название кривой:', 'MiniBook', [string]$script:cvCombo.SelectedItem)).Trim()
        if (-not $name) { return }
        if ((Find-FanCurve $name) -and [Windows.Forms.MessageBox]::Show("Кривая «$name» уже есть. Заменить?", 'MiniBook', 'YesNo', 'Question') -ne 'Yes') { return }
        Save-FanProfile $name $script:cvPts
        Fill-CurveCombo $name
    })
    $btns['del'].add_Click({
        $name = [string]$script:cvCombo.SelectedItem
        if (-not $name) { return }
        if ([Windows.Forms.MessageBox]::Show("Удалить кривую «$name»?", 'MiniBook', 'YesNo', 'Question') -ne 'Yes') { return }
        $st.FanProfiles = @(Get-FanProfiles | Where-Object { $_.Name -ne $name })
        if ($engine.FanMode -eq 5 -and $st.FanCurveName -eq $name) { Set-Fan 0 0 } else { Save-Settings }
        Fill-CurveCombo ''
    })
    $script:cvTimer = New-Object Windows.Forms.Timer
    $script:cvTimer.Interval = 1000
    $script:cvTimer.add_Tick({ Update-CurveInfo; $script:cvPanel.Invalidate() })
    $f.add_FormClosing({ $script:cvTimer.Stop(); $script:cvTimer.Dispose() })
    $script:cvWin = $f
    Fill-CurveCombo $(if ($engine.FanMode -eq 5) { [string]$st.FanCurveName } else { '' })
    Update-CurveInfo
    $script:cvTimer.Start()
    $f.Show()
}

$curveMenu = Add-Item $fanMenu.DropDownItems 'По температуре (кривая)' $null $null
[void](Add-Item $curveMenu.DropDownItems 'Редактор кривых...' $null { Show-CurveEditor })
$curveMenu.add_DropDownOpening({
    $curveMenu.DropDownItems.Clear()
    foreach ($c in Get-FanProfiles) {
        $it = Add-Item $curveMenu.DropDownItems ([string]$c.Name) ([string]$c.Name) {
            param($sender, $e)
            $cv = Find-FanCurve ([string]$sender.Tag)
            if ($cv) { Set-FanCurve $cv }
        }
        $it.Checked = ($engine.FanMode -eq 5 -and $st.FanCurveName -eq $c.Name)
    }
    [void]$curveMenu.DropDownItems.Add('-')
    [void](Add-Item $curveMenu.DropDownItems 'Редактор кривых...' $null { Show-CurveEditor })
})
# при запуске: если был включён режим «по кривой», вернуть кривую в процесс
if ([int]$st.FanMode -eq 5) {
    $c0 = Find-FanCurve ([string]$st.FanCurveName)
    if ($c0) { $engine.Curve = [int[]](ConvertTo-CurveArray $c0.Points) } else { $engine.FanMode = 0; $st.FanMode = 0 }
}
$fanInfo = Add-Item $fanMenu.DropDownItems '-' $null $null
$fanInfo.Enabled = $false
$fanMenu.add_DropDownOpening({
    $now = if ($engine.FanMode) { "$($engine.FanMode) $($engine.FanValue)" } else { '0 0' }
    $preset = $false
    foreach ($i in $fans) { $i.Checked = [string]$i.Tag -eq $now; if ($i.Checked) { $preset = $true } }
    $fanCustom.Checked = -not $preset -and ($engine.FanMode -eq 3 -or $engine.FanMode -eq 4)
    $fanCustom.Text = 'Свои обороты...'
    $curveMenu.Checked = ($engine.FanMode -eq 5)
    $curveMenu.Text = if ($engine.FanMode -eq 5) { "По температуре: $($st.FanCurveName), сейчас $($engine.CurveOut) %" } else { 'По температуре (кривая)' }
    if ($fanCustom.Checked) {
        $approx = if ($engine.FanMode -eq 3) { Get-FanRpmAt $engine.FanValue } else { $null }
        $fanCustom.Text = if ($engine.FanMode -eq 4) { "Свои обороты: $($engine.FanValue) об/мин (по тахометру)..." }
            elseif ($null -ne $approx) { "Свои обороты: $($engine.FanValue) % (около $approx об/мин)..." }
            else { "Свои обороты: $($engine.FanValue) %..." }
    }
    $fanInfo.Text = "Сейчас: $($engine.FanRpm) об/мин, $($engine.FanPercent) %, $($engine.TempCpu) °C"
})

# ---- экран
$screenMenu = Add-Item $menu.Items 'Экран' $null $null
$hzSplit = Add-Item $screenMenu.DropDownItems 'Разные Гц: батарея / сеть (экран мигнёт)' $null {
    $st.HzSplit = -not $st.HzSplit; Save-Settings; $script:lastPlugged = $null
}
$hzOneMenu = Add-Item $screenMenu.DropDownItems 'Частота обновления' $null $null
$hzDcMenu = Add-Item $screenMenu.DropDownItems 'Частота от батареи' $null $null
$hzAcMenu = Add-Item $screenMenu.DropDownItems 'Частота от сети' $null $null
$hzItems = @()
foreach ($pair in @(@($hzOneMenu, 'HzOne'), @($hzDcMenu, 'HzDc'), @($hzAcMenu, 'HzAc'))) {
    foreach ($hz in @(0) + @([MbScreen]::Rates())) {
        $text = if ($hz) { "$hz Гц" } else { 'Не менять' }
        $hzItems += Add-Item $pair[0].DropDownItems $text @($pair[1], $hz) {
            param($sender, $e)
            $st[$sender.Tag[0]] = [int]$sender.Tag[1]; Save-Settings; $script:lastPlugged = $null
        }
    }
}
$brightMenu = Add-Item $screenMenu.DropDownItems 'Максимум яркости от батареи' $null $null
$brights = @()
foreach ($v in 0, 30, 40, 50, 60, 80) {
    $text = if ($v) { "$v %" } else { 'Без ограничения' }
    $brights += Add-Item $brightMenu.DropDownItems $text $v { param($sender, $e) $st.BrightDc = [int]$sender.Tag; Save-Settings }
}
$screenMenu.add_DropDownOpening({
    $hzSplit.Checked = [bool]$st.HzSplit
    $hzOneMenu.Visible = -not $st.HzSplit
    $hzDcMenu.Visible = [bool]$st.HzSplit
    $hzAcMenu.Visible = [bool]$st.HzSplit
    foreach ($i in $hzItems) { $i.Checked = [int]$st[$i.Tag[0]] -eq [int]$i.Tag[1] }
    foreach ($i in $brights) { $i.Checked = [int]$st.BrightDc -eq [int]$i.Tag }
})
[void]$menu.Items.Add('-')

# датчики, которые можно вывести в оверлей и на графики
$sensors = @(
    @{ Key = 'temp'; Name = 'Температура процессора, °C'; Field = 'Temp'; Max = 100; Color = 'Tomato' },
    @{ Key = 'power'; Name = 'Мощность процессора, Вт'; Field = 'Watts'; Max = 30; Color = 'Gold' },
    @{ Key = 'freq'; Name = 'Частота, ГГц'; Field = 'Ghz'; Max = 4; Color = 'Violet' },
    @{ Key = 'load'; Name = 'Загрузка процессора, %'; Field = 'Load'; Max = 100; Color = 'Orange' },
    @{ Key = 'rpm'; Name = 'Кулер, об/мин'; Field = 'Rpm'; Max = 8000; Color = 'DeepSkyBlue' },
    @{ Key = 'fan'; Name = 'Кулер, %'; Field = 'Fan'; Max = 100; Color = 'SteelBlue' },
    @{ Key = 'battery'; Name = 'Заряд, %'; Field = 'Battery'; Max = 100; Color = 'LightGreen' },
    @{ Key = 'volt'; Name = 'Напряжение батареи, В'; Field = 'Volt'; Max = 9; Color = 'Khaki' },
    @{ Key = 'board'; Name = 'Датчик у зарядки, °C'; Field = 'Board'; Max = 100; Color = 'Salmon' })
function Test-Field([string]$list, [string]$key) { @(([string]$st[$list]).Split(',')) -contains $key }
function Switch-Field([string]$list, [string]$key) {
    $have = @(([string]$st[$list]).Split(',') | Where-Object { $_ })
    $have = if ($have -contains $key) { @($have | Where-Object { $_ -ne $key }) } else { $have + $key }
    $st[$list] = $have -join ','
    Save-Settings
}
$hudMenu = Add-Item $menu.Items 'Мини-оверлей' $null $null
$hudItem = Add-Item $hudMenu.DropDownItems 'Показывать поверх окон' $null { $st.Hud = -not $st.Hud; Save-Settings; Show-Hud }
[void]$hudMenu.DropDownItems.Add('-')
$hudChecks = @()
foreach ($x in $sensors) {
    if ($x.Key -eq 'fan') { continue }
    $text = if ($x.Key -eq 'rpm') { 'Кулер' } else { $x.Name -replace ',.*$', '' }
    $hudChecks += Add-Item $hudMenu.DropDownItems $text $x.Key {
        param($sender, $e)
        Switch-Field 'HudFields' ([string]$sender.Tag)
        $sender.Checked = Test-Field 'HudFields' ([string]$sender.Tag)
        Update-Hud
    }
}
# меню не закрывается после каждой галочки
$hudMenu.DropDown.add_Closing({ param($sender, $e) if ($e.CloseReason -eq 'ItemClicked') { $e.Cancel = $true } })
$hudMenu.add_DropDownOpening({
    $hudItem.Checked = [bool]$st.Hud
    foreach ($i in $hudChecks) { $i.Checked = Test-Field 'HudFields' ([string]$i.Tag) }
})
[void](Add-Item $menu.Items 'Графики и статистика...' $null { Show-Stats })
$styleMenu = Add-Item $menu.Items 'Вид значка' $null $null
$styles = @()
$styleList = @(
    @('digits', 'А: цифры'), @('bar', 'Б: цифры и полоска'), @('ring', 'В: кольцо'),
    @('cell', 'Г: батарейка'), @('plate', 'Д: цифры на цветной плашке'), @('pie', 'Е: сектор')
)
foreach ($p in $styleList) {
    $styles += Add-Item $styleMenu.DropDownItems $p[1] $p[0] {
        param($sender, $e) $st.Icon = [string]$sender.Tag; Save-Settings; $script:shown = ''; Update-Icon
    }
}
# ---- профили
function Get-Snapshot([string]$name) {
    $p = [ordered]@{ Name = $name; Limit = $engine.Limit; Start = $engine.Start_
        Max = Get-Setting 'PROCTHROTTLEMAX'; Min = Get-Setting 'PROCTHROTTLEMIN'; MHz = Get-Setting 'PROCFREQMAX'
        Boost = Get-Setting 'PERFBOOSTMODE'; Epp = Get-Setting 'PERFEPP'; Cores = Get-Setting 'CPMAXCORES'
        Overlay = [MbEngine]::GetOverlay(); FanMode = $engine.FanMode; FanValue = $engine.FanValue; FanCurveName = [string]$st.FanCurveName }
    foreach ($k in 'Pl1', 'Pl2', 'HzSplit', 'HzOne', 'HzAc', 'HzDc', 'BrightDc') { $p[$k] = $st[$k] }
    [pscustomobject]$p
}
function Use-Profile($p) {
    Set-Limit ([int]$p.Limit)
    $engine.Start_ = [int]$p.Start
    $values = @{}
    foreach ($pair in @(@('PROCTHROTTLEMAX', 'Max'), @('PROCTHROTTLEMIN', 'Min'), @('PROCFREQMAX', 'MHz'), @('PERFBOOSTMODE', 'Boost'), @('PERFEPP', 'Epp'))) {
        if ([int]$p.($pair[1]) -ge 0) { $values[$pair[0]] = [int]$p.($pair[1]) }
    }
    Set-Cpu $values
    if ($p.Overlay) { [void][MbEngine]::SetOverlay($p.Overlay) }
    if ([int]$p.Cores -gt 0) { Set-Cores ([int]$p.Cores) }
    if ($p.FanCurveName) { $st.FanCurveName = [string]$p.FanCurveName }
    Set-Fan ([int]$p.FanMode) ([int]$p.FanValue)
    foreach ($k in 'Pl1', 'Pl2', 'HzSplit', 'HzOne', 'HzAc', 'HzDc', 'BrightDc') { $st[$k] = $p.$k }
    if ($cpu -and [double]$p.Pl1 -gt 0) {
        try { $cpu.SetLimits($p.Pl1, $p.Pl2) } catch { $engine.Log($_.Exception.Message) }
    }
    $script:lastPlugged = $null
    Save-Settings
    $icon.ShowBalloonTip(5000, 'MiniBook', "Профиль «$($p.Name)» применён.", 'Info')
}
function Find-Profile([string]$name) { @($st.Profiles) | Where-Object { $_.Name -eq $name } | Select-Object -First 1 }
function Set-Profile([string]$old, $new) {
    # заменить профиль с именем $old на $new ($null = удалить)
    $st.Profiles = @(@($st.Profiles) | ForEach-Object { if ($_.Name -eq $old) { $new } else { $_ } } | Where-Object { $_ })
    Save-Settings
}
function Ask-Name([string]$now) {
    $name = ([Microsoft.VisualBasic.Interaction]::InputBox('Название профиля:', 'MiniBook', $now)).Trim()
    if (-not $name) { return $null }
    if ($name -ne $now -and (Find-Profile $name)) {
        [void][Windows.Forms.MessageBox]::Show('Такой профиль уже есть.', 'MiniBook'); return $null
    }
    $name
}
$profileMenu = Add-Item $menu.Items 'Профили' $null $null
[void]$profileMenu.DropDownItems.Add('...')
$profileMenu.add_DropDownOpening({
    $profileMenu.DropDownItems.Clear()
    foreach ($p in @($st.Profiles)) {
        [void](Add-Item $profileMenu.DropDownItems $p.Name $p.Name { param($sender, $e) Use-Profile (Find-Profile $sender.Tag) })
    }
    if (@($st.Profiles).Count) { [void]$profileMenu.DropDownItems.Add('-') }
    [void](Add-Item $profileMenu.DropDownItems 'Сохранить текущие настройки...' $null {
        $name = Ask-Name ''
        if ($name) { $st.Profiles = @($st.Profiles) + (Get-Snapshot $name); Save-Settings }
    })
    if (-not @($st.Profiles).Count) { return }
    $write = Add-Item $profileMenu.DropDownItems 'Перезаписать текущими настройками' $null $null
    $rename = Add-Item $profileMenu.DropDownItems 'Переименовать' $null $null
    $delete = Add-Item $profileMenu.DropDownItems 'Удалить' $null $null
    foreach ($p in @($st.Profiles)) {
        [void](Add-Item $write.DropDownItems $p.Name $p.Name { param($sender, $e)
            Set-Profile $sender.Tag (Get-Snapshot $sender.Tag)
        })
        [void](Add-Item $rename.DropDownItems $p.Name $p.Name { param($sender, $e)
            $name = Ask-Name $sender.Tag
            if ($name) { $copy = Find-Profile $sender.Tag; $copy.Name = $name; Save-Settings }
        })
        [void](Add-Item $delete.DropDownItems $p.Name $p.Name { param($sender, $e)
            if ([Windows.Forms.MessageBox]::Show("Удалить профиль «$($sender.Tag)»?", 'MiniBook', 'YesNo', 'Question') -eq 'Yes') {
                Set-Profile $sender.Tag $null
            }
        })
    }
})
[void]$menu.Items.Add('-')
$autoItem = Add-Item $menu.Items 'Запускать при входе в Windows' $null {
    try {
        if (Test-Autostart) { Remove-Autostart }
        else { Register-Autostart }
        $script:autostart = Test-Autostart
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'MiniBook') }
}
[void](Add-Item $menu.Items 'Открыть лог' $null { Start-Process notepad.exe $engine.LogFile })
[void]$menu.Items.Add('-')
[void](Add-Item $menu.Items 'Перезапустить значок' $null {
    # новый экземпляр стартует через 5 секунд, когда старый уже вышел и освободил мьютекс; метку остановки не пишем
    $restart = '--headless powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command "Start-Sleep -Seconds 5; & ''{0}'' -Task -FromLogon"' -f $PSCommandPath
    Start-Process conhost.exe -ArgumentList $restart -WindowStyle Hidden
    [Windows.Forms.Application]::ExitThread()
})
[void](Add-Item $menu.Items 'Выход' $null {
    Set-Content $stopMark (Get-Date).ToString('s')
    [Windows.Forms.Application]::ExitThread()
})
$icon.ContextMenuStrip = $menu

# Галочки обновляются при открытии меню
$menu.add_Opening({
    $autoItem.Checked = $script:autostart
    $stayItem.Checked = [bool]$st.StayAwake
    $dischargeItem.Checked = [bool]$st.Discharge
    foreach ($i in $styles) { $i.Checked = $i.Tag -eq $st.Icon }
    foreach ($i in $starts) { $i.Checked = $engine.Start_ -eq [int]$i.Tag }
    $calibItem.Text = if ($st.Calib) { "Калибровка: шаг $($st.Calib) из 3 (отменить)" } else { 'Калибровка батареи...' }
    foreach ($i in $limits) { $i.Checked = (-not $engine.FullOnce -and $engine.Limit -eq [int]$i.Tag) }
    $once.Checked = $engine.FullOnce
    $own = -not $engine.FullOnce -and $engine.Limit -and (@(60, 70, 80, 90) -notcontains $engine.Limit)
    $ownLimit.Checked = [bool]$own
    $ownLimit.Text = if ($own) { "Свой лимит: $($engine.Limit) %" } else { 'Свой лимит...' }
    try {
        $max = Get-Setting 'PROCTHROTTLEMAX'
        $mhz = Get-Setting 'PROCFREQMAX'
        $boost = Get-Setting 'PERFBOOSTMODE'
        $epp = Get-Setting 'PERFEPP'
        $name = $null
        foreach ($i in $modes) {
            $i.Checked = $max -eq $i.Tag.Max -and $mhz -eq $i.Tag.MHz -and $boost -eq $i.Tag.Boost -and $epp -eq $i.Tag.Epp
            if ($i.Checked) { $name = $i.Tag.Name -replace ' \(.*$', '' }
        }
        $custom = -not $name -and $mhz -gt 0
        $customMenu.Checked = $custom
        $customMenu.Text = if ($custom) { "Пользовательский (потолок $mhz МГц)" } else { 'Пользовательский (потолок частоты)' }
        foreach ($i in $customs) { $i.Checked = $custom -and $mhz -eq [int]$i.Tag }
        if (-not $name) { $name = if ($custom) { "потолок $mhz МГц" } else { 'своя настройка' } }
        $modeMenu.Text = "Производительность: $name"
    } catch { }
})

# =====  7. Окна, значок, датчики  =====
# ---- окно «Батарея»
function Get-BatteryReport {
    $lines = @(
        "Заряд: $($engine.Real) %",
        ('Напряжение: {0:N2} В' -f ($engine.Millivolts / 1000)),
        ('Питание: ' + $(if ($engine.Plugged) { 'от сети' } else { 'от батареи' })),
        '',
        'Паспортная ёмкость: 3800 мА·ч (28,9 Вт·ч).',
        'Windows показывает такую же «полную» ёмкость и 0 циклов:',
        'это заглушки прошивки, по ним износ не виден.',
        'Поэтому следим за временем работы.',
        '')
    if ($script:test) {
        $min = ((Get-Date) - $script:test.Start).TotalMinutes
        $lines += 'ИДЁТ ТЕСТ: {0:N0} мин, {1} % -> {2} %' -f $min, $script:test.From, $engine.Real
        $used = $script:test.From - $engine.Real
        if ($used -lt 10) { $lines += "Чтобы тест засчитался, нужно ещё $(10 - $used) %." }
        else { $lines += 'Тест уже засчитается. Чем дольше, тем точнее.' }
    } else {
        $lines += @(
            'Как проводить тест:',
            '1. Зарядите повыше (удобно: «Зарядить до 100 % один раз»).',
            '2. Отключите кабель и нажмите кнопку внизу.',
            '3. Работайте как обычно. Крышку не закрывайте.',
            '4. Остановите после расхода 40-60 % (минимум 10 %).',
            '   При 10 % или подключении кабеля тест остановится сам.',
            'Для сравнения тестов держите одинаковыми яркость,',
            'режим работы и занятие (например, видео).',
            '')
    }
    if (-not $script:test -and (Test-Path $history)) {
        $lines += 'Прошлые тесты (расчётное время от 100 %):'
        foreach ($r in @(Import-Csv $history -Encoding UTF8 | Select-Object -Last 6)) {
            $lines += '  {0}: {1}->{2} %, {3} мин, всего около {4} мин' -f $r.Date, $r.From, $r.To, $r.Minutes, $r.Full
        }
    } elseif (-not $script:test) { $lines += 'Тестов ещё не было.' }
    $lines -join "`r`n"
}
function Stop-RuntimeTest([string]$why) {
    if (-not $script:test) { return }
    $t = $script:test
    $script:test = $null
    $minutes = ($t.Last - $t.Start).TotalMinutes
    $used = $t.From - $t.To
    if ($used -ge 10) {
        $row = [pscustomobject]@{ Date = $t.Start.ToString('yyyy-MM-dd HH:mm'); From = $t.From; To = $t.To
            Minutes = [int]$minutes; Full = [int]($minutes * 100 / $used) }
        $row | Export-Csv $history -Append -NoTypeInformation -Encoding UTF8
        $icon.ShowBalloonTip(10000, 'Тест завершён', "$why Расчётное время от 100 %: $($row.Full) мин.", 'Info')
    } else {
        $icon.ShowBalloonTip(10000, 'Тест не засчитан', "$why Потрачено меньше 10 %, это слишком неточно.", 'Warning')
    }
}
function Step-RuntimeTest {
    if (-not $script:test) { return }
    $now = Get-Date
    if (($now - $script:test.Last).TotalSeconds -gt 60) { Stop-RuntimeTest 'Ноутбук засыпал.'; return }
    if ($engine.Plugged) { Stop-RuntimeTest 'Подключена зарядка.'; return }
    $script:test.Last = $now
    $script:test.To = $engine.Real
    if ($engine.Real -le 10) { Stop-RuntimeTest 'Заряд дошёл до 10 %.' }
}
function Show-Battery {
    if ($script:window -and -not $script:window.IsDisposed) { $script:window.Activate(); return }
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: батарея'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f.ClientSize = New-Object Drawing.Size ([int](440 * $scale)), ([int](520 * $scale))
    $f.StartPosition = 'CenterScreen'
    $label = New-Object Windows.Forms.Label
    $label.Dock = 'Fill'
    $label.Padding = New-Object Windows.Forms.Padding 12
    $button = New-Object Windows.Forms.Button
    $button.Dock = 'Bottom'
    $button.Height = [int](40 * $scale)
    $button.add_Click({
        if ($script:test) { Stop-RuntimeTest 'Остановлен вручную.' }
        elseif ($engine.Plugged) { [void][Windows.Forms.MessageBox]::Show('Сначала отключите зарядку.', 'MiniBook') }
        else {
            $script:test = @{ Start = Get-Date; Last = Get-Date; From = $engine.Real; To = $engine.Real }
        }
    })
    $f.Controls.Add($label)
    $f.Controls.Add($button)
    $script:window = $f
    $script:label = $label
    $script:button = $button
    Update-Window
    $f.Show()
}
function Update-Window {
    if (-not $script:window -or $script:window.IsDisposed) { return }
    $script:label.Text = Get-BatteryReport
    $script:button.Text = if ($script:test) { 'Остановить тест' } else { 'Начать тест автономности' }
}

# ---- рисование значка
$script:shown = ''
$script:handle = [IntPtr]::Zero
function Update-Icon {
    $state = if ($engine.Error) { 'ошибка, смотрите лог' }
        elseif ($engine.Real -lt 1) { 'EC сообщает 0 %, проверьте' }
        elseif (-not $engine.Plugged) { 'от батареи' }
        elseif ($engine.Discharging) { 'разряд до лимита' }
        elseif ($engine.Holding) { if ($engine.Limit -and $engine.Real -gt $engine.Limit + 1) { 'выше лимита, не заряжаю' } else { 'стоп заряда' } }
        elseif ($engine.Real -ge 100) { 'заряжен' }
        else { 'заряжается' }
    $mode = if ($engine.FullOnce) { 'разово 100 %' } elseif ($engine.Limit) { "лимит $($engine.Limit) %" } else { 'без лимита' }
    $text = "$($engine.Real) % | $mode | $state"
    $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).SystemUsesLightTheme
    $key = "$text|$light"
    if ($key -eq $script:shown) { return }
    $script:shown = $key
    $icon.Text = $text.Substring(0, [Math]::Min(63, $text.Length))

    $ink = if ($light -eq 1) { [Drawing.Color]::Black } else { [Drawing.Color]::White }
    $green = if ($light -eq 1) { [Drawing.Color]::FromArgb(20, 140, 50) } else { [Drawing.Color]::FromArgb(124, 230, 134) }
    $orange = if ($light -eq 1) { [Drawing.Color]::FromArgb(205, 105, 0) } else { [Drawing.Color]::FromArgb(255, 163, 26) }
    $red = [Drawing.Color]::FromArgb(230, 60, 60)
    # заряжается - зелёный, лимит - оранжевый, батарея - цвет текста, мало, ошибка или разряд от сети выше лимита - красный
    $color = $ink
    if ($engine.Error -or $engine.Real -lt 1) { $color = $red }
    elseif ($engine.Plugged -and $engine.Discharging) { $color = $red }
    elseif ($engine.Holding) { $color = $orange }
    elseif ($engine.Plugged) { $color = $green }
    elseif ($engine.Real -le 20) { $color = $red }

    $n = [Windows.Forms.SystemInformation]::SmallIconSize.Width
    $value = [Math]::Max(0, [Math]::Min(100, $engine.Real))
    $bmp = New-Object Drawing.Bitmap $n, $n
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.PixelOffsetMode = 'HighQuality'
    $brush = New-Object Drawing.SolidBrush $color
    $white = New-Object Drawing.SolidBrush $ink
    $track = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(110, 128, 128, 128))

    switch ($st.Icon) {
        'digits' { Add-Digits $g $brush $value ($n / 2) ($n / 2) $n ($n * 0.86) }
        'bar' {
            $h = [Math]::Max(2, [int]($n / 8))
            Add-Digits $g $white $value ($n / 2) (($n - $h - 1) / 2) $n ($n - $h - 2)
            $g.FillRectangle($track, 0, $n - $h, $n, $h)
            $g.FillRectangle($brush, 0, $n - $h, [int][Math]::Round($n * $value / 100), $h)
        }
        'cell' {
            # вертикальная батарейка: контур цвета текста, уровень цветом состояния
            $w = [Math]::Max(1.2, $n * 0.08)
            $pen = New-Object Drawing.Pen $ink, $w
            $bx = [float]($n * 0.2); $by = [float]($n * 0.16); $bw = [float]($n * 0.6); $bh = [float]($n * 0.82)
            $g.FillRectangle($white, [float]($n * 0.38), [float]0, [float]($n * 0.24), [float]($n * 0.18))
            $g.DrawRectangle($pen, [float]($bx + $w / 2), [float]($by + $w / 2), [float]($bw - $w), [float]($bh - $w))
            $inH = [float](($bh - 2 * $w - 1) * $value / 100)
            if ($inH -gt 0) { $g.FillRectangle($brush, [float]($bx + $w + 0.5), [float]($by + $bh - $w - 0.5 - $inH), [float]($bw - 2 * $w - 1), $inH) }
            $pen.Dispose()
        }
        'plate' {
            # цветная плашка с цифрами: состояние видно по цвету всего значка
            $path = New-RoundPath 0 0 $n $n ($n * 0.08)
            $g.FillPath($brush, $path)
            $lum = 0.299 * $color.R + 0.587 * $color.G + 0.114 * $color.B
            $textBrush = New-Object Drawing.SolidBrush $(if ($lum -gt 140) { [Drawing.Color]::FromArgb(20, 20, 20) } else { [Drawing.Color]::White })
            Add-Digits $g $textBrush $value ($n / 2) ($n / 2) ($n * 0.76) ($n * 0.6)
            $path.Dispose(); $textBrush.Dispose()
        }
        'pie' {
            # круг-сектор: заполнено столько, сколько заряда
            $d = [float]($n - 2)
            $g.FillEllipse($track, [float]1, [float]1, $d, $d)
            if ($value -ge 100) { $g.FillEllipse($brush, [float]1, [float]1, $d, $d) }
            elseif ($value -gt 0) { $g.FillPie($brush, [float]1, [float]1, $d, $d, [float]-90, [float](3.6 * $value)) }
        }
        default {
            $w = [Math]::Max(1.6, $n * 0.085)
            $pen = New-Object Drawing.Pen $track, $w
            $g.DrawEllipse($pen, [float]($w / 2), [float]($w / 2), [float]($n - $w), [float]($n - $w))
            $arc = New-Object Drawing.Pen $color, $w
            if ($value -gt 0) { $g.DrawArc($arc, [float]($w / 2), [float]($w / 2), [float]($n - $w), [float]($n - $w), [float]-90, [float](3.6 * $value)) }
            Add-Digits $g $white $value ($n / 2) ($n / 2) ($n * 0.56) ($n * 0.42)
            $pen.Dispose(); $arc.Dispose()
        }
    }
    $new = $bmp.GetHicon()
    $icon.Icon = [Drawing.Icon]::FromHandle($new)
    if ($script:handle -ne [IntPtr]::Zero) { [void][MbEngine]::DestroyIcon($script:handle) }
    $script:handle = $new
    $brush.Dispose(); $white.Dispose(); $track.Dispose(); $g.Dispose(); $bmp.Dispose()
}
# прямоугольник со скруглёнными углами
function New-RoundPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $p
}
# цифры, вписанные в прямоугольник с центром (cx, cy); чуть вытягиваются по высоте, если так крупнее
function Add-Digits($g, $brush, [int]$value, [float]$cx, [float]$cy, [float]$maxW, [float]$maxH) {
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $family = New-Object Drawing.FontFamily 'Segoe UI'
    $path.AddString([string]$value, $family, [int][Drawing.FontStyle]::Bold, 100,
        (New-Object Drawing.PointF 0, 0), [Drawing.StringFormat]::GenericTypographic)
    $box = $path.GetBounds()
    $sx = [Math]::Min($maxW / $box.Width, $maxH / $box.Height)
    $sy = [Math]::Min($maxH / $box.Height, $sx * 1.4)
    $m = New-Object Drawing.Drawing2D.Matrix
    $m.Translate($cx, $cy)
    $m.Scale($sx, $sy)
    $m.Translate(-($box.X + $box.Width / 2), -($box.Y + $box.Height / 2))
    $path.Transform($m)
    $g.FillPath($brush, $path)
    $path.Dispose(); $family.Dispose(); $m.Dispose()
}

# ---- датчики и история
$script:history30 = New-Object System.Collections.ArrayList
$script:sample = $null
$script:ghz = $null
$script:load = $null
$script:lastTick = Get-Date
$counters = New-Object MbCounters
$baseMhz = (Get-CimInstance Win32_Processor | Select-Object -First 1).MaxClockSpeed
$script:tickNo = 0
$script:lastPlugged = $null
function Step-Sensors {
    $temp = $engine.TempCpu; $watts = -1
    if ($cpu) {
        try { $temp = $cpu.Temperature(); $watts = $cpu.Watts() } catch { }
    }
    $c = $counters.Read()
    if ($c[0] -ge 0) { $script:ghz = [Math]::Round($baseMhz * $c[0] / 100000, 2) }
    if ($c[1] -ge 0) { $script:load = [int]$c[1] }
    $script:sample = [pscustomobject]@{ Time = Get-Date; Temp = $temp; Watts = [Math]::Round($watts, 1)
        Rpm = $engine.FanRpm; Fan = $engine.FanPercent; Battery = $engine.Real; Volt = $engine.Millivolts / 1000
        Board = $engine.TempBoard; Ghz = $script:ghz; Load = $script:load; Plugged = $engine.Plugged }
    [void]$script:history30.Add($script:sample)
    # точка кривой кулера: ШИМ не менялся 10 секунд, и обороты двух последних замеров отличаются меньше чем на 5 %
    $pwmNow = [int]$engine.FanPercent
    if ($pwmNow -ne $script:fanPwm) { $script:fanPwm = $pwmNow; $script:fanSince = Get-Date; $script:fanPrev = 0 }
    elseif ($pwmNow -ge 30 -and $engine.FanRpm -gt 500 -and ((Get-Date) - $script:fanSince).TotalSeconds -ge 10) {
        $rpmNow = [int]$engine.FanRpm
        if ($script:fanPrev -gt 0 -and [Math]::Abs($rpmNow - $script:fanPrev) -lt $rpmNow * 0.05 -and $script:fanCurve[$pwmNow] -ne $rpmNow) {
            $script:fanCurve[$pwmNow] = $rpmNow; $script:fanCurveDirty = $true
        }
        $script:fanPrev = $rpmNow
    }
    if ($script:fanCurveDirty -and $script:tickNo % 60 -eq 0) { $script:fanCurveDirty = $false; Save-Settings }
    while ($script:history30.Count -gt 1800) { $script:history30.RemoveAt(0) }
}

# =====  7б. Журнал питания: сон, гибернация, перерывы в работе значка  =====
# Пишет в minibook-limit.log строки «Питание: ...» и в minibook-power.jsonl записи для окна «Журнал питания».
# Точность заряда 1 % (значок подменяет значения EC при удержании лимита). События Windows приводятся как есть, без разбора.
$powerLog = Join-Path $dataDir 'minibook-power.jsonl'
$powerLast = Join-Path $dataDir 'minibook-power-last.json'
[MbPowerWatch]::Start()
$script:pwSnap = $null
$script:pwSusp = $null
$script:pwPending = $null
$script:pwStartDone = $false
function Get-PowerNow { [pscustomobject]@{ T = Get-Date; Real = [int]$engine.Real; Mv = [int]$engine.Millivolts; Ac = [bool]$engine.Plugged } }
function Get-PowerEvents($since, $until) {
    $found = @()
    try {
        $ids = 1, 12, 13, 27, 41, 42, 107, 109, 506, 507, 1074, 6008
        $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; EndTime = $until; Id = $ids } -ErrorAction Stop
        foreach ($e in @($ev | Sort-Object TimeCreated | Select-Object -First 25)) {
            $msg = ($e.Message -split "`r?`n")[0]
            if ($msg.Length -gt 110) { $msg = $msg.Substring(0, 110) }
            $fields = (($e.Properties | Select-Object -First 6 | ForEach-Object { "$($_.Value)" }) -join ';')
            if ($fields.Length -gt 80) { $fields = $fields.Substring(0, 80) }
            $found += ('{0} {1}/{2}: {3} [{4}]' -f $e.TimeCreated.ToString('HH:mm:ss'), $e.ProviderName.Replace('Microsoft-Windows-', ''), $e.Id, $msg, $fields)
        }
    } catch { }
    $found
}
function Add-PowerRecord($kind, $since, $until, $first, $last, $lines) {
    $span = [Math]::Round(($until - $since).TotalMinutes, 1)
    $rec = [ordered]@{ Kind = $kind; From = $since.ToString('s'); To = $until.ToString('s'); Min = $span; Pct0 = $first.Real; Pct1 = $last.Real
        Mv0 = $first.Mv; Mv1 = $last.Mv; Ac0 = $first.Ac; Ac1 = $last.Ac; Events = @($lines) }
    Add-Content -Path $powerLog -Value ($rec | ConvertTo-Json -Compress -Depth 3) -Encoding UTF8
    $rate = if ($span -ge 10) { ' ({0:N2} %/ч)' -f (($last.Real - $first.Real) * 60 / $span) } else { '' }
    $engine.Log(('Питание: {0}, {1} - {2} ({3:N0} мин), заряд {4} -> {5} %{6}, кабель {7} -> {8}' -f $kind, $since.ToString('dd.MM HH:mm'), $until.ToString('HH:mm'), $span, $first.Real, $last.Real, $rate, $first.Ac, $last.Ac))
    foreach ($l in @($lines | Select-Object -First 8)) { $engine.Log('  событие Windows ' + $l) }
}
function Step-Power {
    if ($engine.Real -lt 0) { return }
    $now = Get-PowerNow
    $item = $null
    while ([MbPowerWatch]::Events.TryDequeue([ref]$item)) {
        if ($item[1] -eq 'Suspend') { $script:pwSusp = @{ T = $item[0]; Snap = $script:pwSnap } }
        elseif ($item[1] -eq 'Resume' -and $script:pwSusp) {
            $script:pwPending = @{ Susp = $script:pwSusp; Resume = $item[0]; Due = (Get-Date).AddSeconds(6) }
            $script:pwSusp = $null
        }
    }
    if ($script:pwPending -and (Get-Date) -ge $script:pwPending.Due) {
        $pend = $script:pwPending; $script:pwPending = $null
        $first = $pend.Susp.Snap; if (-not $first) { $first = $now }
        Add-PowerRecord 'сон или гибернация' $pend.Susp.T $pend.Resume $first $now (Get-PowerEvents $pend.Susp.T.AddMinutes(-1) $pend.Resume.AddSeconds(20))
    }
    if (-not $script:pwStartDone) {
        $script:pwStartDone = $true
        try {
            if (Test-Path $powerLog) {
                $all = @(Get-Content $powerLog -Encoding UTF8)
                if ($all.Count -gt 2000) { $all | Select-Object -Last 1000 | Set-Content $powerLog -Encoding UTF8 }
            }
            if (Test-Path $powerLast) {
                $prev = Get-Content $powerLast -Raw | ConvertFrom-Json
                $t0 = [datetime]$prev.T
                if (((Get-Date) - $t0).TotalMinutes -ge 2) {
                    $first = [pscustomobject]@{ T = $t0; Real = [int]$prev.Real; Mv = [int]$prev.Mv; Ac = [bool]$prev.Ac }
                    Add-PowerRecord 'значок не работал (выключение, перезагрузка или остановка значка)' $t0 (Get-Date) $first $now (Get-PowerEvents $t0.AddMinutes(-1) (Get-Date))
                }
            }
        } catch { $engine.Log("Журнал питания: $($_.Exception.Message)") }
    }
    if ($script:pwSnap -and $script:pwSnap.Ac -ne $now.Ac) {
        $engine.Log(('Кабель {0}: заряд {1} %' -f $(if ($now.Ac) { 'подключён' } else { 'отключён' }), $now.Real))
    }
    if ($script:tickNo % 15 -eq 0) {
        try { [pscustomobject]@{ T = $now.T.ToString('s'); Real = $now.Real; Mv = $now.Mv; Ac = $now.Ac } | ConvertTo-Json -Compress | Set-Content $powerLast -Encoding UTF8 } catch { }
    }
    $script:pwSnap = $now
}
function Show-PowerLog {
    if ($script:pwWin -and -not $script:pwWin.IsDisposed) { $script:pwWin.Activate(); return }
    $rows = @()
    if (Test-Path $powerLog) {
        foreach ($ln in @(Get-Content $powerLog -Encoding UTF8 | Select-Object -Last 60)) { try { $rows += ($ln | ConvertFrom-Json) } catch { } }
    }
    $sb = New-Object Text.StringBuilder
    [void]$sb.AppendLine('Записи сна, гибернации и перерывов в работе значка. Заряд с точностью 1 %.')
    $stat = @{}
    foreach ($r in $rows) {
        if (-not $r.Ac0 -and -not $r.Ac1 -and $r.Min -ge 30 -and ([datetime]$r.From) -gt (Get-Date).AddDays(-14)) {
            $k = [string]$r.Kind
            if (-not $stat[$k]) { $stat[$k] = @{ D = 0.0; H = 0.0 } }
            $stat[$k].D += ($r.Pct1 - $r.Pct0); $stat[$k].H += $r.Min / 60.0
        }
    }
    foreach ($k in $stat.Keys) {
        [void]$sb.AppendLine(('На батарее за 14 дней, {0}: {1:N1} % за {2:N1} ч = {3:N2} %/ч' -f $k, $stat[$k].D, $stat[$k].H, ($stat[$k].D / [Math]::Max($stat[$k].H, 0.01))))
    }
    [void]$sb.AppendLine('')
    $n = 0
    $shown = @($rows | Select-Object -Last 40)
    [array]::Reverse($shown)
    foreach ($r in $shown) {
        $n++
        $rate = if ($r.Min -ge 10) { ' {0:N2} %/ч' -f (($r.Pct1 - $r.Pct0) * 60 / $r.Min) } else { '' }
        [void]$sb.AppendLine(('{0:dd.MM HH:mm} - {1:HH:mm}  {2,6:N0} мин  {3,3} -> {4,3} %{5}  кабель {6} -> {7}  {8}' -f [datetime]$r.From, [datetime]$r.To, $r.Min, $r.Pct0, $r.Pct1, $rate, $r.Ac0, $r.Ac1, $r.Kind))
        if ($n -le 6) { foreach ($e in @($r.Events | Select-Object -First 5)) { [void]$sb.AppendLine('      ' + $e) } }
    }
    if ($rows.Count -eq 0) { [void]$sb.AppendLine('Записей пока нет: они появятся после сна, гибернации или перезапуска.') }
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: журнал питания'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f.ClientSize = New-Object Drawing.Size ([int](820 * $scale)), ([int](540 * $scale))
    $f.StartPosition = 'CenterScreen'
    $tb = New-Object Windows.Forms.TextBox
    $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = 'Both'; $tb.WordWrap = $false
    $tb.Font = New-Object Drawing.Font 'Consolas', 9.5
    $tb.Dock = 'Fill'
    $tb.Text = $sb.ToString()
    $b = New-Object Windows.Forms.Button
    $b.Text = 'Открыть папку журналов'
    $b.Dock = 'Bottom'; $b.Height = [int](36 * $scale)
    $b.add_Click({ Start-Process explorer.exe $dataDir })
    $f.Controls.Add($tb); $f.Controls.Add($b)
    $script:pwWin = $f
    $f.Show()
}

# =====  8. То, что выполняется само раз в секунду  =====
# ---- экран, лимиты мощности, калибровка
function Step-Settings {
    # долгий разрыв между тиками значит, что ноутбук спал
    if (((Get-Date) - $script:lastTick).TotalSeconds -gt 30) {
        $engine.Log('Вышли из сна: проверяю настройки')
        if ($engine.Limit -and -not $engine.FullOnce -and $engine.Real -gt $engine.Limit + 1) {
            $icon.ShowBalloonTip(15000, 'MiniBook', "Во сне заряд поднялся до $($engine.Real) % (лимит $($engine.Limit) %). $(if ($st.Discharge) { 'Опускаю разрядом.' } else { 'Включите «Выше лимита: разряжать от сети».' })", 'Warning')
        }
        $script:lastPlugged = $null
        $script:history30.Clear()
        if ($script:uvActive) {
            try { Set-Undervolt $script:uvActive } catch { $engine.Log($_.Exception.Message) }
        }
    }
    $script:lastTick = Get-Date
    if ($script:test) { [MbEngine]::Awake($true, $true) }
    else { [MbEngine]::Awake($false, [bool]($st.StayAwake -and $engine.Plugged -and $engine.Limit -and -not $engine.FullOnce)) }
    if ($engine.Real -ge 0 -and $script:lastPlugged -ne $engine.Plugged) {
        $script:lastPlugged = $engine.Plugged
        $hz = [int]$(if (-not $st.HzSplit) { $st.HzOne } elseif ($engine.Plugged) { $st.HzAc } else { $st.HzDc })
        if ($hz -gt 0 -and -not [MbScreen]::Set($hz)) { $engine.Log("Не удалось включить $hz Гц") }
    }
    if ($script:tickNo % 10 -eq 0 -and [int]$st.BrightDc -gt 0 -and -not $engine.Plugged) {
        try {
            $now = (Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBrightness).CurrentBrightness
            if ($now -gt [int]$st.BrightDc) {
                Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBrightnessMethods |
                    Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{ Timeout = [uint32]1; Brightness = [byte]$st.BrightDc } | Out-Null
            }
        } catch { }
    }
    # прошивка, сон или ThrottleStop могут вернуть свои лимиты: проверяем раз в 10 секунд
    if ($cpu -and [double]$st.Pl1 -gt 0 -and $script:tickNo % 10 -eq 0) {
        try {
            if ([Math]::Abs($cpu.Pl1() - $st.Pl1) -gt 0.2 -or [Math]::Abs($cpu.Pl2() - $st.Pl2) -gt 0.2) {
                $engine.Log(('Лимиты были {0}/{1} Вт, возвращаю {2}/{3}' -f $cpu.Pl1(), $cpu.Pl2(), $st.Pl1, $st.Pl2))
                $cpu.SetLimits($st.Pl1, $st.Pl2)
            }
        } catch { $engine.Log($_.Exception.Message) }
    }
    switch ([int]$st.Calib) {
        1 {
            $engine.FullOnce = $true
            if ($engine.Plugged -and $engine.Real -ge 100) {
                $st.Calib = 2; Save-Settings
                $icon.ShowBalloonTip(20000, 'Калибровка, шаг 2 из 3', 'Заряжено. Отключите кабель и пользуйтесь ноутбуком, пока не останется 7 %.', 'Info')
            }
        }
        2 {
            if (-not $engine.Plugged -and $engine.Real -ge 1 -and $engine.Real -le 7) {
                $st.Calib = 3; Save-Settings
                $icon.ShowBalloonTip(20000, 'Калибровка, шаг 3 из 3', 'Подключите зарядку и не отключайте до 100 %.', 'Warning')
            }
        }
        3 {
            $engine.FullOnce = $true
            if ($engine.Plugged -and $engine.Real -ge 100) {
                $st.Calib = 0; $engine.FullOnce = $false; Save-Settings
                $icon.ShowBalloonTip(20000, 'Калибровка завершена', 'Дальше снова действует ваш лимит.', 'Info')
            }
        }
    }
}

# ---- мини-оверлей
$script:hud = $null
function Show-Hud {
    if (-not $st.Hud) {
        if ($script:hud) { $script:hud.Close(); $script:hud = $null }
        return
    }
    if ($script:hud -and -not $script:hud.IsDisposed) { return }
    $f = New-Object Windows.Forms.Form
    $f.FormBorderStyle = 'None'
    $f.TopMost = $true
    $f.ShowInTaskbar = $false
    $f.StartPosition = 'Manual'
    $f.Location = New-Object Drawing.Point ([int]$st.HudX), ([int]$st.HudY)
    $f.BackColor = [Drawing.Color]::FromArgb(25, 25, 28)
    $f.Opacity = 0.85
    $f.AutoSize = $true
    $f.AutoSizeMode = 'GrowAndShrink'
    $l = New-Object Windows.Forms.Label
    $l.AutoSize = $true
    $l.Font = New-Object Drawing.Font 'Consolas', 10
    $l.ForeColor = [Drawing.Color]::White
    $l.Padding = New-Object Windows.Forms.Padding 8
    # перетаскивание мышью, двойной щелчок закрывает
    $l.add_MouseDown({ param($sender, $e) $script:drag = $e.Location })
    $l.add_MouseMove({ param($sender, $e)
        if ($e.Button -eq 'Left') {
            $script:hud.Location = New-Object Drawing.Point ($script:hud.Left + $e.X - $script:drag.X), ($script:hud.Top + $e.Y - $script:drag.Y)
        }
    })
    $l.add_MouseUp({ $st.HudX = $script:hud.Left; $st.HudY = $script:hud.Top; Save-Settings })
    $l.add_DoubleClick({ $st.Hud = $false; Save-Settings; Show-Hud })
    $f.Controls.Add($l)
    $script:hud = $f
    $script:hudLabel = $l
    $f.Show()
    Update-Hud
}
function Update-Hud {
    if (-not $script:hud -or $script:hud.IsDisposed -or -not $script:sample) { return }
    $s = $script:sample
    $lines = @()
    if (Test-Field 'HudFields' 'temp') { $lines += 'CPU     {0} °C' -f $s.Temp }
    if (Test-Field 'HudFields' 'power') { $lines += 'Мощн.   {0}' -f $(if ($s.Watts -ge 0) { '{0:N1} Вт' -f $s.Watts } else { '-- Вт' }) }
    if (Test-Field 'HudFields' 'freq') { $lines += 'Частота {0:N2} ГГц' -f $s.Ghz }
    if (Test-Field 'HudFields' 'load') { $lines += 'Загр.   {0} %' -f $s.Load }
    if (Test-Field 'HudFields' 'rpm') { $lines += 'Кулер   {0} об/мин {1} %' -f $s.Rpm, $s.Fan }
    if (Test-Field 'HudFields' 'battery') { $lines += 'Заряд   {0} %' -f $s.Battery }
    if (Test-Field 'HudFields' 'volt') { $lines += 'АКБ     {0:N2} В' -f $s.Volt }
    if (Test-Field 'HudFields' 'board') { $lines += 'Плата   {0} °C' -f $s.Board }
    if (-not $lines) { $lines = @('Ничего не выбрано') }
    $script:hudLabel.Text = $lines -join "`r`n"
}

# ---- окно графиков
$script:stats = $null
function Get-DrainText {
    $count = $script:history30.Count
    $k = $count
    while ($k -gt 0 -and -not $script:history30[$k - 1].Plugged) { $k-- }   # начало работы от батареи
    if ($count - $k -lt 2) { return 'Расход батареи: появится при работе от аккумулятора.' }
    $first = $script:history30[$k]
    $latest = $script:history30[$count - 1]
    $hours = ($latest.Time - $first.Time).TotalHours
    $used = $first.Battery - $latest.Battery
    if ($hours -lt (1 / 12) -or $used -lt 2) { return 'Расход батареи: считаю, нужно хотя бы 5 минут и 2 %.' }
    'Расход всего ноутбука: {0:N1} %/ч, примерно {1:N1} Вт (оценка по паспортным 28,9 Вт·ч)' -f ($used / $hours), ($used / 100 * 28.9 / $hours)
}
function Draw-Chart($g, $x, [float]$top, [float]$width, [float]$height) {
    $font = $script:stats.Font
    $grid = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(70, 70, 75)), 1
    $g.DrawRectangle($grid, [float]8, [float]($top + 20), [float]($width - 16), [float]($height - 26))
    $count = $script:history30.Count
    $last = if ($count) { $script:history30[$count - 1].($x.Field) } else { '' }
    $g.DrawString("$($x.Name): $last   (шкала 0-$($x.Max))", $font, [Drawing.Brushes]::White, [float]8, $top)
    $from = [Math]::Max(0, $count - 600)
    $points = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    $skip = [Math]::Max(1, [int][Math]::Ceiling(($count - $from) / 150))
    for ($i = $from; $i -lt $count; $i += $skip) {
        $raw = $script:history30[$i].($x.Field)
        if ($null -eq $raw) { continue }
        $v = [Math]::Max(0, [Math]::Min($x.Max, [double]$raw))
        $px = 8 + ($width - 16) * ($i - $from) / [Math]::Max(1, $count - $from - 1)
        $py = $top + $height - 6 - ($height - 26) * $v / $x.Max
        $points.Add((New-Object Drawing.PointF ([float]$px), ([float]$py)))
    }
    if ($points.Count -gt 1) {
        $pen = New-Object Drawing.Pen ([Drawing.Color]::FromName($x.Color)), 2
        $g.DrawLines($pen, $points.ToArray())
        $pen.Dispose()
    }
    $grid.Dispose()
}
function Show-Stats {
    if ($script:stats -and -not $script:stats.IsDisposed) { $script:stats.Activate(); return }
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: графики за 10 минут'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 9
    $f.AutoScaleMode = 'None'
    $area = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $f.ClientSize = New-Object Drawing.Size ([int](500 * $scale)), ([int][Math]::Min(600 * $scale, $area.Height - 60))
    $f.StartPosition = 'CenterScreen'
    $f.BackColor = [Drawing.Color]::FromArgb(25, 25, 28)
    $f.ForeColor = [Drawing.Color]::White
    $canvas = New-Object Windows.Forms.PictureBox
    $canvas.Dock = 'Fill'
    $canvas.add_Paint({ param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $w = $sender.ClientSize.Width
        $shown = @($sensors | Where-Object { Test-Field 'ChartFields' $_.Key })
        $noteHeight = 70
        $h = ($sender.ClientSize.Height - $noteHeight) / [Math]::Max(1, $shown.Count)
        $top = 0
        foreach ($x in $shown) { Draw-Chart $g $x $top $w $h; $top += $h }
        $g.DrawString((Get-DrainText), $script:stats.Font, [Drawing.Brushes]::Silver,
            (New-Object Drawing.RectangleF ([float]8), ([float]($sender.ClientSize.Height - $noteHeight + 4)), ([float]($w - 16)), ([float]$noteHeight)))
    })
    $pick = New-Object Windows.Forms.FlowLayoutPanel
    $pick.Dock = 'Top'
    $pick.AutoSize = $true
    foreach ($x in $sensors) {
        $box = New-Object Windows.Forms.CheckBox
        $box.Text = $x.Name -replace ',', ''
        $box.Tag = $x.Key
        $box.AutoSize = $true
        $box.Checked = Test-Field 'ChartFields' $x.Key
        $box.add_CheckedChanged({ param($sender, $e) Switch-Field 'ChartFields' ([string]$sender.Tag); $script:canvas.Invalidate() })
        $pick.Controls.Add($box)
    }
    $save = New-Object Windows.Forms.Button
    $save.Dock = 'Bottom'
    $save.Height = [int](34 * $scale)
    $save.Text = 'Сохранить историю за 30 минут в CSV на рабочий стол'
    $save.ForeColor = [Drawing.Color]::Black
    $save.BackColor = [Drawing.SystemColors]::Control
    $save.add_Click({
        $file = Join-Path ([Environment]::GetFolderPath('Desktop')) ('minibook-stats-{0:yyyyMMdd-HHmm}.csv' -f (Get-Date))
        $script:history30 | Export-Csv $file -NoTypeInformation -Encoding UTF8
        $icon.ShowBalloonTip(5000, 'MiniBook', "Сохранено: $file", 'Info')
    })
    $f.Controls.Add($canvas)
    $f.Controls.Add($pick)
    $f.Controls.Add($save)
    $f.add_FormClosed({ $script:stats = $null })
    $script:stats = $f
    $script:canvas = $canvas
    $f.Show()
}

# =====  9. Андервольт (на ноутбуке процессор значение не принимает)  =====
# ---- андервольт
# метка на диске: если после изменения напряжения ноутбук завис, при следующем запуске не применяем
$uvMarker = Join-Path $dataDir 'minibook-undervolt.pending'
$script:uvActive = 0
$script:uvSince = $null
if (Test-Path $uvMarker) {
    Remove-Item $uvMarker
    $st.UvStart = $false
    $engine.Log("Прошлый андервольт $($st.Uv) мВ не продержался 5 минут: автоприменение выключено")
}
function Set-Undervolt([int]$mv) {
    if (-not $cpu) { throw 'Нужен IntelMSR.bin рядом со скриптом.' }
    if ($mv -lt 0) {
        $f = [IO.File]::Create($uvMarker); $f.WriteByte(1); $f.Flush($true); $f.Close()
    }
    $cpu.SetOffset(0, $mv)
    $cpu.SetOffset(2, $mv)
    $core = $cpu.Offset(0); $cache = $cpu.Offset(2)
    $engine.Log("Андервольт: задано $mv мВ, процессор сообщает ядра=$core кэш=$cache")
    if ([Math]::Abs($core - $mv) -gt 2) {
        Remove-Item $uvMarker -ErrorAction SilentlyContinue
        $script:uvActive = 0
        $why = if ((Get-CimInstance Win32_ComputerSystem).HypervisorPresent) {
            'Работает гипервизор Windows (изоляция ядра, WSL2, Hyper-V): он не пропускает изменение напряжения.'
        } else { 'Гипервизор не работает, значит мешает прошивка или сам процессор.' }
        throw "Процессор не принял значение (сейчас $core мВ). $why Подробнее: шаг 3 документации."
    }
    $script:uvActive = $mv
    $script:uvSince = if ($mv -lt 0) { Get-Date } else { $null }
    if ($mv -eq 0) { Remove-Item $uvMarker -ErrorAction SilentlyContinue }
}
function Step-Undervolt {
    if ($script:uvSince -and ((Get-Date) - $script:uvSince).TotalMinutes -ge 5) {
        Remove-Item $uvMarker -ErrorAction SilentlyContinue
        $script:uvSince = $null
    }
}
function Show-Undervolt {
    if (-not $cpu) {
        [void][Windows.Forms.MessageBox]::Show('Положите IntelMSR.bin рядом со скриптом и перезапустите значок.', 'MiniBook')
        return
    }
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: андервольт'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedDialog'
    $f.ClientSize = New-Object Drawing.Size ([int](400 * $scale)), ([int](320 * $scale))
    $script:uvLabel = New-Object Windows.Forms.Label
    $script:uvLabel.SetBounds([int](12 * $scale), [int](8 * $scale), [int](376 * $scale), [int](24 * $scale))
    $script:uvBar = New-Object Windows.Forms.TrackBar
    $script:uvBar.Minimum = 0; $script:uvBar.Maximum = 25   # шаг 5 мВ
    $script:uvBar.Value = [Math]::Min(25, [int](-[int]$st.Uv / 5))
    $script:uvBar.SetBounds([int](12 * $scale), [int](34 * $scale), [int](376 * $scale), [int](45 * $scale))
    $script:uvLabel.Text = "Снизить напряжение на: $($script:uvBar.Value * 5) мВ"
    $script:uvBar.add_ValueChanged({ $script:uvLabel.Text = "Снизить напряжение на: $($script:uvBar.Value * 5) мВ" })
    $script:uvInfo = New-Object Windows.Forms.Label
    $script:uvInfo.SetBounds([int](12 * $scale), [int](84 * $scale), [int](376 * $scale), [int](110 * $scale))
    try { $now = "Сейчас: $($cpu.Offset(0)) мВ." } catch { $now = $_.Exception.Message }
    $script:uvInfo.Text = "$now Начинайте с 30 мВ и прибавляйте по 10, проверяя под нагрузкой. Слишком много: зависание или синий экран, перезагрузка всё сбрасывает. Несохранённую работу закройте."
    $script:uvBoot = New-Object Windows.Forms.CheckBox
    $script:uvBoot.Text = 'Применять при запуске (после проверки)'
    $script:uvBoot.Checked = [bool]$st.UvStart
    $script:uvBoot.SetBounds([int](12 * $scale), [int](198 * $scale), [int](376 * $scale), [int](28 * $scale))
    $script:uvBoot.add_CheckedChanged({ $st.UvStart = $script:uvBoot.Checked; Save-Settings })
    $apply = New-Object Windows.Forms.Button
    $apply.Text = 'Применить'
    $apply.SetBounds([int](12 * $scale), [int](234 * $scale), [int](376 * $scale), [int](32 * $scale))
    $apply.add_Click({
        try {
            $mv = -5 * $script:uvBar.Value
            $st.Uv = $mv; Save-Settings
            Set-Undervolt $mv
            $script:uvInfo.Text = "Принято: $mv мВ. Теперь нагрузите ноутбук (Cinebench 10 минут) и посмотрите, стабилен ли он."
        } catch { $script:uvInfo.Text = $_.Exception.Message }
    })
    $reset = New-Object Windows.Forms.Button
    $reset.Text = 'Вернуть 0 мВ'
    $reset.SetBounds([int](12 * $scale), [int](274 * $scale), [int](376 * $scale), [int](32 * $scale))
    $reset.add_Click({
        try {
            $st.Uv = 0; $script:uvBoot.Checked = $false; Save-Settings
            Set-Undervolt 0; $script:uvBar.Value = 0
            $script:uvInfo.Text = 'Напряжение заводское.'
        } catch { $script:uvInfo.Text = $_.Exception.Message }
    })
    $f.Controls.AddRange(@($script:uvLabel, $script:uvBar, $script:uvInfo, $script:uvBoot, $apply, $reset))
    $f.Show()
}

# ---- окно лимитов мощности
# ---- кулер: связь процента и оборотов по измеренной кривой
function Get-FanPoints { @($script:fanCurve.GetEnumerator() | Sort-Object { [int]$_.Key }) }
function Get-FanRpmAt([double]$pct) {
    $pts = Get-FanPoints
    if ($pts.Count -lt 2) { return $null }
    $i = 0
    while ($i -lt $pts.Count - 2 -and $pct -gt [int]$pts[$i + 1].Key) { $i++ }
    $x0 = [double]$pts[$i].Key; $y0 = [double]$pts[$i].Value; $x1 = [double]$pts[$i + 1].Key; $y1 = [double]$pts[$i + 1].Value
    [int][Math]::Max(0, $y0 + ($y1 - $y0) * ($pct - $x0) / ($x1 - $x0))
}
function Get-FanPctAt([double]$rpm) {
    $pts = Get-FanPoints
    if ($pts.Count -lt 2) { return $null }
    $best = $null
    for ($i = 0; $i -lt $pts.Count - 1; $i++) {
        $x0 = [double]$pts[$i].Key; $y0 = [double]$pts[$i].Value; $x1 = [double]$pts[$i + 1].Key; $y1 = [double]$pts[$i + 1].Value
        if ($y1 -eq $y0) { continue }
        $x = $x0 + ($x1 - $x0) * ($rpm - $y0) / ($y1 - $y0)
        $inside = $rpm -ge [Math]::Min($y0, $y1) -and $rpm -le [Math]::Max($y0, $y1)
        if ($inside -or $null -eq $best) { $best = $x }
        if ($inside) { break }
    }
    if ($null -eq $best) { return $null }
    [int][Math]::Max(30, [Math]::Min(72, [Math]::Round($best)))
}
function Show-FanDialog {
    if ($script:fanForm -and -not $script:fanForm.IsDisposed) { $script:fanForm.Activate(); return }
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: свои обороты кулера'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false
    $f.ClientSize = New-Object Drawing.Size ([int](400 * $scale)), ([int](250 * $scale))
    function New-Label([string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
        $l = New-Object Windows.Forms.Label
        $l.Text = $text; $l.SetBounds([int]($x * $scale), [int]($y * $scale), [int]($w * $scale), [int]($h * $scale)); $f.Controls.Add($l); $l
    }
    $curMode = [int]$engine.FanMode
    $curPct = if ($curMode -eq 3) { [int]$engine.FanValue } else { [int]$engine.FanPercent }
    $curPct = [Math]::Max(30, [Math]::Min(72, $curPct))
    [void](New-Label 'Мощность кулера, %' 12 14 190 24)
    $script:fanPct = New-Object Windows.Forms.NumericUpDown
    $script:fanPct.Minimum = 30; $script:fanPct.Maximum = 72; $script:fanPct.Value = $curPct
    $script:fanPct.SetBounds([int](210 * $scale), [int](12 * $scale), [int](100 * $scale), [int](28 * $scale))
    $f.Controls.Add($script:fanPct)
    [void](New-Label 'Обороты, об/мин' 12 52 190 24)
    $script:fanRpmBox = New-Object Windows.Forms.NumericUpDown
    $script:fanRpmBox.Minimum = 500; $script:fanRpmBox.Maximum = 8000; $script:fanRpmBox.Increment = 50
    $first = Get-FanRpmAt $curPct
    $script:fanRpmBox.Value = [Math]::Max(500, [Math]::Min(8000, $(if ($null -ne $first) { $first } else { 3000 })))
    $script:fanRpmBox.SetBounds([int](210 * $scale), [int](50 * $scale), [int](100 * $scale), [int](28 * $scale))
    $f.Controls.Add($script:fanRpmBox)
    $script:fanHint = New-Label '' 12 92 376 70
    $script:fanSync = $false
    $script:fanUpdateHint = {
        $n = $script:fanCurve.Count
        $script:fanRpmBox.Enabled = $n -ge 2
        $script:fanHint.Text = if ($n -ge 2) {
            "Соответствие % и об/мин взято из измерений на этом ноутбуке (точек: $n). Меняете одно, другое пересчитывается. От 75 °C кулер всё равно на максимуме."
        } else {
            'Соответствия % и об/мин пока нет: значок запишет его сам, когда кулер поработает на разных значениях, или нажмите «Измерить» (около минуты, кулер пройдёт 30, 40, 50, 60 и 72 %).'
        }
    }
    & $script:fanUpdateHint
    $script:fanPct.add_ValueChanged({
        if ($script:fanSync) { return }
        $script:fanSync = $true
        $r = Get-FanRpmAt $script:fanPct.Value
        if ($null -ne $r) { $script:fanRpmBox.Value = [Math]::Max(500, [Math]::Min(8000, $r)) }
        $script:fanSync = $false
    })
    $script:fanRpmBox.add_ValueChanged({
        if ($script:fanSync) { return }
        $script:fanSync = $true
        $p = Get-FanPctAt $script:fanRpmBox.Value
        if ($null -ne $p) { $script:fanPct.Value = $p }
        $script:fanSync = $false
    })
    $script:fanMeasureBtn = New-Object Windows.Forms.Button
    $script:fanMeasureBtn.Text = 'Измерить (около минуты)'
    $script:fanMeasureBtn.SetBounds([int](12 * $scale), [int](170 * $scale), [int](376 * $scale), [int](32 * $scale))
    $f.Controls.Add($script:fanMeasureBtn)
    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'OK'; $ok.SetBounds([int](12 * $scale), [int](208 * $scale), [int](184 * $scale), [int](32 * $scale))
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Отмена'; $cancel.SetBounds([int](204 * $scale), [int](208 * $scale), [int](184 * $scale), [int](32 * $scale))
    $f.Controls.Add($ok); $f.Controls.Add($cancel)
    $script:fanOk = $ok

    # измерение: кулер по очереди ставится на 30, 40, 50, 60 и 72 %; точки пишет Step-Sensors
    $script:fanMeasure = $null
    $script:fanMeasureTimer = New-Object Windows.Forms.Timer
    $script:fanMeasureTimer.Interval = 1000
    $script:fanStopMeasure = {
        $script:fanMeasureTimer.Stop()
        if ($script:fanMeasure) { Set-Fan $script:fanMeasure.OldMode $script:fanMeasure.OldValue; $script:fanMeasure = $null }
        $script:fanMeasureBtn.Text = 'Измерить (около минуты)'
        $script:fanPct.Enabled = $true; $script:fanOk.Enabled = $true
        & $script:fanUpdateHint
    }
    $script:fanMeasureTimer.add_Tick({
        $m = $script:fanMeasure
        if (-not $m) { return }
        if ($m.Left -le 0) {
            $m.Idx++
            if ($m.Idx -ge $m.Steps.Count) { & $script:fanStopMeasure; return }
            Set-Fan 3 $m.Steps[$m.Idx]; $m.Left = 14
        } else { $m.Left-- }
        $script:fanMeasureBtn.Text = ('Измеряю {0} %, осталось {1} с (нажмите, чтобы прервать)' -f $m.Steps[$m.Idx], ($m.Left + ($m.Steps.Count - $m.Idx - 1) * 14))
    })
    $script:fanMeasureBtn.add_Click({
        if ($script:fanMeasure) { & $script:fanStopMeasure; return }
        $script:fanMeasure = @{ Steps = @(30, 40, 50, 60, 72); Idx = 0; Left = 14; OldMode = [int]$engine.FanMode; OldValue = [int]$engine.FanValue }
        $script:fanPct.Enabled = $false; $script:fanOk.Enabled = $false
        Set-Fan 3 30
        $script:fanMeasureTimer.Start()
    })
    $ok.add_Click({
        $v = [int]$script:fanPct.Value
        Set-Fan 3 $v
        $script:fanForm.Close()
    })
    $cancel.add_Click({ $script:fanForm.Close() })
    $f.add_FormClosing({ if ($script:fanMeasure) { & $script:fanStopMeasure }; $script:fanMeasureTimer.Dispose() })
    $script:fanForm = $f
    $f.Show()
}
function Show-Power {
    if (-not $cpu) {
        [void][Windows.Forms.MessageBox]::Show("Положите IntelMSR.bin рядом со скриптом (тот же архив PawnIO.Modules, откуда LpcIO.bin) и перезапустите значок.", 'MiniBook')
        return
    }
    try { $now1 = $cpu.Pl1(); $now2 = $cpu.Pl2(); $locked = $cpu.Locked() }
    catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'MiniBook'); return }
    $scale = [Windows.Forms.SystemInformation]::SmallIconSize.Width / 16
    $f = New-Object Windows.Forms.Form
    $f.Text = 'MiniBook: лимит мощности'
    $f.Font = New-Object Drawing.Font 'Segoe UI', 10
    $f.AutoScaleMode = 'None'
    $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedDialog'
    $f.ClientSize = New-Object Drawing.Size ([int](400 * $scale)), ([int](370 * $scale))
    $y = 8
    $script:bars = @(); $script:caps = @()
    foreach ($row in @(@('PL1, долгий лимит', 4, 25, $now1), @('PL2, короткий всплеск', 4, 30, $now2))) {
        $cap = New-Object Windows.Forms.Label
        $cap.SetBounds([int](12 * $scale), [int]($y * $scale), [int](376 * $scale), [int](22 * $scale))
        $cap.Tag = $row[0]
        $bar = New-Object Windows.Forms.TrackBar
        $bar.Minimum = $row[1]; $bar.Maximum = $row[2]
        $bar.Value = [int][Math]::Max($row[1], [Math]::Min($row[2], [Math]::Round($row[3])))
        $bar.SetBounds([int](12 * $scale), [int](($y + 24) * $scale), [int](376 * $scale), [int](45 * $scale))
        $cap.Text = '{0}: {1} Вт' -f $cap.Tag, $bar.Value
        $bar.add_ValueChanged({
            for ($i = 0; $i -lt 2; $i++) { $script:caps[$i].Text = '{0}: {1} Вт' -f $script:caps[$i].Tag, $script:bars[$i].Value }
        })
        $script:bars += $bar; $script:caps += $cap
        $f.Controls.Add($cap); $f.Controls.Add($bar)
        $y += 76
    }
    $info = New-Object Windows.Forms.Label
    $info.SetBounds([int](12 * $scale), [int](164 * $scale), [int](376 * $scale), [int](120 * $scale))
    $info.Text = ('Сейчас в процессоре: {0:N0} / {1:N0} Вт.' -f $now1, $now2)
    if ($locked) { $info.Text += ' Регистр ЗАБЛОКИРОВАН до перезагрузки.' }
    if (Get-Process ThrottleStop -ErrorAction SilentlyContinue) { $info.Text += ' Запущен ThrottleStop: закройте его или снимите управление PL1/PL2 в окне TPL, иначе они будут спорить.' }
    $info.Text += ' Действует меньший из этого и динамического лимита (виден в HWiNFO). Динамический значок менять не может: снизить мощность можно, поднять выше него нельзя. ThrottleStop поднимает ещё и MMIO-лимиты (Sync MMIO), значок их пока не меняет: для повышения PL1 и PL2 используйте ThrottleStop.'
    $f.Controls.Add($info)
    $apply = New-Object Windows.Forms.Button
    $apply.Text = 'Применить и запомнить'
    $apply.SetBounds([int](12 * $scale), [int](290 * $scale), [int](376 * $scale), [int](32 * $scale))
    $apply.add_Click({
        try {
            $p1 = $script:bars[0].Value; $p2 = [Math]::Max($p1, $script:bars[1].Value)
            $cpu.SetLimits($p1, $p2)
            $st.Pl1 = $p1; $st.Pl2 = $p2; Save-Settings
            $engine.Log("Заданы лимиты мощности $p1/$p2 Вт")
            $icon.ShowBalloonTip(5000, 'MiniBook', "Лимиты: PL1 $p1 Вт, PL2 $p2 Вт", 'Info')
        } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'MiniBook') }
    })
    $reset = New-Object Windows.Forms.Button
    $reset.Text = 'Не управлять (вернуть как было при запуске)'
    $reset.SetBounds([int](12 * $scale), [int](328 * $scale), [int](376 * $scale), [int](32 * $scale))
    $reset.add_Click({
        $st.Pl1 = 0; $st.Pl2 = 0; Save-Settings
        try { $cpu.SetLimits($script:stock[0], $script:stock[1]) }
        catch { [void][Windows.Forms.MessageBox]::Show("Управление отключено, прежние значения вернёт перезагрузка. $($_.Exception.Message)", 'MiniBook') }
    })
    $f.Controls.Add($apply); $f.Controls.Add($reset)
    $f.Show()
}

# =====  10. Таймер, запуск и аккуратный выход  =====
# Блок finally возвращает EC, кулер и действие крышки. Если процесс снят принудительно, он не выполняется.
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$script:warned = $false
$script:cpuUsed = 0
$timer.add_Tick({
    if ($stopEvent.WaitOne(0)) {
        $engine.Log('Получен сигнал остановки')
        [Windows.Forms.Application]::ExitThread()
        return
    }
    $script:tickNo++
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        Step-Power; Step-RuntimeTest; Step-Settings; Step-Sensors; Update-Icon; Update-Window; Update-Hud
        if ($script:stats -and -not $script:stats.IsDisposed -and $script:tickNo % 3 -eq 0) { $script:canvas.Invalidate() }
    } catch { $engine.Log("Ошибка интерфейса: $($_.Exception.Message) (строка $($_.InvocationInfo.ScriptLineNumber))") }
    if ($watch.ElapsedMilliseconds -gt 400) { $engine.Log("Медленный тик интерфейса: $($watch.ElapsedMilliseconds) мс") }
    # раз в 5 минут пишем, сколько процессора берёт сам значок
    if ($script:tickNo % 300 -eq 0) {
        $used = [Diagnostics.Process]::GetCurrentProcess().TotalProcessorTime.TotalSeconds
        $engine.Log(('Нагрузка значка: {0:N1} % всего процессора, удержание={1}' -f (($used - $script:cpuUsed) / 300 / [Environment]::ProcessorCount * 100), $engine.Holding))
        $script:cpuUsed = $used
    }
    Step-Undervolt
    if ($engine.Error -and -not $script:warned) {
        $script:warned = $true
        $icon.ShowBalloonTip(10000, 'MiniBook: лимит сейчас не действует', $engine.Error, 'Warning')
    }
    if (-not $engine.Error) { $script:warned = $false }
})
try {
    $engine.Start()
    Start-Sleep -Milliseconds 300
    $icon.Visible = $true
    Update-Icon
    $timer.Start()
    Show-Hud
    if ($st.StayAwake) { Set-Stay $true }
    # автоприменение андервольта при запуске отключено вместе с пунктом меню
    $script:autostart = Test-Autostart
    if (-not $script:autostart) {
        $icon.ShowBalloonTip(7000, 'MiniBook', 'Автозапуск выключен. Включить: меню значка, «Запускать при входе в Windows».', 'Info')
    }
    Write-Host 'Работает, значок в трее. Это окно не закрывайте (или установите автозапуск: -Install).'
    [Windows.Forms.Application]::Run()
} finally {
    $timer.Stop()
    $icon.Visible = $false
    $icon.Dispose()
    Remove-Item $uvMarker -ErrorAction SilentlyContinue
    if ($st.StayAwake) { Set-Stay $false; Save-Settings }
    $engine.Stop()
    $stopEvent.Dispose()
    $single.ReleaseMutex()
}
