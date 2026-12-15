#Requires -Version 5.1
<#
.SYNOPSIS
Разбирает файл EDID, выгруженный из CRU (Export), или создаёт новый .bin с дополнительными режимами 1200x1920.

.DESCRIPTION
Работает только с файлами, ничего не пишет в систему: ни реестр, ни драйвер, ни оборудование.
Берёт прогрессивный 18-байтовый DTD 1200x1920 и клонирует его, меняя только тактовую частоту пикселей
(тайминги по ширине и высоте не трогаются). Новые записи кладёт в свободные места базового блока или блоков CTA-861,
при нехватке места добавляет один блок CTA-861. Диапазон частот (Range Limits) расширяет, только если новая
частота выходит за него. DisplayID не разбирается.
Родная частота панели MiniBook X по таймингам из VBT: 50 Гц (клок 136887 кГц, htotal 1268, vtotal 2159).
Формула: клок (кГц) = Гц x htotal x vtotal / 1000. Дробные частоты допустимы: -AddHz 60.5,66,80.25.

Скрипт первоначально составлен Claude в Perplexity по запросу автора репозитория; здесь переведён и дополнен
выводом идентификации панели. Применение файла делается вручную в CRU (Import) и restart64.exe, см. docs/13-refresh-rate.md.
Экспортированные .bin содержат серийный номер и название монитора: в репозиторий их не добавляйте.

.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -AddHz 75 -OutputBin .\chuwi-test-75.bin
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -AddHz 55,60,65,70,75,80,85,90,95,100,105,110,115 -AllowAbove90 -OutputBin .\chuwi-50-115.bin
.EXAMPLE
.\cru-edid-profile.ps1 -InputBin .\chuwi-original.bin -SourceHz 50 -AddHz 60.5,66,80.25,91 -OutputBin .\chuwi-forum.bin
.NOTES
-Separate создаёт отдельный файл на каждую частоту: имя-95.bin, имя-100.bin и так далее.
Блоки EDID: https://learn.microsoft.com/en-us/windows-hardware/drivers/display/overriding-monitor-edids
Формат DTD: https://en.wikipedia.org/wiki/Extended_Display_Identification_Data
#>
[CmdletBinding(DefaultParameterSetName = 'Inspect')]
param(
    [Parameter(Mandatory)]
    [string]$InputBin,
    [Parameter(ParameterSetName = 'Generate')]
    [ValidateRange(1, 200)]
    [double]$SourceHz,
    [Parameter(Mandatory, ParameterSetName = 'Generate')]
    [ValidateRange(40, 150)]
    [double[]]$AddHz,
    [Parameter(Mandatory, ParameterSetName = 'Generate')]
    [string]$OutputBin,
    [Parameter(ParameterSetName = 'Generate')]
    [switch]$AllowAbove90,
    [Parameter(ParameterSetName = 'Generate')]
    [switch]$Separate
)

$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $InputBin
if ($file -isnot [IO.FileInfo] -or $file.Length -lt 128 -or
    $file.Length -gt 32768 -or $file.Length % 128 -ne 0) {
    throw 'Нужен двоичный файл EDID из CRU (Export, .bin) из целых 128-байтовых блоков.'
}
$edid = [IO.File]::ReadAllBytes($file.FullName)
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

function Read-Timing([byte[]]$Bytes, [int]$At, [string]$Location) {
    $clock = [int]$Bytes[$At] + ([int]$Bytes[$At + 1] -shl 8)
    if ($clock -eq 0) { return }
    $w = [int]$Bytes[$At + 2] + (([int]$Bytes[$At + 4] -band 0xF0) -shl 4)
    $hb = [int]$Bytes[$At + 3] + (([int]$Bytes[$At + 4] -band 0x0F) -shl 8)
    $h = [int]$Bytes[$At + 5] + (([int]$Bytes[$At + 7] -band 0xF0) -shl 4)
    $vb = [int]$Bytes[$At + 6] + (([int]$Bytes[$At + 7] -band 0x0F) -shl 8)
    if ($w -ne 1200 -or $h -ne 1920 -or $hb -eq 0 -or $vb -eq 0 -or
        ($Bytes[$At + 17] -band 0x80) -ne 0) { return }
    [pscustomobject]@{
        Location = $Location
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
    throw 'В базовом блоке и блоках CTA нет прогрессивного DTD 1200x1920. Посмотрите активный тайминг в CRU или пришлите выгрузку.'
}
if ($PSCmdlet.ParameterSetName -eq 'Inspect') {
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
if ($matchesHz.Count -ne 1) {
    throw 'Исходный тайминг не найден или неоднозначен. Сначала запустите без -SourceHz, затем выберите единственный с -SourceHz.'
}
if (-not $AllowAbove90 -and @($AddHz | Where-Object { $_ -gt 90 }).Count -gt 0) {
    throw 'Частоты выше 90 Гц это разгон матрицы. Добавьте -AllowAbove90 (лучше ещё и -Separate). Файл не создан.'
}
$template = $matchesHz[0]
$pixels = [double]$template.HTotal * $template.VTotal
$plan = @()
foreach ($hz in ($AddHz | Sort-Object -Unique)) {
    $units = [int][math]::Round($hz * $pixels / 10000.0)
    if ($units -lt 1 -or $units -gt 65535) { throw "Частоту $hz Гц нельзя записать в DTD." }
    $actual = ($units * 10000.0) / $pixels
    $same = @($timings | Where-Object { [math]::Abs($_.ExactHz - $actual) -lt 0.02 })
    if ($same.Count -gt 0 -or @($plan | Where-Object { $_.ClockUnits -eq $units }).Count -gt 0) {
        Write-Host "Пропускаю $hz Гц: уже есть."
        continue
    }
    $plan += [pscustomobject]@{
        RequestedHz = $hz
        EncodedHz = [math]::Round($actual, 4)
        ClockMHz = $units / 100.0
        ClockUnits = $units
    }
}
if ($plan.Count -eq 0) { throw 'Запрошенные частоты уже есть в DTD базового блока и блоков CTA. Файл не создан.' }

$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputBin)
if ([IO.Path]::GetExtension($output) -ne '.bin') { throw 'У выходного файла должно быть расширение .bin.' }
$jobs = @()
if ($Separate) {
    $stem = [IO.Path]::Combine([IO.Path]::GetDirectoryName($output), [IO.Path]::GetFileNameWithoutExtension($output))
    foreach ($item in $plan) {
        $label = ('{0}' -f $item.RequestedHz).Replace(',', '.').Replace('.', '_')
        $jobs += [pscustomobject]@{ Path = "$stem-$label.bin"; Items = @($item) }
    }
} else {
    $jobs += [pscustomobject]@{ Path = $output; Items = $plan }
}
foreach ($job in $jobs) {
    if (Test-Path -LiteralPath $job.Path) {
        throw "Файл уже существует: $($job.Path). Выберите другое имя; ничего не записано."
    }
}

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
    foreach ($at in $ctaFree) { $free.Add($at) }
    $notes = @()
    foreach ($item in $Items) {
        $dest = -1
        # Keep the first (preferred) base DTD and all non-dummy descriptors.
        # Insert after the last base DTD, leaving all text/range descriptors in order.
        if ($copy[54] -ne 0 -or $copy[55] -ne 0) {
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
    $allHz = @($timings.ExactHz) + @($Items.EncodedHz)
    $allMHz = @($timings.ClockMHz) + @($Items.ClockMHz)
    $allKHz = @($timings | ForEach-Object { $_.ClockMHz * 1000 / $_.HTotal }) +
        @($Items | ForEach-Object { $_.ClockMHz * 1000 / $template.HTotal })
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

foreach ($job in $jobs) {
    $result = New-Profile $job.Items
    $stream = [IO.File]::Open($job.Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($result.Bytes, 0, $result.Bytes.Length) }
    finally { $stream.Dispose() }
    Write-Host "Создан $($job.Path)"
    $result.Notes | Sort-Object -Unique | ForEach-Object { Write-Host "  $_" }
    $job.Items | Select-Object RequestedHz, EncodedHz, ClockMHz | Format-Table -AutoSize
}
Write-Host 'Настройки Windows не менялись. Сохраните исходную выгрузку; импортируйте новый файл только для той же встроенной панели.'
