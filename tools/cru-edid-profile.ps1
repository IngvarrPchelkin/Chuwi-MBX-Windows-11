#Requires -Version 5.1
<#
.SYNOPSIS
Разбирает файл EDID, выгруженный из CRU (Export), или создаёт новый .bin с дополнительными режимами 1200x1920.

.DESCRIPTION
Работает только с файлами, ничего не пишет в систему: ни реестр, ни драйвер, ни оборудование.
Берёт прогрессивный 18-байтовый DTD 1200x1920 и клонирует его, меняя только тактовую частоту пикселей
(тайминги по ширине и высоте не трогаются). Итоговый файл собирается заново: прежние режимы 1200x1920 убираются, остаются
выбранные частоты и родная (-NativeHz, по умолчанию 50; она первая, то есть предпочтительная). Режимы кладутся в свободные
места базового блока или блоков CTA-861, при нехватке места добавляется блок CTA-861. Остальное содержимое EDID сохраняется.
Заводской EDID этой панели содержит только заглушку 480x640, поэтому нужен файл с настоящим таймингом 1200x1920 (прежний
профиль или выгрузка из CRU при активной подмене). Диапазон частот (Range Limits) расширяет, только если новая
частота выходит за него. DisplayID не разбирается.
Родная частота панели MiniBook X по таймингам из VBT: 50 Гц (клок 136887 кГц, htotal 1268, vtotal 2159).
Формула: клок (кГц) = Гц x htotal x vtotal / 1000. Дробные частоты допустимы: -AddHz 60.5,66,80.25.
Частоты задаются одним из способов: -AddHz (список), -Range (диапазон с шагом -Step) или -FromProbe (хорошие частоты из
refresh-rate.ps1 -Probe, с отбором через -Keep или -Choose). Без этих параметров скрипт только показывает содержимое файла.

Скрипт первоначально составлен Claude в Perplexity по запросу автора репозитория; здесь переведён и дополнен
выводом идентификации панели. Применение файла делается вручную в CRU (Import) и restart64.exe, см. docs/13-refresh-rate.md.
Экспортированные .bin содержат серийный номер и название монитора: в репозиторий их не добавляйте.

.EXAMPLE
.\cru-edid-profile.ps1 -Range 30-145
(заводской EDID панели берётся из реестра, файл chuwi-30-145.bin создаётся рядом со скриптом; -InputBin нужен только если брать выгрузку из CRU)
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin
(только показать найденные тайминги 1200x1920 и частоты, ничего не создавать)
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -Range 30-145 -OutputBin .\chuwi-30-145.bin
(полный набор для подбора: 30-145 Гц с шагом 5, -Step меняет шаг)
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -FromProbe -Choose -OutputBin .\chuwi-final.bin
(итоговый файл по результатам refresh-rate.ps1 -Probe; -Choose спросит, какие из хороших частот оставить)
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -FromProbe -Keep 30-50,75 -Exclude 45 -OutputBin .\chuwi-final.bin
(то же без вопросов: оставить хорошие частоты из диапазона 30-50 и 75, кроме 45; -Exclude убирает ненужные частоты и в других режимах)
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -AddHz 60.5,66,80.25,91 -OutputBin .\chuwi-forum.bin
.NOTES
Всегда делайте файл из исходного (заводского) EDID, а не из уже изменённого: так в итоге останутся только нужные частоты.
Блоки EDID: https://learn.microsoft.com/en-us/windows-hardware/drivers/display/overriding-monitor-edids
Формат DTD: https://en.wikipedia.org/wiki/Extended_Display_Identification_Data
#>
[CmdletBinding()]
param(
    [string]$InputBin,
    [ValidateRange(1, 200)]
    [double]$SourceHz,
    [ValidateRange(30, 150)]
    [double[]]$AddHz,
    [string]$Range,
    [ValidateRange(0.5, 50)]
    [double]$Step = 5,
    [switch]$FromProbe,
    [string]$Keep,
    [switch]$Choose,
    [string]$Exclude,
    [ValidateRange(30, 150)]
    [double]$NativeHz = 50,
    [string]$OutputBin
)

$ErrorActionPreference = 'Stop'
if ($InputBin) {
    $file = Get-Item -LiteralPath $InputBin
    if ($file -isnot [IO.FileInfo] -or $file.Length -lt 128 -or
        $file.Length -gt 32768 -or $file.Length % 128 -ne 0) {
        throw 'Нужен двоичный файл EDID из CRU (Export, .bin) из целых 128-байтовых блоков.'
    }
    $edid = [IO.File]::ReadAllBytes($file.FullName)
    $srcName = $file.BaseName; $srcDir = Split-Path -Parent $file.FullName
    # запомнить исходный файл: refresh-rate.ps1 после подбора предложит собрать из него итоговый EDID
    try {
        $mbDir = Join-Path $env:LOCALAPPDATA 'MiniBook'
        if (-not (Test-Path $mbDir)) { New-Item -ItemType Directory -Path $mbDir -Force | Out-Null }
        Set-Content -LiteralPath (Join-Path $mbDir 'minibook-edid-source.txt') $file.FullName -Encoding UTF8
    } catch { }
} else {
    # Без -InputBin берём заводской EDID встроенной панели из реестра (только чтение). CRU пишет свою подмену в отдельное
    # значение EDID_OVERRIDE, поэтому исходный EDID там остаётся и после импорта в CRU.
    $found = @(); $seen = @()
    $enumRoot = 'HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY'
    foreach ($mon in @(Get-ChildItem $enumRoot -ErrorAction SilentlyContinue)) {
        foreach ($inst in @(Get-ChildItem $mon.PSPath -ErrorAction SilentlyContinue)) {
            $raw = (Get-ItemProperty (Join-Path $inst.PSPath 'Device Parameters') -Name EDID -ErrorAction SilentlyContinue).EDID
            if (-not $raw -or $raw.Length -lt 128) { continue }
            $dtds = @()
            $isPanel = $false
            foreach ($d in 54, 72, 90, 108) {
                $pw = [int]$raw[$d + 2] + (([int]$raw[$d + 4] -band 0xF0) -shl 4)
                $ph = [int]$raw[$d + 5] + (([int]$raw[$d + 7] -band 0xF0) -shl 4)
                if ($raw[$d] -ne 0 -or $raw[$d + 1] -ne 0) { $dtds += ('{0}x{1}' -f $pw, $ph) }
                if (($raw[$d] -ne 0 -or $raw[$d + 1] -ne 0) -and $pw -eq 1200 -and $ph -eq 1920) { $isPanel = $true }
            }
            $hasOverride = [bool](Get-ItemProperty (Join-Path $inst.PSPath 'Device Parameters') -Name EDID_OVERRIDE -ErrorAction SilentlyContinue)
            $seen += ('{0}: {1} байт, режимы в базовом блоке: {2}, EDID_OVERRIDE: {3}' -f $inst.Name, $raw.Length, $(if ($dtds) { $dtds -join ' ' } else { 'нет' }), $(if ($hasOverride) { 'есть' } else { 'нет' }))
            if ($isPanel) { $found += [pscustomobject]@{ Where = $inst.Name; Bytes = [byte[]]$raw } }
        }
    }
    if ($found.Count -eq 0) {
        Write-Host 'Записи EDID в реестре (HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY):'
        if ($seen) { $seen | ForEach-Object { Write-Host "  $_" } } else { Write-Host '  нет ни одной' }
        throw 'Не нашёл в реестре EDID панели 1200x1920 (после сброса через CRU Windows может не хранить заводской EDID встроенной панели). Выгрузите EDID из CRU (Export) и укажите файл: -InputBin .\chuwi-original.bin'
    }
    Write-Host ('EDID взят из реестра: ' + $found[0].Where)
    $edid = $found[0].Bytes
    $srcName = 'chuwi'; $srcDir = $PSScriptRoot
}
if ([BitConverter]::ToString($edid,0,8) -ne '00-FF-FF-FF-FF-FF-FF-00' -or
    $edid[18] -ne 1 -or $edid[19] -notin 3,4 -or
    (1 + [int]$edid[126]) * 128 -ne $edid.Length) {
    throw 'Неверный или неподдерживаемый EDID: нужна версия 1.3 или 1.4 и совпадающее число блоков расширения.'
}
for ($block = 0; $block -lt $edid.Length; $block += 128) {
    $sum = 0
    for ($i = $block; $i -lt $block + 128; $i++) { $sum += $edid[$i] }
    if ($sum % 256 -ne 0) { throw "Неверная контрольная сумма EDID в блоке $($block / 128)." }
}

# Идентификация панели: производитель и код модели (серийный номер не показываем)
$m = ([int]$edid[8] -shl 8) -bor $edid[9]
$vendor = -join (@(10, 5, 0) | ForEach-Object { [char](64 + (($m -shr $_) -band 31)) })
$product = '{0:X4}' -f ([int]$edid[10] + ([int]$edid[11] -shl 8))
$monName = ''
foreach ($d in 54, 72, 90, 108) {
    if ($edid[$d] -eq 0 -and $edid[$d + 1] -eq 0 -and $edid[$d + 3] -eq 0xFC) {
        $monName = ([Text.Encoding]::ASCII.GetString($edid, $d + 5, 13)).Split("`n")[0].Trim()
    }
}
Write-Host ("Панель: производитель {0}, код модели {1}{2}, блоков EDID: {3}" -f $vendor, $product, $(if ($monName) { ", имя «$monName»" } else { '' }), ($edid.Length / 128))

function Test-EmptyBytes([byte[]]$Bytes, [int]$Start, [int]$End) {
    for ($j = $Start; $j -lt $End; $j++) { if ($Bytes[$j] -ne 0) { return $false } }
    return $true
}

function Read-Timing([byte[]]$Bytes, [int]$At, [string]$Location, [switch]$Any) {
    $clock = [int]$Bytes[$At] + ([int]$Bytes[$At + 1] -shl 8)
    if ($clock -eq 0) { return }
    $w = [int]$Bytes[$At + 2] + (([int]$Bytes[$At + 4] -band 0xF0) -shl 4)
    $hb = [int]$Bytes[$At + 3] + (([int]$Bytes[$At + 4] -band 0x0F) -shl 8)
    $h = [int]$Bytes[$At + 5] + (([int]$Bytes[$At + 7] -band 0xF0) -shl 4)
    $vb = [int]$Bytes[$At + 6] + (([int]$Bytes[$At + 7] -band 0x0F) -shl 8)
    if ($hb -eq 0 -or $vb -eq 0) { return }
    if (-not $Any -and ($w -ne 1200 -or $h -ne 1920 -or ($Bytes[$At + 17] -band 0x80) -ne 0)) { return }
    [pscustomobject]@{
        Location = $Location
        Size = ('{0}x{1}{2}' -f $w, $h, $(if (($Bytes[$At + 17] -band 0x80) -ne 0) { 'i' } else { '' }))
        Offset = $At
        HTotal = $w + $hb
        VTotal = $h + $vb
        ClockMHz = $clock / 100.0
        ExactHz = ($clock * 10000.0) / (($w + $hb) * ($h + $vb))
    }
}

$baseOffsets = @(54, 72, 90, 108)
$timings = @(foreach ($at in $baseOffsets) { Read-Timing $edid $at 'Base' })
$ctaFree = @()
$displayId = $false
for ($block = 128; $block -lt $edid.Length; $block += 128) {
    if ($edid[$block] -eq 0x70) { $displayId = $true }
    if ($edid[$block] -ne 0x02) { continue }
    $start = [int]$edid[$block + 2]
    if ($start -eq 0) { continue }
    if ($start -lt 4 -or $start -gt 127) { throw 'Неверное смещение DTD в блоке CTA-861.' }
    $end = $block + 127
    for ($at = $block + $start; ($at + 18) -le $end; $at += 18) {
        if ($edid[$at] -eq 0 -and $edid[$at + 1] -eq 0) {
            # Only use a genuine all-zero padding tail.
            if (Test-EmptyBytes $edid $at $end) {
                for ($free = $at; ($free + 18) -le $end; $free += 18) { $ctaFree += $free }
            }
            break
        }
        $timings += @(Read-Timing $edid $at "CTA $($block / 128)")
    }
}

if ($displayId) {
    Write-Warning 'В файле есть DisplayID. Его режимы сохраняются, но на повторы частот не проверяются.'
}
if ($timings.Count -eq 0) {
    # покажем всё, что есть в файле, чтобы было видно, какой там режим
    Write-Host 'Режимов 1200x1920 в файле нет. Подробные тайминги (DTD), которые в нём есть:'
    $any = @()
    foreach ($at in $baseOffsets) { $any += @(Read-Timing $edid $at 'Base' -Any) }
    for ($block = 128; $block -lt $edid.Length; $block += 128) {
        if ($edid[$block] -ne 0x02 -or $edid[$block + 2] -lt 4) { continue }
        for ($at = $block + [int]$edid[$block + 2]; ($at + 18) -le ($block + 127); $at += 18) {
            if ($edid[$at] -eq 0 -and $edid[$at + 1] -eq 0) { break }
            $any += @(Read-Timing $edid $at "CTA $($block / 128)" -Any)
        }
    }
    if ($any.Count) {
        $any | Select-Object Location, Size, HTotal, VTotal, ClockMHz, @{ Name = 'Hz'; Expression = { [math]::Round($_.ExactHz, 2) } } | Format-Table -AutoSize
    } else { Write-Host '  ни одного (в файле нет подробных таймингов)' }
    # только типы дескрипторов, без серийного номера и прочих данных
    $kinds = foreach ($at in $baseOffsets) {
        if ($edid[$at] -ne 0 -or $edid[$at + 1] -ne 0) { 'DTD' } else { 'тег 0x{0:X2}' -f $edid[$at + 3] }
    }
    Write-Host ('Дескрипторы базового блока: ' + ($kinds -join ', ') + '; блоков расширения: ' + $edid[126])
    throw 'В файле нет прогрессивного DTD 1200x1920 (у заводского EDID этой панели вместо него заглушка 480x640). Нужен файл с настоящим таймингом 1200x1920: прежний профиль, выгрузка из CRU при активной подмене или .bin из поста mtrskeen.'
}
$generate = $PSBoundParameters.ContainsKey('AddHz') -or $Range -or $FromProbe
if (-not $generate) {
    Write-Host 'Найденные тайминги 1200x1920 (Location: где лежит; ClockMHz: клок; Hz: частота кадров):'
    $timings | Select-Object Location, HTotal, VTotal, ClockMHz, @{
        Name = 'Hz'; Expression = { [math]::Round($_.ExactHz, 4) }
    } | Format-Table -AutoSize
    return
}

if ($PSBoundParameters.ContainsKey('SourceHz')) {
    # Prefer the inspected frequency. Also accept a nearby Windows label
    # when it identifies a single timing without guessing.
    $matchesHz = @($timings | Where-Object { [math]::Abs($_.ExactHz - $SourceHz) -lt 0.005 })
    if ($matchesHz.Count -eq 0) {
        $matchesHz = @($timings | Where-Object { [math]::Abs($_.ExactHz - $SourceHz) -lt 0.5 })
    }
} else {
    $matchesHz = $timings
}
if ($matchesHz.Count -gt 1 -and -not $PSBoundParameters.ContainsKey('SourceHz')) {
    # в файле уже несколько режимов (прежний профиль): шаблоном берём родной, если он один
    $native = @($timings | Where-Object { [math]::Abs($_.ExactHz - 50) -lt 0.5 })
    if ($native.Count -eq 1) {
        Write-Host ('В файле уже {0} режимов 1200x1920 (прежний профиль). Шаблоном беру родной 50 Гц, прежние режимы в новом файле будут убраны.' -f $timings.Count)
        $matchesHz = $native
    }
}
if ($matchesHz.Count -ne 1) {
    throw 'Исходный тайминг не найден или неоднозначен. Сначала запустите без -SourceHz, затем выберите единственный с -SourceHz.'
}
# Составляем список частот: -AddHz, -Range или хорошие из -Probe
function ConvertTo-Number([string]$s) { [double]::Parse($s.Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture) }
# '30-50,75' -> диапазоны и отдельные значения (дробные через точку); возвращает пары (от, до)
function Read-HzSpec([string]$spec) {
    foreach ($tok in ($spec -split '[,;\s]+' | Where-Object { $_ })) {
        if ($tok -match '^(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)$') { , @((ConvertTo-Number $Matches[1]), (ConvertTo-Number $Matches[2])) }
        elseif ($tok -match '^\d+(?:\.\d+)?$') { $n = ConvertTo-Number $tok; , @($n, $n) }
        else { throw "Не понял «$tok». Пример: 30-50,75" }
    }
}
$wanted = @()
if ($PSBoundParameters.ContainsKey('AddHz')) { $wanted += @($AddHz) }
if ($Range) {
    $pairs = @(Read-HzSpec $Range)
    if ($pairs.Count -ne 1 -or $pairs[0][0] -eq $pairs[0][1]) { throw 'Для -Range нужен один диапазон вида 30-145.' }
    for ($f = $pairs[0][0]; $f -le $pairs[0][1] + 0.0001; $f += $Step) { $wanted += [math]::Round($f, 3) }
}
if ($FromProbe) {
    $probeFile = Join-Path (Join-Path $env:LOCALAPPDATA 'MiniBook') 'minibook-refresh-good.json'
    if (-not (Test-Path $probeFile)) { throw "Нет результатов подбора ($probeFile). Сначала: refresh-rate.ps1 -Probe." }
    $goodHz = @((Get-Content $probeFile -Raw | ConvertFrom-Json).Good | ForEach-Object { [double]$_ })
    if (-not $goodHz) { throw 'В результатах подбора нет хороших частот.' }
    Write-Host ('Хорошие частоты по результатам подбора: ' + ($goodHz -join ', '))
    if ($Choose -and -not $Keep) { $Keep = Read-Host 'Какие оставить? Enter = все, или список и диапазоны (например 30-50,75)' }
    if ($Choose -and -not $Exclude) { $Exclude = Read-Host 'Какие убрать из списка? Enter = ничего (например 55,65 или 100-145)' }
    if ($Keep) {
        $pairs = @(Read-HzSpec $Keep)
        $goodHz = @($goodHz | Where-Object { $hzNow = $_; @($pairs | Where-Object { $hzNow -ge $_[0] - 0.01 -and $hzNow -le $_[1] + 0.01 }).Count -gt 0 })
        if (-not $goodHz) { throw 'Из выбранного ничего нет среди хороших частот. Файл не создан.' }
    }
    $wanted += $goodHz
}
if ($Exclude) {
    $dropPairs = @(Read-HzSpec $Exclude)
    $wanted = @($wanted | Where-Object { $hzNow = $_; @($dropPairs | Where-Object { $hzNow -ge $_[0] - 0.01 -and $hzNow -le $_[1] + 0.01 }).Count -eq 0 })
    Write-Host ('Убраны из списка: ' + $Exclude + ' (родная ' + $NativeHz + ' Гц остаётся всегда)')
}
$wanted = @($wanted | Where-Object { $_ -ge 30 -and $_ -le 150 })
if (-not $wanted) { Write-Host 'Выбранных частот нет, в файле будет только родная.'; $wanted = @() }
if (@($wanted | Where-Object { $_ -gt 90 }).Count -gt 0) {
    Write-Warning 'Частоты выше 90 Гц это разгон матрицы: на ноутбуке автора выше 115 Гц были полосы и мерцание.'
}
$template = $matchesHz[0]
$pixels = [double]$template.HTotal * $template.VTotal
# Итоговый файл собирается заново: в нём только выбранные частоты и родная (-NativeHz), прежние режимы 1200x1920 убираются.
# Родная идёт первой: она становится предпочтительным режимом EDID.
$plan = @()
$ordered = @($NativeHz) + @($wanted | Where-Object { [math]::Abs($_ - $NativeHz) -gt 0.005 } | Sort-Object -Unique)
foreach ($hz in $ordered) {
    $units = [int][math]::Round($hz * $pixels / 10000.0)
    if ($units -lt 1 -or $units -gt 65535) { throw "Частоту $hz Гц нельзя записать в DTD." }
    $actual = ($units * 10000.0) / $pixels
    if (@($plan | Where-Object { $_.ClockUnits -eq $units }).Count -gt 0) { Write-Host "Пропускаю $hz Гц: совпадает с другой."; continue }
    $plan += [pscustomobject]@{
        RequestedHz = $hz
        EncodedHz = [math]::Round($actual, 4)
        ClockMHz = $units / 100.0
        ClockUnits = $units
    }
}

if (-not $OutputBin) {
    $OutputBin = Join-Path $srcDir ('{0}-{1}-{2}.bin' -f $srcName, [int]($plan | Measure-Object RequestedHz -Minimum).Minimum, [int]($plan | Measure-Object RequestedHz -Maximum).Maximum)
    $nameN = 2
    while (Test-Path -LiteralPath $OutputBin) { $OutputBin = $OutputBin -replace '(-v\d+)?\.bin$', "-v$nameN.bin"; $nameN++ }
}
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputBin)
if ([IO.Path]::GetExtension($output) -ne '.bin') { throw 'У выходного файла должно быть расширение .bin.' }
if (Test-Path -LiteralPath $output) { throw "Файл уже существует: $output. Выберите другое имя; ничего не записано." }

function Update-Checksums([byte[]]$Bytes) {
    for ($block = 0; $block -lt $Bytes.Length; $block += 128) {
        $sum = 0
        for ($i = $block; $i -lt $block + 127; $i++) { $sum += $Bytes[$i] }
        $Bytes[$block + 127] = [byte]((256 - ($sum % 256)) % 256)
    }
}

function New-Profile($Items) {
    $copy = [byte[]]$edid.Clone()
    $free = [Collections.Generic.List[int]]::new()
    $notes = @()
    # 1. убрать все прежние режимы 1200x1920. В базовом блоке место превращается в пустой дескриптор (тег 0x10),
    # в блоках CTA оставшиеся DTD сдвигаются к началу, остальное обнуляется.
    $slot54Free = $false
    $removed = 0
    foreach ($at in $baseOffsets) {
        if (Read-Timing $copy $at 'Base') {
            for ($k = 0; $k -lt 18; $k++) { $copy[$at + $k] = 0 }
            $copy[$at + 3] = 0x10
            $removed++
            if ($at -eq 54) { $slot54Free = $true }
        }
    }
    for ($block = 128; $block -lt $copy.Length; $block += 128) {
        if ($copy[$block] -ne 0x02 -or $copy[$block + 2] -lt 4) { continue }
        $pos = $block + [int]$copy[$block + 2]
        $keepers = @()
        for ($at = $pos; ($at + 18) -le ($block + 127); $at += 18) {
            if ($copy[$at] -eq 0 -and $copy[$at + 1] -eq 0) { break }
            if (Read-Timing $copy $at 'CTA') { $removed++ } else { $keepers += , @($copy[$at..($at + 17)]) }
        }
        for ($k = $pos; $k -lt $block + 127; $k++) { $copy[$k] = 0 }
        $w = $pos
        foreach ($d in $keepers) { for ($k = 0; $k -lt 18; $k++) { $copy[$w + $k] = $d[$k] }; $w += 18 }
        for ($at = $w; ($at + 18) -le ($block + 127); $at += 18) { $free.Add($at) }
    }
    $notes += "Прежних режимов 1200x1920 убрано: $removed. В файле только выбранные частоты и родная."
    foreach ($item in $Items) {
        $dest = -1
        if ($slot54Free) { $dest = 54; $slot54Free = $false }      # первый (родной) режим становится предпочтительным
        # Keep the first (preferred) base DTD and all non-dummy descriptors.
        # Insert after the last base DTD, leaving all text/range descriptors in order.
        if ($dest -lt 0 -and ($copy[54] -ne 0 -or $copy[55] -ne 0)) {
            $lastDtd = 54
            foreach ($at in $baseOffsets) {
                if ($copy[$at] -ne 0 -or $copy[$at + 1] -ne 0) { $lastDtd = $at }
            }
            foreach ($at in $baseOffsets) {
                if ($at -le $lastDtd) { continue }
                $empty = Test-EmptyBytes $copy $at ($at + 18)
                $dummy = $copy[$at + 3] -eq 0x10 -and (Test-EmptyBytes $copy $at ($at + 3)) -and
                    (Test-EmptyBytes $copy ($at + 4) ($at + 18))
                if (-not ($empty -or $dummy)) { continue }
                $dest = $lastDtd + 18
                if ($at -gt $dest) { [Array]::Copy($copy, $dest, $copy, $dest + 18, $at - $dest) }
                break
            }
        }
        if ($dest -lt 0 -and $free.Count -eq 0) {
            if ($copy[126] -ge 254) { throw 'Слишком много блоков расширения. Файл не создан.' }
            # Append an empty CTA-861 rev. 3 block whose DTDs start at byte 4.
            $start = $copy.Length
            $grown = New-Object byte[] ($start + 128)
            [Array]::Copy($copy, $grown, $copy.Length)
            $grown[$start] = 0x02; $grown[$start + 1] = 0x03; $grown[$start + 2] = 0x04
            $grown[126] = [byte]($grown[126] + 1)
            $copy = $grown
            for ($at = $start + 4; ($at + 18) -le ($start + 127); $at += 18) { $free.Add($at) }
            $notes += 'Добавлен один блок расширения CTA-861 для новых таймингов.'
        }
        if ($dest -lt 0) { $dest = $free[0]; $free.RemoveAt(0) }
        [Array]::Copy($edid, $template.Offset, $copy, $dest, 18)
        $copy[$dest] = [byte]($item.ClockUnits -band 255)
        $copy[$dest + 1] = [byte]($item.ClockUnits -shr 8)
    }

    # Widen base range limits only when needed, so the driver will not filter new modes.
    $allHz = @($Items | ForEach-Object { $_.EncodedHz })
    $allMHz = @($Items | ForEach-Object { $_.ClockMHz })
    $allKHz = @($Items | ForEach-Object { $_.ClockMHz * 1000 / $template.HTotal })
    foreach ($at in $baseOffsets) {
        if ($copy[$at] -ne 0 -or $copy[$at + 1] -ne 0 -or $copy[$at + 2] -ne 0 -or $copy[$at + 3] -ne 0xFD) { continue }
        # Decode current limits, including EDID 1.4 "+255" offset flags.
        $flags = [int]$copy[$at + 4]
        if (($flags -band 0xF0) -ne 0) {
            $notes += 'В Range Limits неизвестные флаги, оставлено как есть. Если новые режимы не появятся, поправьте Range Limits в CRU.'
            break
        }
        $cur = @{
            5 = [int]$copy[$at + 5] + $(if ($flags -band 1) { 255 } else { 0 })
            6 = [int]$copy[$at + 6] + $(if ($flags -band 2) { 255 } else { 0 })
            7 = [int]$copy[$at + 7] + $(if ($flags -band 4) { 255 } else { 0 })
            8 = [int]$copy[$at + 8] + $(if ($flags -band 8) { 255 } else { 0 })
            9 = [int]$copy[$at + 9]
        }
        $want = @{
            5 = [math]::Min($cur[5], [int][math]::Floor(($allHz | Measure-Object -Minimum).Minimum))
            6 = [math]::Max($cur[6], [int][math]::Ceiling(($allHz | Measure-Object -Maximum).Maximum))
            7 = [math]::Min($cur[7], [int][math]::Floor(($allKHz | Measure-Object -Minimum).Minimum))
            8 = [math]::Max($cur[8], [int][math]::Ceiling(($allKHz | Measure-Object -Maximum).Maximum))
            9 = [math]::Max($cur[9], [int][math]::Ceiling(($allMHz | Measure-Object -Maximum).Maximum / 10))
        }
        if ($want[9] -gt 255) { throw 'Пиксельный клок не помещается в поле Range Limits. Файл не создан.' }
        $newFlags = $flags -band 0x05
        foreach ($pair in @(@(6, 2), @(8, 8))) {
            if ($want[$pair[0]] -gt 255) {
                if ($edid[19] -ne 4) { throw 'Для таких частот нужны смещения диапазона EDID 1.4, а выгрузка EDID 1.3. Файл не создан.' }
                $newFlags = $newFlags -bor $pair[1]
            }
        }
        if ($newFlags -ne $flags) {
            $notes += ('Флаги Range Limits: {0} -> {1}' -f $flags, $newFlags)
            $copy[$at + 4] = [byte]$newFlags
        }
        foreach ($k in 5..9) {
            $off = switch ($k) { 5 { $newFlags -band 1 } 6 { $newFlags -band 2 } 7 { $newFlags -band 4 } 8 { $newFlags -band 8 } default { 0 } }
            $v = $want[$k] - $(if ($off) { 255 } else { 0 })
            $v = [math]::Max(1, [math]::Min(255, $v))
            if ($v -ne $copy[$at + $k]) {
                $notes += ('Байт Range Limits {0}: {1} -> {2} (фактически {3})' -f $k, $copy[$at + $k], $v, $want[$k])
                $copy[$at + $k] = [byte]$v
            }
        }
        break
    }
    Update-Checksums $copy
    [pscustomobject]@{ Bytes = $copy; Notes = $notes }
}

$result = New-Profile $plan
$stream = [IO.File]::Open($output, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try { $stream.Write($result.Bytes, 0, $result.Bytes.Length) }
finally { $stream.Dispose() }
Write-Host "Создан $output"
$result.Notes | Sort-Object -Unique | ForEach-Object { Write-Host "  $_" }
$plan | Select-Object RequestedHz, EncodedHz, ClockMHz | Format-Table -AutoSize
Write-Host 'Настройки Windows не менялись. Сохраните исходную выгрузку; импортируйте новый файл только для той же встроенной панели.'
