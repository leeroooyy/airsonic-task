$ErrorActionPreference = 'Stop'

$initDir  = 'C:\ProgramData\Airsonic-init'
$credsDir = 'C:\ProgramData\Airsonic_creds'
$creds    = "$credsDir\credentials.txt"
$taskName = 'Airsonic-FirstBoot'

function ConvertTo-Hex([string]$s) { -join ([System.Text.Encoding]::UTF8.GetBytes($s) | ForEach-Object { $_.ToString('x2') }) }
function Get-RestStatus([string]$method, [string]$pass, [string]$extra = '') {
    $url = "http://127.0.0.1:4040/rest/$method.view?u=admin&p=enc:$(ConvertTo-Hex $pass)&v=1.15.0&c=firstboot&f=json$extra"
    try { (Invoke-RestMethod -Uri $url -TimeoutSec 10).'subsonic-response'.status } catch { '' }
}

Start-Transcript -Path (Join-Path $initDir 'firstboot.log') -Append | Out-Null
try {
    if (Test-Path $creds) {
        Write-Output 'Credentials already exist, nothing to do'
        return
    }
    New-Item -Path $credsDir -ItemType Directory -Force | Out-Null
    icacls $credsDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null

    # Служба має бути запущена (якщо автозапуск ще не спрацював — запускаємо)
    if ((Get-ScheduledTask -TaskName 'AirsonicServer').State -ne 'Running') { Start-ScheduledTask -TaskName 'AirsonicServer' }

    # Чекаємо, поки Airsonic створить базу і REST API відповість на admin/admin (до 10 хв)
    $ready = $false
    for ($i = 1; $i -le 120; $i++) {
        if ((Get-RestStatus 'ping' 'admin') -eq 'ok') { $ready = $true; break }
        Start-Sleep -Seconds 5
    }
    if (-not $ready) { throw 'Airsonic REST API is not available with default credentials' }

    # Випадковий пароль адміністратора (12-17 символів)
    $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] (Get-Random -Minimum 12 -Maximum 18)
    $rng.GetBytes($bytes)
    $adminPass = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })

    if ((Get-RestStatus 'changePassword' 'admin' "&username=admin&password=enc:$(ConvertTo-Hex $adminPass)") -ne 'ok') { throw 'REST changePassword failed' }
    if ((Get-RestStatus 'ping' $adminPass) -ne 'ok') { throw 'New admin password does not work' }
    Write-Output "Airsonic admin password changed ($($adminPass.Length) chars)"

    # Публічний IP з метаданих EC2 (IMDSv2) — адреса веб-інтерфейсу
    $publicIp = '<public-ip>'
    try {
        $imds     = Invoke-RestMethod -Method PUT -Uri 'http://169.254.169.254/latest/api/token' -Headers @{ 'X-aws-ec2-metadata-token-ttl-seconds' = '60' } -TimeoutSec 5
        $publicIp = Invoke-RestMethod -Uri 'http://169.254.169.254/latest/meta-data/public-ipv4' -Headers @{ 'X-aws-ec2-metadata-token' = $imds } -TimeoutSec 5
    }
    catch { Write-Output "No public IP: $($_.Exception.Message)" }

    @(
        '# Airsonic - credentials of this VM (generated on first start)'
        "AIRSONIC_URL=http://${publicIp}:4040/"
        'ADMIN_USER=admin'
        "ADMIN_PASSWORD=$adminPass"
        'MUSIC_FOLDER=C:\Music'
    ) + @(Get-Content -Path 'C:\Airsonic\VERSION') | Set-Content -Path $creds -Encoding UTF8

    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Output 'Airsonic credentials generated'
}
catch {
    Write-Output "ERROR: $($_.Exception.Message)"
    throw
}
finally {
    Stop-Transcript | Out-Null
}
