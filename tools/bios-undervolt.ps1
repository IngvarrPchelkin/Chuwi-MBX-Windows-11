<#
  MiniBook X N150, BIOS DNN20A V2.51: открыть андервольт через SCEWIN, меняя только три настройки.

    Overclocking Lock     -> Disabled
    OverClocking Feature  -> Enabled
    UnderVolt Protection  -> Disabled

  Положите скрипт в папку с SCEWIN_64.exe и запустите PowerShell от администратора:
    powershell -NoProfile -ExecutionPolicy Bypass -File .\bios-undervolt.ps1            # только проверка, ничего не пишет
    powershell -NoProfile -ExecutionPolicy Bypass -File .\bios-undervolt.ps1 -Apply     # записать
    powershell -NoProfile -ExecutionPolicy Bypass -File .\bios-undervolt.ps1 -Revert    # вернуть как с завода

  Если из Windows напряжение не меняется, смещение можно записать в сам BIOS (кластер ядер и их кэш L2):
    ... -File .\bios-undervolt.ps1 -Offset 30           # проверка
    ... -File .\bios-undervolt.ps1 -Offset 30 -Apply    # записать -30 мВ
    ... -File .\bios-undervolt.ps1 -Offset 0 -Apply     # убрать
  На другой версии BIOS скрипт предупреждает и перед записью просит ввести YES (или -Force).
  Оно действует после каждой перезагрузки. Слишком большое значение может не дать ноутбуку загрузиться,
  поэтому скрипт не пишет больше 50 мВ.

  Скрипт берёт СВЕЖУЮ выгрузку и составляет из неё маленький файл только с нужными блоками:
  старые и чужие дампы не используются. Запись в настройки BIOS всё равно несёт риск,
  что ноутбук не загрузится. Без программатора восстановить его не получится.
#>
#Requires -RunAsAdministrator
param([switch]$Apply, [switch]$Revert, [switch]$Force, [int]$Offset = -1)
$ErrorActionPreference = 'Stop'
if ($Offset -gt 50) { throw 'Не больше 50 мВ.' }
if ($Revert) { $Offset = 0 }
Set-Location $PSScriptRoot

if (-not (Test-Path .\SCEWIN_64.exe)) { throw 'Положите скрипт в папку, где лежит SCEWIN_64.exe.' }
$bios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
if ($bios -ne 'DNN20A V2.51') {
    Write-Warning "BIOS $bios, а скрипт проверен на DNN20A V2.51. Возможны ошибки, которые не были учтены ранее."
    if (($Apply -or $Revert) -and -not $Force) {
        Write-Warning 'Это запись в настройки BIOS: на другой версии нумерация и значения могут отличаться, а восстановить ноутбук без программатора нельзя.'
        if ((Read-Host 'Для записи введите YES (или запустите с -Force)') -ne 'YES') { Write-Host 'Отменено, ничего не записано.'; return }
    }
}

# Token и Offset из выгрузки этой версии BIOS. Value: что нужно для андервольта и что было с завода
$wanted = @(
    @{ Name = 'Overclocking Lock';    Token = '287';  Offset = '10E'; Open = '00'; Stock = '01' },
    @{ Name = 'OverClocking Feature'; Token = '286B'; Offset = '1D9'; Open = '01'; Stock = '00' },
    @{ Name = 'UnderVolt Protection'; Token = '378';  Offset = '381'; Open = '00'; Stock = '01' })

# смещение напряжения: число в мВ и отдельный пункт со знаком (01 = минус)
if ($Offset -ge 0) {
    $prefix = if ($Offset -gt 0) { '01' } else { '00' }
    $wanted += @(
        @{ Name = 'Cluster 0 Voltage Offset';  Token = '3B2'; Offset = '315'; Number = $Offset },
        @{ Name = 'Offset Prefix';             Token = '3B3'; Offset = '31D'; Open = $prefix; Stock = '00' },
        @{ Name = 'E-core L2 Voltage Offset';  Token = '3E5'; Offset = '2B2'; Number = $Offset },
        @{ Name = 'Offset Prefix';             Token = '3E6'; Offset = '2B4'; Open = $prefix; Stock = '00' })
}

# ---- разбор выгрузки SCEWIN: блок настройки ищется по Token, Offset и названию сразу ----
$latin = [Text.Encoding]::GetEncoding(28591)   # байт в байт, чтобы не исказить файл
function Export-Nvram([string]$file) {
    if (Test-Path $file) { Remove-Item $file }
    & .\SCEWIN_64.exe /o /s $file | Out-Host
    if (-not (Test-Path $file)) { throw "SCEWIN не создал $file. Смотрите сообщения выше." }
    $text = [IO.File]::ReadAllText((Resolve-Path $file), $latin)
    $parts = [regex]::Split($text, '(?m)(?=^Setup Question\t)')
    if ($parts.Count -lt 1000) { throw "Выгрузка подозрительно короткая ($($parts.Count) блоков)." }
    $parts
}
function Find-Block($parts, $w) {
    $found = @($parts | Where-Object {
        $_ -match "(?m)^Token\t=$($w.Token)\t" -and $_ -match "(?m)^Offset\t=$($w.Offset)\s*$" -and
        $_ -match "(?m)^Setup Question\t=\s*$([regex]::Escape($w.Name))\s*$" })
    if ($found.Count -ne 1) { throw "Настройка «$($w.Name)» не найдена однозначно (найдено $($found.Count)). Ничего не менялось." }
    $found[0]
}
function Get-Current([string]$block) {
    $options = $block.Substring($block.IndexOf("`nOptions"))
    if ($options -notmatch '\*\[([0-9A-Fa-f]{2})\]') { return $null }
    $Matches[1]
}
function Set-Current([string]$block, [string]$value) {
    $i = $block.IndexOf("`nOptions")
    $options = $block.Substring($i).Replace('*[', '[')
    if (-not $options.Contains("[$value]")) { throw "Нет варианта [$value]." }
    $block.Substring(0, $i) + $options.Replace("[$value]", "*[$value]")
}
function Get-Value($block, $w) {
    if ($w.ContainsKey('Number')) {
        if ($block -match '(?m)^Value\t=<(\d+)>') { return $Matches[1] }
        return $null
    }
    Get-Current $block
}
function Get-Need($w) {
    if ($w.ContainsKey('Number')) { return [string]$w.Number }
    if ($Revert) { $w.Stock } else { $w.Open }
}
function Set-Value([string]$block, $w, [string]$value) {
    if ($w.ContainsKey('Number')) { return [regex]::Replace($block, '(?m)^(Value\t=)<\d+>', ('${1}<' + $value + '>')) }
    Set-Current $block $value
}
# отмеченные значения всех настроек: чтобы после записи увидеть лишние изменения
function Get-All($parts) {
    $all = @{}
    foreach ($p in $parts) {
        if ($p -match '(?m)^Token\t=(\S+)') {
            $token = $Matches[1]
            $picked = [regex]::Matches($p, '(?m)(\*\[[0-9A-Fa-f]+\][^\t\r\n]*|^Value\t=.*)')
            $all[$token] = ($picked | ForEach-Object { $_.Value.Trim() }) -join ';'
        }
    }
    $all
}

# ---- выгрузка -> маленький файл-патч -> подтверждение -> запись -> повторная выгрузка и сверка ----
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$parts = Export-Nvram "before-$stamp.txt"
$header = $parts[0]
$changes = @()
Write-Host ''
foreach ($w in $wanted) {
    $block = Find-Block $parts $w
    $now = Get-Value $block $w
    if ($null -eq $now) { throw "Не удалось прочитать «$($w.Name)». Ничего не менялось." }
    $need = Get-Need $w
    Write-Host ('{0,-26} сейчас [{1}]  нужно [{2}]' -f $w.Name, $now, $need)
    if ($now -ne $need) { $changes += (Set-Value $block $w $need) }
}
if (-not $changes) { Write-Host 'Всё уже так, менять нечего.' -ForegroundColor Green; return }

$patch = "patch-$stamp.txt"
[IO.File]::WriteAllText((Join-Path $PSScriptRoot $patch), $header + ($changes -join ''), $latin)
Write-Host "`nСоставлен файл $patch, блоков: $($changes.Count). Откройте его и проверьте." -ForegroundColor Cyan
if (-not ($Apply -or $Revert)) { Write-Host 'Это была проверка, ничего не записано. Для записи: -Apply'; return }
$answer = ([string](Read-Host 'Записать в настройки BIOS? Напишите ДА (или y) и нажмите Enter')).Trim()
if (@('да', 'da', 'y', 'yes') -notcontains $answer) {
    Write-Host "Отменено: получено «$answer». Ничего не записано." -ForegroundColor Yellow
    return
}

& .\SCEWIN_64.exe /i /s $patch | Out-Host
$after = Export-Nvram "after-$stamp.txt"
$a = Get-All $parts
$b = Get-All $after
$expected = @($wanted | ForEach-Object { $_.Token })
$extra = @($a.Keys | Where-Object { $expected -notcontains $_ -and $a[$_] -ne $b[$_] })
$ok = $true
foreach ($w in $wanted) {
    $need = Get-Need $w
    $now = Get-Value (Find-Block $after $w) $w
    if ($now -ne $need) { $ok = $false; Write-Host "$($w.Name): не записалось, [$now]" -ForegroundColor Red }
}
if ($extra) {
    Write-Host "`nВНИМАНИЕ: изменились и другие настройки: $($extra -join ', ')" -ForegroundColor Red
    Write-Host "НЕ ПЕРЕЗАГРУЖАЙТЕ ноутбук. Пришлите файлы before-$stamp.txt и after-$stamp.txt." -ForegroundColor Red
} elseif ($ok) {
    Write-Host "`nЗаписаны только нужные настройки. Перезагрузите ноутбук." -ForegroundColor Green
} else {
    Write-Host "`nЗапись не прошла, пришлите сообщения SCEWIN выше." -ForegroundColor Yellow
}
