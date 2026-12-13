<#
  Диагностика EC (ITE IT5570E) на CHUWI MiniBook X. ТОЛЬКО ЧТЕНИЕ регистров EC.
  (В порты 0x4E/0x4F пишется лишь адрес читаемой ячейки.)

  Нужно: PowerShell от администратора, драйвер PawnIO (https://pawnio.eu)
  и файл LpcIO.bin из релизов https://github.com/namazso/PawnIO.Modules/releases
  Отключать целостность памяти не требуется. HWiNFO и подобные программы закройте.

    .\ec-probe.ps1 -Label charging     # заряжается, ниже 70 %
    .\ec-probe.ps1 -Label full         # 100 %, зарядка подключена
    .\ec-probe.ps1 -Label battery      # зарядка отключена
#>
param(
    [Parameter(Mandatory)][string]$Label,
    [string]$Module = "$PSScriptRoot\LpcIO.bin",
    [int]$SampleSec = 90
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Pawn {
    const string Dll = @"C:\Program Files\PawnIO\PawnIOLib.dll";
    [DllImport(Dll)] public static extern int pawnio_open(out IntPtr h);
    [DllImport(Dll)] public static extern int pawnio_load(IntPtr h, byte[] blob, IntPtr size);
    [DllImport(Dll, CharSet=CharSet.Ansi)] public static extern int pawnio_execute(IntPtr h, string name,
        ulong[] inBuf, IntPtr inSize, ulong[] outBuf, IntPtr outSize, out IntPtr ret);
    [DllImport(Dll)] public static extern int pawnio_close(IntPtr h);
}
'@

$h = [IntPtr]::Zero
function Invoke-Pawn([string]$name, [uint64[]]$in, [int]$outCount = 0) {
    $out = New-Object 'uint64[]' ([Math]::Max($outCount, 1))
    $ret = [IntPtr]::Zero
    $rc = [Pawn]::pawnio_execute($script:h, $name, $in, [IntPtr]$in.Length, $out, [IntPtr]$outCount, [ref]$ret)
    if ($rc -ne 0) { throw ('{0}: ошибка 0x{1:X8}' -f $name, $rc) }
    $out[0]
}
function Set-Cfg([int]$reg, [int]$val) { [void](Invoke-Pawn 'ioctl_superio_outb' @($reg, $val)) }

# I2EC: тот же порядок, что в модуле minibook_ec (fstanis)
function Read-Ec([int]$addr) {
    [void]$script:mutex.WaitOne()
    try {
        Set-Cfg 0x2E 0x11; Set-Cfg 0x2F (($addr -shr 8) -band 0xFF)
        Set-Cfg 0x2E 0x10; Set-Cfg 0x2F ($addr -band 0xFF)
        Set-Cfg 0x2E 0x12
        [int](Invoke-Pawn 'ioctl_superio_inb' @(0x2F) 1)
    } finally { $script:mutex.ReleaseMutex() }
}

if ([Pawn]::pawnio_open([ref]$h) -ne 0) { throw 'Не открылся PawnIO. Драйвер установлен? Запуск от администратора?' }
$mutex = New-Object System.Threading.Mutex($false, 'Global\Access_ISABUS.HTP.Method')
$file = Join-Path $PSScriptRoot ('ec-{0}-{1:yyyyMMdd-HHmmss}.txt' -f $Label, (Get-Date))
try {
    $blob = [IO.File]::ReadAllBytes($Module)
    if ([Pawn]::pawnio_load($h, $blob, [IntPtr]$blob.Length) -ne 0) { throw 'Модуль LpcIO.bin не загрузился' }
    [void](Invoke-Pawn 'ioctl_select_slot' @(1))   # порты 0x4E/0x4F

    $id1 = Read-Ec 0x2000; $id2 = Read-Ec 0x2001
    if ($id1 -ne 0x55 -or $id2 -ne 0x70) { throw ('Это не IT5570E (ID {0:X2} {1:X2}). Стоп.' -f $id1, $id2) }

    $out = [Collections.Generic.List[string]]::new()
    $out.Add("label=$Label time=$(Get-Date -Format s)")
    $out.Add((Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus |
        Select-Object PowerOnline, Charging, Discharging, ChargeRate, DischargeRate, RemainingCapacity, Voltage |
        Format-List | Out-String).Trim())

    # Какие устройства EC опрашивает по шести каналам SMBus
    Write-Host "Слушаю SMBus $SampleSec с..."
    $chan = [ordered]@{ A=0x00,0x02,0x03,0x04,0x05; B=0x11,0x13,0x14,0x15,0x16; C=0x29,0x2B,0x2C,0x2D,0x2E
                        D=0x35,0x37,0x38,0x39,0x3A; E=0xA0,0xA2,0xA3,0xA4,0xA6; F=0xB0,0xB2,0xB3,0xB4,0xB6 }
    $seen = @{}
    $end = (Get-Date).AddSeconds($SampleSec)
    while ((Get-Date) -lt $end) {
        foreach ($c in $chan.Keys) {
            $r = $chan[$c]
            $addr = Read-Ec (0x1C00 + $r[2])
            if ($addr -eq 0) { continue }
            $key = '{0} addr7=0x{1:X2} {2} cmd=0x{3:X2} d0=0x{4:X2} d1=0x{5:X2}' -f $c, ($addr -shr 1),
                $(if ($addr -band 1) {'RD'} else {'WR'}), (Read-Ec (0x1C00 + $r[1])),
                (Read-Ec (0x1C00 + $r[3])), (Read-Ec (0x1C00 + $r[4]))
            $seen[$key] = 1 + $seen[$key]
        }
    }
    $out.Add('--- SMBUS ---')
    $seen.GetEnumerator() | Sort-Object Name | ForEach-Object { $out.Add("$($_.Name) n=$($_.Value)") }

    # Два снимка памяти и GPIO/ADC/PWM, чтобы отличить «шумящие» байты
    $regions = @(@(0x0000,0x0FFF), @(0x1600,0x16FF), @(0x1800,0x18FF), @(0x1900,0x19FF))
    foreach ($pass in 1,2) {
        foreach ($reg in $regions) {
            Write-Host ('Снимок {0}: 0x{1:X4}-0x{2:X4}' -f $pass, $reg[0], $reg[1])
            for ($base = $reg[0]; $base -le $reg[1]; $base += 16) {
                $bytes = 0..15 | ForEach-Object { '{0:X2}' -f (Read-Ec ($base + $_)) }
                $out.Add(('P{0} {1:X4}: {2}' -f $pass, $base, ($bytes -join ' ')))
            }
        }
    }
    $out | Set-Content -Path $file -Encoding UTF8
    Write-Host "Готово: $file"
} finally {
    [void][Pawn]::pawnio_close($h)
}
