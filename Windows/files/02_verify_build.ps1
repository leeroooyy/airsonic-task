$ErrorActionPreference = 'Stop'

$work     = 'C:\airsonic-build'
$testHome = "$work\home"
$build    = Get-Content -Path "$work\build.json" -Raw | ConvertFrom-Json

function ConvertTo-Hex([string]$s) { -join ([System.Text.Encoding]::UTF8.GetBytes($s) | ForEach-Object { $_.ToString('x2') }) }
function Get-RestStatus([string]$method, [string]$pass, [string]$extra = '') {
    $url = "http://127.0.0.1:4040/rest/$method.view?u=admin&p=enc:$(ConvertTo-Hex $pass)&v=1.15.0&c=packer&f=json$extra"
    try { (Invoke-RestMethod -Uri $url -TimeoutSec 10).'subsonic-response'.status } catch { '' }
}

Get-ScheduledTask -TaskName 'AirsonicServer' | Format-Table TaskName, State -AutoSize
if (Test-Path $testHome) { Remove-Item -Path $testHome -Recurse -Force }
New-Item -Path $testHome -ItemType Directory -Force | Out-Null

$proc = Start-Process -FilePath $build.javaExe -PassThru -NoNewWindow -WorkingDirectory $work `
            -ArgumentList '-Xmx512m', '-Djava.awt.headless=true', "-Dairsonic.home=$testHome", '-Dserver.port=4040', '-jar', 'C:\Airsonic\airsonic.war' `
            -RedirectStandardOutput "$work\verify.out" -RedirectStandardError "$work\verify.err"

$ready = $false
for ($i = 1; $i -le 60; $i++) {
    Start-Sleep -Seconds 5
    if ((Get-RestStatus 'ping' 'admin') -eq 'ok') { $ready = $true; break }
    if ($proc.HasExited) { Write-Host 'Airsonic process exited'; break }
    Write-Host "Waiting for Airsonic... ($i/60)"
}
if (-not $ready) {
    Get-Content -Path "$work\verify.out", "$work\verify.err" -Tail 40 -ErrorAction SilentlyContinue | Write-Host
    throw 'Airsonic did not start'
}
Write-Host 'REST ping with default admin/admin: ok'

if (-not (Get-NetTCPConnection -State Listen -LocalPort 4040 -ErrorAction SilentlyContinue)) { throw 'Port 4040 is not listening' }
$resp = Invoke-WebRequest -Uri 'http://127.0.0.1:4040/login' -UseBasicParsing
Write-Host "GET /login: HTTP $($resp.StatusCode)"
if ($resp.StatusCode -ne 200) { throw 'Airsonic /login is not available' }

$testPass = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 16 | ForEach-Object { [char]$_ })
if ((Get-RestStatus 'changePassword' 'admin' "&username=admin&password=enc:$(ConvertTo-Hex $testPass)") -ne 'ok') { throw 'REST changePassword failed' }
if ((Get-RestStatus 'ping' $testPass) -ne 'ok') { throw 'New password does not work' }
if ((Get-RestStatus 'ping' 'admin') -ne 'failed') { throw 'Old password still works' }
Write-Host 'REST changePassword: ok (new password works, admin/admin rejected)'

Stop-Process -Id $proc.Id -Force
$proc.WaitForExit(60000) | Out-Null
Start-Sleep -Seconds 3
Remove-Item -Path $testHome -Recurse -Force
if (Get-ChildItem -Path 'C:\Airsonic\home' -Force) { throw 'AIRSONIC_HOME must be empty in the image' }

Write-Host "BUILD_SUMMARY airsonic=$($build.airsonicVersion) java=$($build.jdkRelease)"
