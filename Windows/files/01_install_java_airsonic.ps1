$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$repo        = 'airsonic/airsonic'
$work        = 'C:\airsonic-build'
$airsonicDir = 'C:\Airsonic'
$airsonicHome = "$airsonicDir\home"
$initDir     = 'C:\ProgramData\Airsonic-init'
New-Item -Path $work -ItemType Directory -Force | Out-Null

New-Item -Path $initDir -ItemType Directory -Force | Out-Null
icacls $initDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null

$releases = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases?per_page=100" -Headers @{ Accept = 'application/vnd.github+json' }
$stable = $releases | ForEach-Object { $_ } |
    Where-Object { -not $_.draft -and -not $_.prerelease -and $_.tag_name -match '^v?\d+\.\d+\.\d+$' } |
    Sort-Object { [version]($_.tag_name -replace '^v', '') } -Descending |
    Select-Object -First 1
if (-not $stable) { throw "Stable Airsonic release not found in $repo" }
$airsonicVersion = $stable.tag_name -replace '^v', ''
Write-Host "Latest stable Airsonic ($repo): $airsonicVersion"

$asset = $stable.assets | Where-Object { $_.name -eq 'airsonic.war' } | Select-Object -First 1
if (-not $asset) { throw "airsonic.war not found in release $($stable.tag_name)" }
$warSha = if ($asset.digest) { $asset.digest -replace '^sha256:', '' } else { $null }
if (-not $warSha) {
    $sums = $stable.assets | Where-Object { $_.name -match 'checksums.*\.sha(256)?$' } | Select-Object -First 1
    if ($sums) {
        $line = ((Invoke-WebRequest -Uri $sums.browser_download_url -UseBasicParsing).Content -split "`n") |
            Where-Object { $_ -match '\s\*?airsonic\.war\s*$' } | Select-Object -First 1
        if ($line) { $warSha = ($line -split '\s+')[0] }
    }
}
Write-Host "Downloading $($asset.browser_download_url)"
$war = "$work\airsonic.war"
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $war -UseBasicParsing
if ($warSha) {
    if ((Get-FileHash -Path $war -Algorithm SHA256).Hash -ne $warSha) { throw 'airsonic.war SHA256 mismatch' }
    Write-Host 'airsonic.war SHA256 checksum OK'
}
else { Write-Host 'WARNING: SHA256 for airsonic.war is not published, checksum skipped' }

$warDir = "$work\war"
if (Test-Path $warDir) { Remove-Item -Path $warDir -Recurse -Force }
[System.IO.Compression.ZipFile]::ExtractToDirectory($war, $warDir)
Select-String -Path "$warDir\META-INF\MANIFEST.MF" -Pattern '^(Implementation-Version|Build-Jdk-Spec|Spring-Boot-Version):' | ForEach-Object { $_.Line } | Write-Host

$appClass = "$warDir\WEB-INF\classes\org\airsonic\player\Application.class"
if (-not (Test-Path $appClass)) { throw 'Application.class not found in war' }
$header     = [System.IO.File]::ReadAllBytes($appClass)
$classMajor = $header[6] * 256 + $header[7]
$javaMajor  = $classMajor - 44
Write-Host "Application.class: class file major $classMajor -> requires Java $javaMajor"
if ($javaMajor -lt 8 -or $javaMajor -gt 40) { throw "Unexpected Java version: $javaMajor" }

$adoptium = "https://api.adoptium.net/v3/assets/latest/$javaMajor/hotspot?architecture=x64&image_type=jdk&os=windows&vendor=eclipse"
$jdk      = Invoke-RestMethod -Uri $adoptium | Select-Object -First 1
if (-not $jdk) { throw "Temurin JDK $javaMajor for Windows x64 not found" }
Write-Host "Temurin release: $($jdk.release_name)"

$jdkZip = "$work\jdk.zip"
Invoke-WebRequest -Uri $jdk.binary.package.link -OutFile $jdkZip -UseBasicParsing
if ((Get-FileHash -Path $jdkZip -Algorithm SHA256).Hash -ne $jdk.binary.package.checksum) { throw 'JDK SHA256 mismatch' }
Write-Host 'JDK SHA256 checksum OK'

$javaDir = "C:\Java\temurin-$javaMajor"
if (Test-Path $javaDir) { Remove-Item -Path $javaDir -Recurse -Force }
New-Item -Path 'C:\Java' -ItemType Directory -Force | Out-Null
Expand-Archive -Path $jdkZip -DestinationPath "$work\jdk" -Force
$inner = Get-ChildItem -Path "$work\jdk" -Directory | Select-Object -First 1
Move-Item -Path $inner.FullName -Destination $javaDir
[Environment]::SetEnvironmentVariable('JAVA_HOME', $javaDir, 'Machine')
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if ($machinePath -notlike "*$javaDir\bin*") {
    [Environment]::SetEnvironmentVariable('Path', "$machinePath;$javaDir\bin", 'Machine')
}

cmd /c "$javaDir\bin\java.exe -version 2>&1"

foreach ($d in $airsonicDir, $airsonicHome, 'C:\Music', 'C:\Music\Podcast', 'C:\Playlists') {
    New-Item -Path $d -ItemType Directory -Force | Out-Null
}
Copy-Item -Path $war -Destination "$airsonicDir\airsonic.war" -Force
@(
    "AIRSONIC_VERSION=$airsonicVersion"
    "JAVA_VERSION=$($jdk.release_name)"
) | Set-Content -Path "$airsonicDir\VERSION" -Encoding ASCII

if (-not (Get-NetFirewallRule -DisplayName 'Airsonic 4040' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -DisplayName 'Airsonic 4040' -Direction Inbound -Protocol TCP -LocalPort 4040 -Action Allow | Out-Null
}

$javaArgs = '-Xmx512m -Djava.awt.headless=true ' +
            "-Dairsonic.home=$airsonicHome " +
            '-Dairsonic.defaultMusicFolder=C:\Music -Dairsonic.defaultPodcastFolder=C:\Music\Podcast ' +
            '-Dairsonic.defaultPlaylistFolder=C:\Playlists -Dserver.port=4040 ' +
            "-jar $airsonicDir\airsonic.war"
$action    = New-ScheduledTaskAction -Execute "$javaDir\bin\java.exe" -Argument $javaArgs -WorkingDirectory $airsonicDir
$trigger   = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 `
                 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'AirsonicServer' -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null
Get-ScheduledTask -TaskName 'AirsonicServer' | Format-Table TaskName, State -AutoSize

@{
    airsonicVersion = $airsonicVersion
    javaMajor       = $javaMajor
    jdkRelease      = $jdk.release_name
    javaExe         = "$javaDir\bin\java.exe"
} | ConvertTo-Json | Set-Content -Path "$work\build.json" -Encoding ASCII
