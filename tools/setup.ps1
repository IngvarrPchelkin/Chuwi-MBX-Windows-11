<#
  Установщик и деинсталлятор набора для CHUWI MiniBook X (BIOS DNN20A V2.51).

  Что делает -Install (PowerShell от администратора, под вашей же учётной записью):
    1. Проверяет BIOS (проверено на DNN20A V2.51; на другой версии выводит предупреждение и продолжает).
    2. Ставит PawnIO (драйвер доступа к EC и MSR), если его нет. Через winget; ID namazso.PawnIO ТРЕБУЕТ ПРОВЕРКИ.
    3. Находит LpcIO.bin и IntelMSR.bin рядом со скриптом. Если их нет, скачивает PawnIO.Modules 0.2.11 и сверяет
       SHA-256. Сумма взята из стороннего источника и НЕ проверена нами по GitHub: при несовпадении установка
       остановится и попросит положить файлы вручную. Совместимость LpcIO.bin 0.2.11 с этим скриптом не проверена.
    4. Делает снимок настроек Windows, которые меняет значок (питание процессора, режим питания, закрытие крышки,
       яркость, частота экрана), в %LOCALAPPDATA%\MiniBook\minibook-backup.json. Уже существующий снимок не перезаписывается.
       Если значок запускали раньше, снимок содержит уже изменённые им значения.
    5. Копирует файлы в C:\Program Files\MiniBook (туда обычный пользователь писать не может: задача идёт с
       высшими правами, поэтому запускать её из папки пользователя нельзя).
    6. Создаёт две задачи планировщика: «MiniBook charge limit» (запуск при входе) и «MiniBook charge limit watchdog» (сторож раз в 5 минут) и запускает значок.

  Что делает -Uninstall:
    остановка значка (он сам возвращает EC и кулер), удаление задач, возврат настроек из снимка, удаление ярлыка
    «Герцовка», удаление только перечисленных файлов, папки (если пуста) и файлов в %LOCALAPPDATA%.
    PawnIO удаляется только с -RemovePawnIO (им могут пользоваться HWiNFO, LibreHardwareMonitor и другие).

  Остаётся после удаления (честно): записи журнала планировщика Windows; файл minibook-stats-*.csv на рабочем столе
  (это ваши данные); сам PawnIO без -RemovePawnIO; ThrottleStop, если вы его ставили. Перезагрузка сбрасывает лимиты
  мощности и смещение напряжения, поставленные из Windows.

  Примеры:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Install
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Status
    powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Uninstall [-RemovePawnIO] [-KeepSettings]
#>
#Requires -RunAsAdministrator
param(
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Status,
    [switch]$RemovePawnIO,
    [switch]$KeepSettings,      # при удалении не возвращать настройки Windows из снимка
    [switch]$NoWatchdog,
    [switch]$Yes,               # не спрашивать подтверждения
    [string]$Dir = (Join-Path $env:ProgramFiles 'MiniBook')
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
# Все файлы набора (настройки, журналы, метки) лежат в %LOCALAPPDATA%\MiniBook; старые файлы из корня переносятся сюда
$dataDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
if (-not (Test-Path $dataDir)) { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null }
foreach ($old in Get-ChildItem $env:LOCALAPPDATA -Filter 'minibook-*' -File -ErrorAction SilentlyContinue) {
    $new = Join-Path $dataDir $old.Name
    if (-not (Test-Path $new)) { Move-Item $old.FullName $new -ErrorAction SilentlyContinue }
}
$backup = Join-Path $dataDir 'minibook-backup.json'
$pawnLib = Join-Path $env:ProgramFiles 'PawnIO\PawnIOLib.dll'
$modulesUrl = 'https://github.com/namazso/PawnIO.Modules/releases/download/0.2.11/release_0_2_11.zip'
$modulesSha = '43608cb89bc84247fef1368a139013f7d043e17db6d6c8dfc9b46bf0905a81f4'   # из стороннего источника, проверить
# единственный список того, что мы кладём в папку установки и что потом удаляем
$files = @('minibook-tray.ps1', 'refresh-rate.ps1', 'throttlestop-setup.ps1', 'LpcIO.bin', 'IntelMSR.bin')
$userFiles = @('minibook-limit.json', 'minibook-limit.log', 'minibook-limit.log.old', 'minibook-limit.stopped',
    'minibook-limit.failed', 'minibook-runtime.csv', 'minibook-undervolt.pending', 'minibook-throttlestop.log', 'minibook-backup.json')
$tasks = @('MiniBook charge limit', 'MiniBook charge limit watchdog', 'MiniBook ThrottleStop')
# параметры питания, которые меняет значок: подраздел, псевдоним
# подраздел, псевдоним для powercfg (запись), GUID подраздела и настройки (чтение через powrprof, без разбора текста powercfg)
$settings = @(
    @('SUB_PROCESSOR', 'PROCTHROTTLEMAX', '54533251-82be-4824-96c1-47b60b740d00', 'bc5038f7-23e0-4960-96da-33abaf5935ec'),
    @('SUB_PROCESSOR', 'PROCTHROTTLEMIN', '54533251-82be-4824-96c1-47b60b740d00', '893dee8e-2bef-41e0-89c6-b55d0929964c'),
    @('SUB_PROCESSOR', 'PROCFREQMAX', '54533251-82be-4824-96c1-47b60b740d00', '75b0ae3f-bce0-45a7-8c89-c9611c25e100'),
    @('SUB_PROCESSOR', 'PERFBOOSTMODE', '54533251-82be-4824-96c1-47b60b740d00', 'be337238-0d82-4146-a960-4f3749d470c7'),
    @('SUB_PROCESSOR', 'PERFEPP', '54533251-82be-4824-96c1-47b60b740d00', '36687f9e-e3a5-4dbf-b1dc-15eb381c6863'),
    @('SUB_PROCESSOR', 'CPMAXCORES', '54533251-82be-4824-96c1-47b60b740d00', 'ea062031-0e34-4ff1-9b6d-eb1059334028'),
    @('SUB_PROCESSOR', 'CPMINCORES', '54533251-82be-4824-96c1-47b60b740d00', '0cc5b647-c1df-4637-891a-dec35c318583'),
    @('SUB_BUTTONS', 'LIDACTION', '4f971e89-eebd-4455-a8de-9e59040e7347', '5ca83367-6e45-459f-a27b-476b1d01c936'),
    @('SUB_VIDEO', 'VIDEONORMALLEVEL', '7516b95f-f776-4464-8c53-06167f40cc99', 'aded5e82-b909-4619-9949-f5d71dac0bcb'))

function Say([string]$t) { Write-Host $t }
function Confirm-Step([string]$q) {
    if ($Yes) { return $true }
    $a = Read-Host "$q (да/нет)"
    $a.Trim().ToLower() -in @('да', 'д', 'y', 'yes')
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class MbOverlay {
    [DllImport("powrprof.dll")] static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr guid);
    [DllImport("powrprof.dll")] static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, out uint value);
    [DllImport("powrprof.dll")] static extern uint PowerReadDCValueIndex(IntPtr root, ref Guid scheme, ref Guid sub, ref Guid setting, out uint value);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);
    // значение настройки активной схемы, -1 если не прочиталось
    public static long Value(string sub, string setting, bool ac) {
        IntPtr p;
        if (PowerGetActiveScheme(IntPtr.Zero, out p) != 0) return -1;
        Guid scheme = (Guid)Marshal.PtrToStructure(p, typeof(Guid));
        LocalFree(p);
        Guid a = new Guid(sub), b = new Guid(setting);
        uint v;
        uint rc = ac ? PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref a, ref b, out v)
                     : PowerReadDCValueIndex(IntPtr.Zero, ref scheme, ref a, ref b, out v);
        return rc == 0 ? (long)v : -1;
    }
    [DllImport("powrprof.dll")] static extern uint PowerGetEffectiveOverlayScheme(out Guid g);
    [DllImport("powrprof.dll")] static extern uint PowerSetActiveOverlayScheme(Guid g);
    public static string Get() { Guid g; return PowerGetEffectiveOverlayScheme(out g) == 0 ? g.ToString() : ""; }
    public static bool Set(string guid) { return PowerSetActiveOverlayScheme(new Guid(guid)) == 0; }
}
'@

function Get-Index([string]$subGuid, [string]$settingGuid) {
    $ac = [MbOverlay]::Value($subGuid, $settingGuid, $true)
    $dc = [MbOverlay]::Value($subGuid, $settingGuid, $false)
    if ($ac -lt 0 -or $dc -lt 0) { return $null }
    @{ Ac = $ac; Dc = $dc }
}
function Get-Hz {
    $r = & (Join-Path $here 'refresh-rate.ps1') 2>&1 | Out-String
    if ($r -match 'Сейчас:\s*(\d+)') { [int]$Matches[1] } else { 0 }
}
function Save-Backup {
    if (Test-Path $backup) {
        $old = $null
        try { $old = Get-Content $backup -Raw | ConvertFrom-Json } catch { }
        if ($old -and $old.Version -ge 2) { Say 'Снимок настроек уже есть, не перезаписываю.'; return }
        Say 'Прежний снимок неполный (первая версия установщика), делаю заново.'
    }
    $snap = @{ Version = 2; Date = (Get-Date).ToString('s'); Overlay = [MbOverlay]::Get(); Hz = Get-Hz; Values = @{} }
    foreach ($s in $settings) {
        $v = Get-Index $s[2] $s[3]
        if ($v) { $snap.Values["$($s[0])/$($s[1])"] = $v } else { Say "  не удалось прочитать $($s[1]), он не будет восстановлен" }
    }
    # снимок хорош, только если снят с обычных настроек: предупреждаем, если похоже на режим «Производительный» или забытое действие крышки
    $odd = @()
    $mn = $snap.Values['SUB_PROCESSOR/PROCTHROTTLEMIN']
    if ($mn -and ($mn.Ac -ge 50 -or $mn.Dc -ge 50)) { $odd += 'минимальное состояние процессора 50 % и выше (так включается режим «Производительный», батарея будет расходоваться быстрее)' }
    $lid = $snap.Values['SUB_BUTTONS/LIDACTION']
    if ($lid -and ($lid.Ac -eq 0 -or $lid.Dc -eq 0)) { $odd += 'при закрытии крышки ничего не происходит (по умолчанию Windows уходит в сон)' }
    if ($odd) {
        Say 'Настройки похожи на изменённые (значком или вручную):'
        foreach ($o in $odd) { Say "  - $o" }
        Say 'При удалении вернётся именно это состояние. Лучше сначала выбрать режим «Сбалансированный» в значке или в Windows.'
        if (-not (Confirm-Step 'Сохранить такой снимок всё равно?')) { throw 'Установка прервана: приведите настройки к обычным и повторите.' }
    }
    $snap | ConvertTo-Json -Depth 4 | Set-Content $backup -Encoding UTF8
    Say "Снимок настроек: $backup"
}
function Restore-Backup {
    if (-not (Test-Path $backup)) { Say 'Снимка настроек нет, ничего не возвращаю.'; return }
    $snap = Get-Content $backup -Raw | ConvertFrom-Json
    foreach ($p in $snap.Values.PSObject.Properties) {
        $sub, $alias = $p.Name -split '/'
        powercfg /setacvalueindex SCHEME_CURRENT $sub $alias ([int64]$p.Value.Ac) 2>&1 | Out-Null
        powercfg /setdcvalueindex SCHEME_CURRENT $sub $alias ([int64]$p.Value.Dc) 2>&1 | Out-Null
    }
    powercfg /setactive SCHEME_CURRENT 2>&1 | Out-Null
    if ($snap.Overlay) { [void][MbOverlay]::Set($snap.Overlay) }
    if ($snap.Hz -gt 0) { try { & (Join-Path $here 'refresh-rate.ps1') -Set $snap.Hz | Out-Null } catch { Say "Частоту $($snap.Hz) Гц вернуть не удалось: $($_.Exception.Message)" } }
    Say 'Настройки Windows возвращены из снимка.'
}
function Test-Running {
    $e = $null
    if ([System.Threading.EventWaitHandle]::TryOpenExisting('Global\MiniBookChargeLimitStop', [ref]$e)) { $e.Dispose(); return $true }
    $false
}
function Find-PawnModules {
    # ищем LpcIO.bin и IntelMSR.bin: рядом со скриптом, иначе скачиваем архив
    $missing = @('LpcIO.bin', 'IntelMSR.bin') | Where-Object { -not (Test-Path (Join-Path $here $_)) }
    if (-not $missing) { return }
    Say "Не хватает: $($missing -join ', '). Скачиваю PawnIO.Modules 0.2.11."
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('minibook-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        $zip = Join-Path $tmp 'modules.zip'
        Invoke-WebRequest -Uri $modulesUrl -OutFile $zip -UseBasicParsing
        $h = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
        if ($h -ne $modulesSha) {
            throw "Контрольная сумма архива $h не совпала с ожидаемой. Скачайте LpcIO.bin и IntelMSR.bin сами (github.com/namazso/PawnIO.Modules/releases), положите рядом со скриптом и повторите."
        }
        Expand-Archive $zip -DestinationPath (Join-Path $tmp 'x')
        foreach ($m in $missing) {
            $f = Get-ChildItem (Join-Path $tmp 'x') -Recurse -Filter $m | Select-Object -First 1
            if (-not $f) { throw "В архиве нет $m." }
            Copy-Item $f.FullName (Join-Path $here $m)
        }
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($Status) {
    Say ("BIOS: {0}" -f (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion)
    Say ("PawnIO: {0}" -f $(if (Test-Path $pawnLib) { 'установлен' } else { 'нет' }))
    Say ("Папка {0}: {1}" -f $Dir, $(if (Test-Path $Dir) { (Get-ChildItem $Dir | ForEach-Object Name) -join ', ' } else { 'нет' }))
    foreach ($t in $tasks) { Say ("Задача «{0}»: {1}" -f $t, $(if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { 'есть' } else { 'нет' })) }
    Say ("Значок работает: {0}" -f $(if (Test-Running) { 'да' } else { 'нет' }))
    Say ("Снимок настроек: {0}" -f $(if (Test-Path $backup) { $backup } else { 'нет' }))
    return
}

if ($Install) {
    $bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    if ($bios -ne 'DNN20A V2.51') { Write-Warning "BIOS $bios, а набор проверен на DNN20A V2.51. Возможны ошибки, которые не были учтены ранее. Установка продолжается." }
    foreach ($f in 'minibook-tray.ps1', 'refresh-rate.ps1', 'throttlestop-setup.ps1') {
        if (-not (Test-Path (Join-Path $here $f))) { throw "Рядом со скриптом нет $f. Запускайте setup.ps1 из папки tools репозитория." }
    }
    Say 'Будет установлено: PawnIO (если нет), файлы в папку программ, задача планировщика с высшими правами.'
    if (-not (Confirm-Step 'Продолжить?')) { Say 'Отменено.'; return }

    if (-not (Test-Path $pawnLib)) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'Нет winget. Установите PawnIO с pawnio.eu и повторите.' }
        Say 'Ставлю PawnIO через winget.'
        winget install --id namazso.PawnIO --exact --accept-package-agreements --accept-source-agreements
        if (-not (Test-Path $pawnLib)) { throw 'PawnIO не установился (ID пакета требует проверки). Установите вручную с pawnio.eu и повторите.' }
    }
    Find-PawnModules
    Save-Backup

    New-Item -ItemType Directory $Dir -Force | Out-Null
    foreach ($f in $files) { Copy-Item (Join-Path $here $f) (Join-Path $Dir $f) -Force }
    Say "Файлы скопированы в $Dir"

    $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Dir 'minibook-tray.ps1'), '-Install')
    if ($NoWatchdog) { $args2 += '-NoWatchdog' }
    & powershell.exe @args2
    if ($LASTEXITCODE) { throw 'Не удалось создать задачу.' }
    Start-Sleep -Seconds 8
    if (Test-Running) { Say 'Готово: значок запущен, автозапуск настроен.' }
    else { Say "Задача создана, но значок пока не запущен. Смотрите %LOCALAPPDATA%\MiniBook\minibook-limit.log и docs/09-install.md." }
    return
}

if ($Uninstall) {
    Say 'Будут остановлены значок и задачи, удалены файлы установки и возвращены настройки Windows.'
    if (-not (Confirm-Step 'Продолжить?')) { Say 'Отменено.'; return }
    $tray = Join-Path $Dir 'minibook-tray.ps1'
    if (-not (Test-Path $tray)) { $tray = Join-Path $here 'minibook-tray.ps1' }
    if (Test-Path $tray) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tray -Uninstall
        if ($LASTEXITCODE) { throw 'Значок не остановился. Выйдите из него через меню трея и повторите: удаление не продолжено, чтобы не оставить EC в подменённом состоянии.' }
    } else {
        foreach ($t in $tasks[0..1]) { Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue }
    }
    Unregister-ScheduledTask -TaskName $tasks[2] -Confirm:$false -ErrorAction SilentlyContinue
    if (-not $KeepSettings) { Restore-Backup }
    Remove-Item (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Герцовка.lnk') -ErrorAction SilentlyContinue
    foreach ($f in $files) { Remove-Item (Join-Path $Dir $f) -ErrorAction SilentlyContinue }
    if ((Test-Path $Dir) -and -not (Get-ChildItem $Dir -Force)) { Remove-Item $Dir }
    elseif (Test-Path $Dir) { Say "В $Dir остались посторонние файлы, папку не трогаю." }
    foreach ($f in $userFiles) { Remove-Item (Join-Path $dataDir $f) -ErrorAction SilentlyContinue }
    if ((Test-Path $dataDir) -and -not (Get-ChildItem $dataDir -Force)) { Remove-Item $dataDir }
    if ($RemovePawnIO) {
        if (Get-Command winget -ErrorAction SilentlyContinue) { winget uninstall --id namazso.PawnIO --exact }
        else { Say 'Нет winget: удалите PawnIO через «Приложения».' }
    } else { Say 'PawnIO оставлен (нужен другим программам). Удалить: -RemovePawnIO.' }
    Say 'Готово. Лимиты мощности и смещение напряжения сбросятся при перезагрузке.'
    return
}

Say 'Укажите -Install, -Uninstall или -Status. Подробнее: docs/09-install.md'
