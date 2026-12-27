#Requires -Version 7.0
<#
Example: ./scripts/measure_mumu_listening.ps1 -Manager <MuMuManager.exe> -OutputDirectory <new-folder> -Count 6 -Rounds 1
Run only on the dedicated 1600x900 MuMu test player. Open the downloaded
chapter from the audio cache, pause it, and disconnect the guest network.
This script does not install apps, change settings or manage ADB connections.
All coordinates and expected positions are specific to this fixture. Use
-Count 24 with Forward and Interleaved to compare the same target set.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [ValidateRange(1, 1000)][int]$Count = 12,
    [ValidateRange(1, 20)][int]$Rounds = 5,
    [ValidateSet('Distant', 'Forward', 'Interleaved')][string]$Pattern = 'Distant',
    [Parameter(Mandatory)][string]$Manager,
    [string]$Adb = 'adb',
    [int]$Instance = 1
)

$ErrorActionPreference = 'Stop'
$info = & $Manager info -v $Instance | ConvertFrom-Json
if ($info.name -ne '听书进阶验收' -or !$info.is_android_started -or
    $info.adb_host_ip -ne '127.0.0.1' -or !$info.adb_port) {
    throw 'Expected the dedicated running MuMu listening instance'
}
$serial = "$($info.adb_host_ip):$($info.adb_port)"
$package = 'com.fqapp.fqapp.mod'
function Read-Guest([string]$Command) {
    $lines = & $Adb -s $serial shell $Command
    if ($LASTEXITCODE) { throw "Guest read failed ($LASTEXITCODE)" }
    return $lines
}

function Confirm-ListeningFixture {
    $focus = Read-Guest 'dumpsys -t 2 window | grep mCurrentFocus'
    $display = Read-Guest 'dumpsys -t 2 window displays | grep "cur=" | head -1'
    if ($focus -notmatch 'com\.fqapp\.fqapp\.mod/' -or $display -notmatch 'cur=1600x900\s' -or
        (Read-Guest "pidof $package") -ne $appProcess) {
        throw 'Expected the same foreground test process and a 1600x900 display'
    }
}

function Read-PausedClock {
    $tree = (& $Adb -s $serial exec-out uiautomator dump /dev/tty) -join ''
    if (!$tree.Contains($package) -or !$tree.Contains('第1章 这不是他的沙发') -or
        !$tree.Contains('估算字幕') -or !$tree.Contains('[755,752][845,842]') -or
        $tree -notmatch '(\d\d):(\d\d)/10:30') {
        throw 'Expected the paused first chapter, estimated captions and the calibrated layout'
    }
    $seconds = 60 * [int]$Matches[1] + [int]$Matches[2]
    $session = Read-Guest 'dumpsys -t 3 media_session | awk ''/package=/{wanted=($1=="package=com.fqapp.fqapp.mod")} wanted && /state=PlaybackState/{print;exit}'''
    if (!$session -or $session -notmatch 'state=2, position=(\d+),') {
        throw 'Expected a paused listening session'
    }
    $position = [long]$Matches[1]
    if ([math]::Abs($seconds - $position / 1000) -gt 1.1) { throw 'Screen and session disagree' }
    return $position
}

function Get-TapSequence {
    if ($Pattern -eq 'Distant') {
        return '721:240791 538:63100 924:437903 622:144663 865:380614 505:31057'
    }
    # Two orders of the same 24 targets. Interleaving the upper and lower
    # halves makes every jump longer than the configured forward buffer.
    $order = if ($Pattern -eq 'Forward') { 1..24 } else {
        foreach ($i in 1..12) { $i + 12; $i }
    }
    $pairs = foreach ($index in $order) {
        $x = 476 + 10 * $index
        # Interpolate the calibrated endpoints (476, 2899) and (924, 437903).
        $target = [math]::Round(2899 + ($x - 476) * (437903 - 2899) / (924 - 476))
        "${x}:$target"
    }
    return $pairs -join ' '
}

$sequence = Get-TapSequence
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Choose a new output directory' }
$apk = (Read-Guest "pm path $package" | Select-Object -First 1) -replace '^package:', ''
if ($apk -notmatch '^/data/app/[a-zA-Z0-9/._=~-]+/base\.apk$') { throw 'Unexpected APK path' }
$hash = ((Read-Guest "sha256sum $apk") -split ' ')[0]
$appProcess = Read-Guest "pidof $package"
if ($appProcess -notmatch '^\d+$') { throw 'Expected one running test process' }
if ((Read-Guest 'getconf CLK_TCK') -ne '100') { throw 'Expected 100 clock ticks per second' }
Confirm-ListeningFixture
if ((Read-Guest 'dumpsys -t 3 connectivity | grep "Active default network"') -notmatch 'network: none') {
    throw 'Expected no active default network'
}
$null = Read-PausedClock
$null = New-Item -ItemType Directory -Path $OutputDirectory
$output = Join-Path $OutputDirectory 'observations.csv'
"round,step,x,expected_ms,uptime_ms,frame_ms,state,position_ms,cpu_ms,main_ms,raster_ms,loader_ms,playback_ms,rx_bytes,tx_bytes,tap_ms" |
    Set-Content -LiteralPath $output -Encoding ascii

# Sample in the guest. Host process startup and USB/ADB round trips do not
# determine the interval between taps. Never tap through a lost foreground.
$program = @'
pkg=com.fqapp.fqapp.mod
p=__PID__
surface=$(dumpsys -t 3 SurfaceFlinger --list | grep '^SurfaceView\[com.fqapp.fqapp.mod/.*(BLAST)#' | tail -1)
test -n "$surface" || exit 2
foreground() {
  test "$(pidof "$pkg")" = "$p" &&
    dumpsys -t 2 window displays | grep 'cur=' | head -1 | grep -q 'cur=1600x900 ' &&
    dumpsys -t 2 window | grep 'mCurrentFocus=' | grep -qF "$pkg/"
}
observe() {
  frame=$(dumpsys -t 2 SurfaceFlinger --latency "$surface" | awk 'NF==3 && $2>0 && $2<9e18 {last=$2} END{printf "%.0f", last/1e6}')
  time=$(awk '{printf "%.0f", $1*1000}' /proc/uptime)
  media=$(dumpsys -t 2 media_session | awk '/package=/{matchPkg=($1=="package=com.fqapp.fqapp.mod")}
    matchPkg && /state=PlaybackState/ {sub(/^.*\{state=/,"");sub(/, position=/," ");sub(/,.*/,"");print;exit}')
  set -- $media
  test "$#" -eq 2 || exit 3
  ticks=$(cat /proc/$p/stat /proc/$p/task/*/stat 2>/dev/null | awk -v pid="$p" '
    {i=index($0,") "); split(substr($0,i+2),v," "); ms=(v[12]+v[13])*10}
    NR==1 {app=ms; next}
    $1==pid {main=ms}
    /\.raster\)/ {raster+=ms}
    /ExoPlayer:Loade/ {loader+=ms}
    /ExoPlayer:Playb/ {player+=ms}
    END{printf "%d,%d,%d,%d,%d",app,main,raster,loader,player}')
  link=$(awk '/wlan0:/ {printf "%s,%s",$2,$10}' /proc/net/dev)
  echo "__ROUND__,$i,$x,$target,$time,$frame,$1,$2,$ticks,${link:-,},$tap"
  if [ "$i" -gt 0 ]; then
    test "$frame" -gt "$tap" || exit 4
    test "$1" = 3 || test "$1" = 6 || exit 5
    test "$2" -ge "$((target-250))" && test "$2" -le "$((target+2000))" || exit 6
  fi
}
foreground || exit 7
i=0; x=476; target=2899; tap=0
observe
foreground || exit 7
input tap 800 796; sleep 2
while [ "$i" -lt __COUNT__ ]; do
  for pair in __SEQUENCE__; do
    foreground || exit 7
    i=$((i+1)); x=${pair%:*}; target=${pair#*:}
    tap=$(awk '{printf "%.0f", $1*1000}' /proc/uptime)
    input tap "$x" 710
    sleep 1.9 &
    timer=$!
    sleep 1.04
    observe
    wait "$timer"
    test "$i" -lt __COUNT__ || break
  done
done
foreground || exit 7
input tap 800 796; sleep 1.25
'@

foreach ($round in 1..$Rounds) {
    if ((Read-Guest 'dumpsys -t 3 connectivity | grep "Active default network"') -notmatch 'network: none') {
        throw 'Expected no active default network'
    }
    if ($round -gt 1) { $null = Read-PausedClock }
    Confirm-ListeningFixture
    $null = Read-Guest 'input tap 476 710; sleep 1'
    if ((Read-PausedClock) -ne 2899) { throw 'Unexpected initial position' }
    $sh = $program.Replace('__ROUND__', $round).Replace('__COUNT__', $Count).Replace('__PID__', $appProcess).Replace("`r", '')
    $sh = $sh.Replace('__SEQUENCE__', $sequence)
    & $Adb -s $serial shell $sh | ForEach-Object {
        if ($_ -notmatch '^\d+,\d+,') { throw 'Invalid observation' }
        Add-Content -LiteralPath $output -Value $_ -Encoding ascii
        if ([int]($_.Split(',')[1]) % 25 -eq 0) { Write-Host "Round $round $_" }
    }
    if ($LASTEXITCODE) { throw "Run stopped ($LASTEXITCODE). Inspect the last observation before resuming." }
    $end = Read-PausedClock
    $rows = @(Import-Csv -LiteralPath $output | Where-Object { [int]$_.round -eq $round })
    if ($rows.Count -ne $Count + 1) { throw 'Missing observations' }
    $offline = (Read-Guest 'dumpsys -t 3 connectivity | grep "Active default network"') -match 'network: none'
    if (!$offline) { throw 'Network changed during measurement' }
    $sample = [pscustomobject]@{
        round = $round; count = $Count; pattern = $Pattern; process = $appProcess; apk = $hash
        elapsed_ms = [long]$rows[-1].uptime_ms - [long]$rows[0].uptime_ms
        cpu_ms = [long]$rows[-1].cpu_ms - [long]$rows[0].cpu_ms
        paused_ms = $end
    }
    $sample | Export-Csv -LiteralPath (Join-Path $OutputDirectory 'rounds.csv') -Append
    $sample | ConvertTo-Json -Compress
}
