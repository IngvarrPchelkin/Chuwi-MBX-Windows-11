<#
  Лимит заряда для CHUWI MiniBook X N150 (плата DNN20A, BIOS V2.51). Значок в трее.

  Пока нужен стоп, скрипт держит в ОЗУ EC "процент = 100": EC сам ставит ток заряда в 0.
  Настоящий остаток ёмкости возвращается в ячейку, которую читает Windows.
  Прошивка не меняется. После выхода из скрипта EC работает как обычно.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1             # запуск
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Install    # автозапуск
    powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Uninstall

  Во сне и при выключенном ноутбуке лимит не действует.
  Нужно: администратор, PawnIO, LpcIO.bin рядом со скриптом.
#>
#Requires -RunAsAdministrator
param(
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
if ($Install) {
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    $arg = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $t = New-ScheduledTaskTrigger -AtLogOn
    $p = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -RunLevel Highest
    $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $task -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
    Start-ScheduledTask -TaskName $task
    Write-Host 'Установлено и запущено: значок появится в трее. Не перемещайте скрипт.'
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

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
    struct PowerStatus { public byte AcLine, Flag, Percent, Reserved; public int Life, Full; }
    [DllImport("kernel32.dll")] static extern bool GetSystemPowerStatus(out PowerStatus s);

    [DllImport("powrprof.dll")] static extern uint PowerSetActiveOverlayScheme(Guid scheme);
    [DllImport("powrprof.dll")] static extern uint PowerGetEffectiveOverlayScheme(out Guid scheme);
    public static uint SetOverlay(string guid) { return PowerSetActiveOverlayScheme(new Guid(guid)); }
    public static string GetOverlay() {
        Guid g;
        return PowerGetEffectiveOverlayScheme(out g) == 0 ? g.ToString() : "";
    }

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

    // Разрешены только эти четыре байта
    void Put(int addr, int val) {
        if (addr != 0x0493 && addr != 0x050F && addr != 0x048F && addr != 0x0490)
            throw new Exception("Запрещённая запись");
        Lock();
        try { Point(addr); Cfg(0x2F, val & 0xFF); }
        finally { Unlock(); }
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
    int[] control;   // адреса, которых достаточно, чтобы EC обнулил ток

    void Log(string text) {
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
        try { Release(); } catch (Exception e) { Log("Не удалось вернуть значения: " + e.Message); }
        pawnio_close(h);
    }

    // Держит "100 %" для EC и настоящий остаток для Windows
    void Hold(int[] addr, int ms) {
        int full = Read(0x0488) | (Read(0x0489) << 8);
        if (full < 2000 || full > 4500) throw new Exception("Неожиданная полная ёмкость " + full);
        System.Diagnostics.Stopwatch t = System.Diagnostics.Stopwatch.StartNew();
        timeBeginPeriod(2);
        try {
            while (!stop && t.ElapsedMilliseconds < ms && OnAc()) {
                int real = Read(0x0723);
                foreach (int a in addr) if (Read(a) != 100) Put(a, 100);
                if (real >= 1 && real < 100) {
                    int rc = full * real / 100;
                    if ((Read(0x048F) | (Read(0x0490) << 8)) != rc) { Put(0x048F, rc & 0xFF); Put(0x0490, rc >> 8); }
                    if (Array.IndexOf(addr, 0x0493) < 0 && Read(0x0493) != real) Put(0x0493, real);
                }
                Thread.Sleep(3);
            }
        } finally { timeEndPeriod(2); }
    }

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

    bool Select() {
        int[][] options = { new int[] { 0x050F }, new int[] { 0x0493 }, new int[] { 0x0493, 0x050F } };
        foreach (int[] o in options) {
            Hold(o, 6000);
            if (stop || !OnAc()) return false;
            Log("проба " + o.Length + " адр. (первый " + o[0].ToString("X3") + "): " + State());
            if (Word(0x0584) == 0) { control = o; return true; }
        }
        throw new Exception("EC не обнулил ток ни в одном варианте");
    }

    void Run() {
        int lastLimit = -1, start = 0, charging = 0, failures = 0;
        bool fullSeenAc = false, lastZero = false;
        DateTime next = DateTime.MinValue;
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
                if (limit != lastLimit) { Holding = false; lastLimit = limit; }
                if (!Plugged || limit == 0) Holding = false;
                else if (real >= Math.Min(limit + 1, 100)) Holding = true;
                else if (real <= limit - 5) Holding = false;
                if (was != Holding) {
                    if (!Holding) Release();
                    Log((Holding ? "СТОП заряда: " : "Заряд разрешён: ") + State());
                    start = real; charging = 0;
                }
                if (!Holding) { failures = 0; Error = null; Thread.Sleep(1000); continue; }

                if (control == null) {
                    if (real >= 97) Hold(new int[] { 0x0493, 0x050F }, 1000);
                    else Select();
                    continue;
                }
                Hold(control, 1000);

                // если "настоящий" процент поехал вслед за подменой, отпускаем и перечитываем
                if (Math.Abs(Read(0x0723) - start) > 5) {
                    Log("ВНИМАНИЕ: процент в 0723 изменился с " + start + ": " + State());
                    Release(); Thread.Sleep(3000); Holding = false; continue;
                }
                if (Word(0x0584) != 0) charging++; else charging = 0;
                if (charging == 5) Log("ВНИМАНИЕ: ток не нулевой при удержании: " + State());
                if (DateTime.Now >= next) { Log(State()); next = DateTime.Now.AddMinutes(5); }
                failures = 0; Error = null;
            } catch (Exception e) {
                failures++;
                Error = e.Message;
                Holding = false; lastLimit = -1; control = null;
                Log("Ошибка " + failures + ": " + e.Message);
                try { Release(); } catch (Exception) { }
                for (int i = 0; i < 100 && !stop; i++) Thread.Sleep(100);
            }
        }
    }
}
'@

[void][MbEngine]::SetProcessDPIAware()   # чтобы значок рисовался в настоящих пикселях

$single = New-Object System.Threading.Mutex($false, 'Global\MiniBookChargeLimit')
if (-not $single.WaitOne(0)) {
    [void][Windows.Forms.MessageBox]::Show('Лимитер уже запущен. Закройте прежний.', 'MiniBook')
    return
}

$script:percent = $false
$script:sign = $true
$cfg = Join-Path $env:LOCALAPPDATA 'minibook-limit.json'
$engine = New-Object MbEngine
$engine.LogFile = Join-Path $env:LOCALAPPDATA 'minibook-limit.log'
try {
    $engine.Open([IO.File]::ReadAllBytes($Module))
    if ($engine.Read(0x2000) -ne 0x55 -or $engine.Read(0x2001) -ne 0x70) { throw 'Это не IT5570E.' }
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { throw "Только для DNN20A V2.51, а здесь: $bios" }
} catch {
    [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'MiniBook: лимит не запущен')
    return
}
if (Test-Path $cfg) {
    try {
        $json = Get-Content $cfg -Raw | ConvertFrom-Json
        $script:percent = [bool]$json.Percent
        if ($null -ne $json.Sign) { $script:sign = [bool]$json.Sign }
        $saved = [int]$json.Limit
        if ($saved -eq 0 -or ($saved -ge 30 -and $saved -le 99)) { $engine.Limit = $saved }
    } catch { }
}

$icon = New-Object Windows.Forms.NotifyIcon
$number = New-Object Windows.Forms.NotifyIcon
$menu = New-Object Windows.Forms.ContextMenuStrip
$history = Join-Path $env:LOCALAPPDATA 'minibook-runtime.csv'
$script:test = $null
$script:window = $null

function Save-Settings { @{ Limit = $engine.Limit; Percent = $script:percent; Sign = $script:sign } | ConvertTo-Json | Set-Content $cfg }
function Set-Limit([int]$value) {
    $engine.FullOnce = $false
    $engine.Limit = $value
    Save-Settings
}
function Add-Item($owner, [string]$text, $tag, [scriptblock]$click) {
    $item = New-Object Windows.Forms.ToolStripMenuItem $text
    $item.Tag = $tag
    if ($click) { $item.add_Click($click) }
    [void]$owner.Add($item)
    $item
}

$limits = @()
foreach ($v in 60, 70, 80, 90, 0) {
    $text = if ($v) { "Лимит $v %" } else { 'Без лимита (всегда до 100 %)' }
    $limits += Add-Item $menu.Items $text $v { param($sender, $e) Set-Limit ([int]$sender.Tag) }
}
$ownLimit = Add-Item $menu.Items 'Свой лимит...' $null {
    $now = if ($engine.Limit) { [string]$engine.Limit } else { '80' }
    $text = [Microsoft.VisualBasic.Interaction]::InputBox('Лимит заряда в процентах, от 30 до 99:', 'MiniBook', $now)
    $value = 0
    if ([int]::TryParse($text, [ref]$value) -and $value -ge 30 -and $value -le 99) { Set-Limit $value }
    elseif ($text) { [void][Windows.Forms.MessageBox]::Show('Нужно число от 30 до 99.', 'MiniBook') }
}
$once = Add-Item $menu.Items 'Зарядить до 100 % один раз' $null { $engine.FullOnce = -not $engine.FullOnce }
[void]$menu.Items.Add('-')

# Режим работы: сразу задаёт и ползунок «Режим питания», и предел частоты в схеме «Сбалансированная»
$presets = @(
    @{ Name = 'Тихий (0,8 ГГц)'; Max = 99; Min = 5; MHz = 800; Boost = 0; Epp = 80; Overlay = '961cc777-2547-4f9d-8174-7d86181b8a7a' },
    @{ Name = 'Сбалансированный (буст по необходимости)'; Max = 100; Min = 5; MHz = 0; Boost = 2; Epp = 50; Overlay = '00000000-0000-0000-0000-000000000000' },
    @{ Name = 'Производительный (всегда максимум)'; Max = 100; Min = 100; MHz = 0; Boost = 2; Epp = 0; Overlay = 'ded574b5-45a0-4f42-8737-46345c09c238' })
function Get-Scheme {
    [regex]::Match((powercfg /getactivescheme | Out-String), '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}').Value
}
# значение настройки процессора в активной схеме: для сети или для батареи
function Get-Setting([string]$name) {
    $hex = [regex]::Matches((powercfg /qh (Get-Scheme) SUB_PROCESSOR $name | Out-String), '0x[0-9a-fA-F]{8}')
    if ($hex.Count -lt 2) { return -1 }
    $k = if ($engine.Plugged) { $hex.Count - 2 } else { $hex.Count - 1 }
    [Convert]::ToInt32($hex[$k].Value, 16)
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
$modeMenu = Add-Item $menu.Items 'Режим работы' $null $null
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
[void]$menu.Items.Add('-')

$percentItem = Add-Item $menu.Items 'Проценты отдельным значком' $null {
    $script:percent = -not $script:percent
    $script:shown = ''
    Save-Settings
    Update-Icon
    if ($script:percent) { $icon.ShowBalloonTip(8000, 'MiniBook', 'Если цифр не видно, они под стрелкой «^»: перетащите их на панель.', 'Info') }
}
$signItem = Add-Item $menu.Items 'Знак % у цифр (без него цифры крупнее)' $null {
    $script:sign = -not $script:sign
    $script:shown = ''
    Save-Settings
    Update-Icon
}
[void](Add-Item $menu.Items 'Батарея и тест автономности...' $null { Show-Battery })
[void](Add-Item $menu.Items 'Открыть лог' $null { Start-Process notepad.exe $engine.LogFile })
[void]$menu.Items.Add('-')
[void](Add-Item $menu.Items 'Выход' $null { [Windows.Forms.Application]::ExitThread() })
$icon.ContextMenuStrip = $menu

# Галочки обновляются при открытии меню
$number.ContextMenuStrip = $menu
$menu.add_Opening({
    $percentItem.Checked = $script:percent
    $signItem.Checked = $script:sign
    foreach ($i in $limits) { $i.Checked = (-not $engine.FullOnce -and $engine.Limit -eq [int]$i.Tag) }
    $once.Checked = $engine.FullOnce
    $own = -not $engine.FullOnce -and $engine.Limit -and (@(60, 70, 80, 90) -notcontains $engine.Limit)
    $ownLimit.Checked = [bool]$own
    $ownLimit.Text = if ($own) { "Свой лимит: $($engine.Limit) %" } else { 'Свой лимит...' }
    try {
        $overlay = [MbEngine]::GetOverlay()
        $max = Get-Setting 'PROCTHROTTLEMAX'
        $mhz = Get-Setting 'PROCFREQMAX'
        foreach ($i in $modes) {
            $i.Checked = if ($i.Tag.Max -lt 100) { $max -lt 100 } else { $max -ge 100 -and $mhz -eq 0 -and $overlay -eq $i.Tag.Overlay }
        }
        $custom = $max -ge 100 -and $mhz -gt 0
        $customMenu.Checked = $custom
        $customMenu.Text = if ($custom) { "Пользовательский (потолок $mhz МГц)" } else { 'Пользовательский (потолок частоты)' }
        foreach ($i in $customs) { $i.Checked = $custom -and $mhz -eq [int]$i.Tag }
    } catch { }
})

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
    } elseif (Test-Path $history) {
        $lines += 'Прошлые тесты (расчётное время от 100 %):'
        foreach ($r in @(Import-Csv $history -Encoding UTF8 | Select-Object -Last 6)) {
            $lines += '  {0}: {1}->{2} %, {3} мин, всего около {4} мин' -f $r.Date, $r.From, $r.To, $r.Minutes, $r.Full
        }
    } else { $lines += 'Тестов ещё не было.' }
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
    $f.ClientSize = New-Object Drawing.Size ([int](440 * $scale)), ([int](380 * $scale))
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
$script:handles = @{}
function New-RoundRect([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $d = [Math]::Max(1, 2 * $r)
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc($x, $y, $d, $d, 180, 90)
    $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $path.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $path.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $path
}
# цифры, вписанные в прямоугольник w x h с центром (cx, cy)
function Add-Digits($g, [string]$text, [float]$cx, [float]$cy, [float]$w, [float]$h, $color, $outline, [float]$pen) {
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $family = New-Object Drawing.FontFamily 'Segoe UI'
    $path.AddString($text, $family, [int][Drawing.FontStyle]::Bold, 100,
        (New-Object Drawing.PointF 0, 0), [Drawing.StringFormat]::GenericTypographic)
    $box = $path.GetBounds()
    $sy = $h / $box.Height
    $sx = [Math]::Min($sy, $w / $box.Width)
    $m = New-Object Drawing.Drawing2D.Matrix
    $m.Translate($cx, $cy)
    $m.Scale($sx, $sy)
    $m.Translate(-($box.X + $box.Width / 2), -($box.Y + $box.Height / 2))
    $path.Transform($m)
    if ($outline) {
        $p = New-Object Drawing.Pen $outline, $pen
        $p.LineJoin = 'Round'
        $g.DrawPath($p, $path)
        $p.Dispose()
    }
    $brush = New-Object Drawing.SolidBrush $color
    $g.FillPath($brush, $path)
    $brush.Dispose(); $path.Dispose(); $family.Dispose(); $m.Dispose()
}
function New-Canvas([int]$n) {
    $bmp = New-Object Drawing.Bitmap (4 * $n), (4 * $n)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.PixelOffsetMode = 'HighQuality'
    $g.ScaleTransform(4, 4)
    $bmp, $g
}
# цифры (и знак %) без искажения пропорций, как у системного процента
function Add-Percent($g, [int]$value, [int]$n, $color) {
    $family = New-Object Drawing.FontFamily 'Segoe UI'
    $format = [Drawing.StringFormat]::GenericTypographic
    $style = [int][Drawing.FontStyle]::Regular
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddString([string]$value, $family, $style, 100, (New-Object Drawing.PointF 0, 0), $format)
    if ($script:sign) {
        $digits = $path.GetBounds()
        $signPath = New-Object Drawing.Drawing2D.GraphicsPath
        $signPath.AddString('%', $family, $style, 80, (New-Object Drawing.PointF 0, 0), $format)
        $box = $signPath.GetBounds()
        $shift = New-Object Drawing.Drawing2D.Matrix
        $shift.Translate(($digits.Right + 4 - $box.Left), ($digits.Bottom - $box.Bottom))
        $signPath.Transform($shift)
        $path.AddPath($signPath, $false)
        $signPath.Dispose(); $shift.Dispose()
    }
    $all = $path.GetBounds()
    $scale = [Math]::Min(($n * 0.6) / $all.Height, $n / $all.Width)
    $m = New-Object Drawing.Drawing2D.Matrix
    $m.Translate($n / 2, $n / 2)
    $m.Scale($scale, $scale)
    $m.Translate(-($all.X + $all.Width / 2), -($all.Y + $all.Height / 2))
    $path.Transform($m)
    $brush = New-Object Drawing.SolidBrush $color
    $g.FillPath($brush, $path)
    $brush.Dispose(); $path.Dispose(); $family.Dispose(); $m.Dispose()
}
function Set-Icon($target, [string]$name, $bmp, $g) {
    $n = [int]($bmp.Width / 4)
    $small = New-Object Drawing.Bitmap $n, $n
    $sg = [Drawing.Graphics]::FromImage($small)
    $sg.InterpolationMode = 'HighQualityBicubic'
    $sg.PixelOffsetMode = 'HighQuality'
    $sg.DrawImage($bmp, 0, 0, $n, $n)
    $sg.Dispose()
    $new = $small.GetHicon()
    $small.Dispose()
    $target.Icon = [Drawing.Icon]::FromHandle($new)
    if ($script:handles[$name]) { [void][MbEngine]::DestroyIcon($script:handles[$name]) }
    $script:handles[$name] = $new
    $g.Dispose(); $bmp.Dispose()
}
function Update-Icon {
    $state = if ($engine.Error) { 'ошибка, смотрите лог' }
        elseif ($engine.Real -lt 1) { 'EC сообщает 0 %, проверьте' }
        elseif (-not $engine.Plugged) { 'от батареи' }
        elseif ($engine.Holding) { if ($engine.Limit -and $engine.Real -gt $engine.Limit + 1) { 'выше лимита, не заряжаю' } else { 'стоп заряда' } }
        elseif ($engine.Real -ge 100) { 'заряжен' }
        else { 'заряжается' }
    $mode = if ($engine.FullOnce) { 'разово 100 %' } elseif ($engine.Limit) { "лимит $($engine.Limit) %" } else { 'без лимита' }
    $text = "$($engine.Real) % | $mode | $state"
    $light = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).SystemUsesLightTheme
    $key = "$text|$light|$($script:percent)|$($script:sign)"
    if ($key -eq $script:shown) { return }
    $script:shown = $key
    $icon.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
    $number.Text = $icon.Text

    $ink = if ($light -eq 1) { [Drawing.Color]::Black } else { [Drawing.Color]::White }
    # заливка: заряд - зелёный, стоп по лимиту - жёлтый, батарея - как рамка, мало или ошибка - красный
    $color = if ($engine.Error -or $engine.Real -lt 1) { [Drawing.Color]::Firebrick }
        elseif ($engine.Holding) { [Drawing.ColorTranslator]::FromHtml('#E9A302') }
        elseif ($engine.Plugged) { [Drawing.ColorTranslator]::FromHtml('#9FD89F') }
        elseif ($engine.Real -le 20) { [Drawing.Color]::FromArgb(232, 80, 70) }
        else { $ink }

    # всё в целых пикселях, чтобы края были чёткими
    $n = [Windows.Forms.SystemInformation]::SmallIconSize.Width
    $line = [int][Math]::Max(2, [Math]::Round($n * 0.09))
    $bh = [int][Math]::Round($n * 0.66)
    if (($n - $bh) % 2) { $bh++ }
    $nub = [int][Math]::Max(2, [Math]::Floor($n / 12))
    $bw = $n - $nub
    $y = [int](($n - $bh) / 2)
    $r = [int][Math]::Round($n * 0.17)

    $bmp, $g = New-Canvas $n
    $brush = New-Object Drawing.SolidBrush $ink

    # толстая рамка: заливаем корпус и вырезаем середину
    $outer = New-RoundRect 0 $y $bw $bh $r
    $g.FillPath($brush, $outer)
    $hole = New-RoundRect $line ($y + $line) ($bw - 2 * $line) ($bh - 2 * $line) ([Math]::Max(1, $r - $line))
    $g.CompositingMode = 'SourceCopy'
    $g.FillPath([Drawing.Brushes]::Transparent, $hole)
    $g.CompositingMode = 'SourceOver'
    $g.FillRectangle($brush, $bw, [int]($y + [Math]::Round($bh * 0.3)), $nub, [int]($bh - 2 * [Math]::Round($bh * 0.3)))

    # заливка по уровню, зазор от рамки 1 пиксель
    $ix = $line + 1
    $iw = $bw - 2 * $ix
    $ih = $bh - 2 * $ix
    $fw = [int][Math]::Round($iw * [Math]::Max(0, $engine.Real) / 100)
    $fillBrush = New-Object Drawing.SolidBrush $color
    if ($fw -gt 0) { $g.FillRectangle($fillBrush, $ix, ($y + $ix), $fw, $ih) }

    if ($engine.Error) {
        Add-Digits $g '!' ($bw / 2) ($n / 2) $iw $ih $ink $null 0
    } elseif ($engine.Plugged -and -not $engine.Holding) {
        # молния ровно по центру корпуса, чуть выше и ниже него
        $zh = [float]($bh - 2)
        $zw = [float]($zh * 0.6)
        $left = [float]($bw / 2 - $zw / 2)
        $top = [float]($n / 2 - $zh / 2)
        $bolt = New-Object 'Drawing.PointF[]' 6
        $i = 0
        foreach ($p in @(@(0.66, 0.0), @(0.0, 0.58), @(0.43, 0.58), @(0.34, 1.0), @(1.0, 0.42), @(0.57, 0.42))) {
            $bolt[$i] = New-Object Drawing.PointF ([float]($left + $p[0] * $zw)), ([float]($top + $p[1] * $zh))
            $i++
        }
        $g.CompositingMode = 'SourceCopy'
        $gapPen = New-Object Drawing.Pen ([Drawing.Color]::Transparent), ([float]2.4)
        $g.DrawPolygon($gapPen, $bolt)
        $g.CompositingMode = 'SourceOver'
        $g.FillPolygon($brush, $bolt)
        $gapPen.Dispose()
    }
    $outer.Dispose(); $hole.Dispose(); $brush.Dispose(); $fillBrush.Dispose()
    Set-Icon $icon 'battery' $bmp $g

    if ($script:percent) {
        $bmp, $g = New-Canvas $n
        Add-Percent $g ([Math]::Max(0, $engine.Real)) $n $ink
        Set-Icon $number 'number' $bmp $g
    }
    $number.Visible = $script:percent
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$script:warned = $false
$timer.add_Tick({
    Step-RuntimeTest; Update-Icon; Update-Window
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
    Write-Host 'Работает, значок в трее. Это окно не закрывайте (или установите автозапуск: -Install).'
    [Windows.Forms.Application]::Run()
} finally {
    $timer.Stop()
    $icon.Visible = $false
    $number.Visible = $false
    $icon.Dispose()
    $number.Dispose()
    $engine.Stop()
}
