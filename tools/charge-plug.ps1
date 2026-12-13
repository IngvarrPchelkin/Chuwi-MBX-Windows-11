<#
  Лимит заряда для CHUWI MiniBook X: держит батарею между -Low и -High,
  включая и выключая зарядку умной розеткой. В прошивку ноутбука ничего не пишет.

  Примеры:
    .\charge-plug.ps1 -Plug Notify
    .\charge-plug.ps1 -Plug ShellyGen2 -Address 192.168.1.50
    .\charge-plug.ps1 -Plug ShellyGen1 -Address 192.168.1.50
    .\charge-plug.ps1 -Plug Tasmota    -Address 192.168.1.50
    .\charge-plug.ps1 -Plug Yandex     -DeviceId <id> -Token <OAuth-токен>
#>
param(
    [ValidateSet('Notify','ShellyGen1','ShellyGen2','Tasmota','Yandex')]
    [string]$Plug = 'Notify',
    [string]$Address,
    [string]$DeviceId,
    [string]$Token,
    [ValidateRange(20,95)][int]$Low  = 75,
    [ValidateRange(25,100)][int]$High = 80,
    [int]$PeriodSec = 60,
    [int]$FailSafeSec = 300,   # розетка сама выключится, если скрипт замолчал (Shelly, Tasmota)
    [string]$Log = "$env:LOCALAPPDATA\minibook-charge-limit.log"
)
$ErrorActionPreference = 'Stop'
if ($Low -ge $High) { throw '-Low должен быть меньше -High' }
if ($Plug -like 'Shelly*' -or $Plug -eq 'Tasmota') { if (-not $Address) { throw 'Нужен -Address (IP розетки)' } }
if ($Plug -eq 'Yandex' -and (-not $DeviceId -or -not $Token)) { throw 'Нужны -DeviceId и -Token' }

function Write-Log($msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $msg
    Write-Host $line
    Add-Content -Path $Log -Value $line -Encoding UTF8
}

function Set-Plug([bool]$On) {
    switch ($Plug) {
        'ShellyGen2' {
            $u = "http://$Address/rpc/Switch.Set?id=0&on=$($On.ToString().ToLower())"
            if ($On) { $u += "&toggle_after=$FailSafeSec" }
            Invoke-RestMethod $u -TimeoutSec 10 | Out-Null
        }
        'ShellyGen1' {
            $u = "http://$Address/relay/0?turn=$(if ($On) {'on'} else {'off'})"
            if ($On) { $u += "&timer=$FailSafeSec" }
            Invoke-RestMethod $u -TimeoutSec 10 | Out-Null
        }
        'Tasmota' {
            $base = "http://$Address/cm?cmnd="
            if ($On) { Invoke-RestMethod "$base$([uri]::EscapeDataString("PulseTime1 $($FailSafeSec + 100)"))" -TimeoutSec 10 | Out-Null }
            Invoke-RestMethod "$base$([uri]::EscapeDataString("Power1 $(if ($On) {'On'} else {'Off'})"))" -TimeoutSec 10 | Out-Null
        }
        'Yandex' {
            $body = @{ devices = @(@{ id = $DeviceId; actions = @(@{
                type = 'devices.capabilities.on_off'; state = @{ instance = 'on'; value = $On } }) }) } |
                ConvertTo-Json -Depth 8
            $r = Invoke-RestMethod 'https://api.iot.yandex.net/v1.0/devices/actions' -Method Post -Body $body `
                -ContentType 'application/json' -Headers @{ Authorization = "Bearer $Token" } -TimeoutSec 15
            if (($r | ConvertTo-Json -Depth 10) -match '"ERROR"') { throw 'Яндекс вернул ошибку устройства' }
        }
    }
}

$want = $null      # $true = заряжать
$lastShown = $null
Write-Log "Старт: режим $Plug, диапазон $Low-$High %"
while ($true) {
    try {
        $b = Get-CimInstance Win32_Battery | Select-Object -First 1
        if (-not $b) { throw 'Батарея не найдена' }
        $pct = [int]$b.EstimatedChargeRemaining

        if     ($pct -ge $High) { $want = $false }
        elseif ($pct -le $Low)  { $want = $true }
        elseif ($null -eq $want) { $want = $true }

        if ($Plug -eq 'Notify') {
            $onAc = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus | Select-Object -First 1).PowerOnline
            if (($pct -ge $High -and $onAc) -or ($pct -le $Low -and -not $onAc)) {
                [console]::Beep(1000, 400)
                $text = if ($onAc) { "Заряд $pct%. Отключите зарядку." } else { "Заряд $pct%. Подключите зарядку." }
                (New-Object -ComObject WScript.Shell).Popup($text, 20, 'MiniBook X', 64) | Out-Null
            }
        } else {
            Set-Plug $want   # повторяем каждый цикл: это продлевает защитный таймер
        }
        $state = "$pct% -> зарядка $(if ($want) {'ВКЛ'} else {'ВЫКЛ'})"
        if ($want -ne $lastShown) { Write-Log $state; $lastShown = $want }
    } catch {
        Write-Log "Ошибка: $($_.Exception.Message)"
        $lastShown = $null
    }
    Start-Sleep -Seconds $PeriodSec
}
