# Called by release_test.ps1 with real Signer output and an ephemeral public key.
param([string]$Work, [string]$PublicKey)
$ErrorActionPreference = 'Stop'
$root = Join-Path $Work 'mock-preview'
$fixtureRoot = $Work
[IO.Directory]::CreateDirectory("$root/out") | Out-Null
Copy-Item "$PSScriptRoot/preview_reuse.ps1" $root
Set-Content "$root/public-key.xml" $PublicKey
$baseName = 'fqapp-windows-v1.0.207.zip'
$archiveName = 'fqapp-windows-portable-v1.0.207.zip'
$feedName = "$archiveName.signed"
Copy-Item "$Work/base2.zip" "$root/out/$baseName"

function New-Asset($Id, $Name, $File) {
    @{ id=$Id; name=$Name; state='uploaded'; size=(Get-Item $File).Length
       digest="sha256:$(Get-Digest $File)"; file=$File }
}
function gh {
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    switch -Wildcard ($command) {
        'api */releases/tags/preview' {
            $mock.reads++
            if ($mock.case -eq 'withdraw during check' -and $mock.reads -eq 2) {
                $mock.release.assets = @($mock.release.assets | Where-Object name -ne $feedName)
            }
            $mock.release | ConvertTo-Json -Depth 6
        }
        'api */releases/10' { $mock.backup | ConvertTo-Json -Depth 6 }
        'api --method DELETE */releases/assets/3 --silent' {
            if ($mock.uploads.Count -ne 1 -or $mock.release.id -eq 10) { throw 'Cannot remove approval before publication' }
            $mock.claimed = $true
            if ($mock.case -eq 'withdraw at deletion') { $global:LASTEXITCODE = 1 }
            $mock.backup.assets = @($mock.backup.assets | Where-Object name -ne $feedName)
            if ($mock.case -eq 'ZIP changed after claim') { $mock.release.assets[1] = New-Asset 31 $archiveName "$fixtureRoot/release2/$archiveName" }
        }
        'api */git/ref/tags/preview' { @{object=@{sha=$env:SHA}} | ConvertTo-Json }
        'release download preview *' {
            $a = $mock.release.assets | Where-Object name -eq $args[6]
            Copy-Item $a.file (Join-Path $args[-1] $a.name)
        }
        'api */actions/artifacts*' {
            $mock.history++
            @{artifacts=@(@{name='windows-portable-packed';expired=($mock.case -eq 'expired')
                          workflow_run=@{id=42;head_branch='master'}})} | ConvertTo-Json -Depth 6
        }
        'api */actions/runs/42' {
            @{path='.github/workflows/windows-portable-sign.yml';head_branch='master'
              head_repository=@{full_name=$env:GITHUB_REPOSITORY};conclusion='success'
              event=$(if ($mock.case -eq 'untrusted run') {'pull_request'} else {'workflow_dispatch'})} | ConvertTo-Json
        }
        'run download 42 *' {
            [IO.Directory]::CreateDirectory($args[-1]) | Out-Null
            Copy-Item "$fixtureRoot/release2/$archiveName" $args[-1]
            # A historical grant must never be published.
            Copy-Item "$fixtureRoot/release2/$feedName" $args[-1]
        }
        default { throw "Unexpected GitHub call: $command" }
    }
}
function Invoke-RestMethod($Uri, $InFile, $Method, $Headers, $MaximumRedirection, $ContentType) {
    $name = Split-Path $InFile -Leaf
    if ($mock.case -eq 'zip timeout' -and $name -eq $archiveName) { throw 'ZIP upload timeout' }
    if ($mock.case -eq 'feed timeout' -and $name -eq $feedName) { throw 'Feed upload timeout' }
    if ($Method -cne 'Post' -or $Uri -cne "https://uploads.github.com/repos/ch6vip/novel-sound/releases/20/assets?name=$name") {
        throw 'Unexpected upload'
    }
    $item = New-Asset 30 $name $InFile
    if ($item.digest -cne "sha256:$(Get-Digest "$fixtureRoot/release2/$name")") { throw 'Changed bytes' }
    $mock.uploads += $name
    $mock.release.assets += $item
    if ($mock.case -eq 'release replaced') { $mock.release.id++ }
    if ($mock.case -eq 'zip replaced') { $mock.release.assets[1] = New-Asset 31 $name $InFile }
    $item
}

function Test-Refresh($Case, $Expected, [switch]$Manual) {
    $dir = (New-Item -ItemType Directory -Path "$root/$Case").FullName
    $primary = New-Asset 1 $baseName "$Work/base2.zip"
    $portable = New-Asset 2 $archiveName "$Work/release2/$archiveName"
    $approval = New-Asset 3 $feedName "$Work/release2/$feedName"
    $assets = @($primary,$portable)
    if (!$Manual) { $assets += $approval }
    $mock = @{case=$Case;reads=0;history=0;uploads=@()
              release=@{id=10;tag_name='preview';prerelease=$true;draft=$false;assets=$assets}}
    $env:WINDOWS_SHA = '2'*40
    $env:RELEASE_TAG = 'preview'
    switch ($Case) {
        'different commit' { $env:WINDOWS_SHA = '3'*40 }
        'formal' { $env:RELEASE_TAG = 'v1.0.207' }
        'wrong normal' { $primary.digest = 'sha256:' + 'a'*64 }
        'new version' { $primary.name = 'fqapp-windows-v1.0.206.zip'; $primary.digest = 'sha256:' + 'c'*64 }
        'no normal' { $mock.release.assets = @($portable,$approval) }
        'ambiguous normal' { $mock.release.assets += $primary }
        'withdrawn zip' { $mock.release.assets = @($primary) }
        'wrong feed' { $mock.release.assets[2] = New-Asset 3 $feedName "$Work/release3/$feedName" }
        'orphan feed' { $mock.release.assets = @($primary,$approval) }
        'bad signature' {
            $bytes = [IO.File]::ReadAllBytes($approval.file)
            $bytes[0] = if ($bytes[0] -eq 65) { 66 } else { 65 }
            [IO.File]::WriteAllBytes("$root/bad", $bytes)
            $mock.release.assets[2] = New-Asset 3 $feedName "$root/bad"
        }
        { $_ -in 'changed launcher','changed approved zip','bad slot' } {
            $changed = "$dir/changed.zip"
            Copy-Item $portable.file $changed
            $z = [IO.Compression.ZipFile]::Open($changed,'Update')
            try {
                if ($Case -eq 'bad slot') {
                    $stream = $z.GetEntry('versions/A/slot.signed').Open()
                    try {
                        $stream.Position = 513
                        $stream.WriteByte(0)
                    } finally { $stream.Dispose() }
                } else { $z.GetEntry('fqapp.exe').Delete() }
            } finally { $z.Dispose() }
            $mock.release.assets[1] = New-Asset 2 $archiveName $changed
        }
    }
    try {
        & "$root/preview_reuse.ps1" save '1.0.207' $dir
        $mock.backup = @{id=10;draft=$true;prerelease=$true;tag_name='fqapp-rollback-20-test';assets=$mock.release.assets}
        if ($Case -eq 'source ZIP withdrawn') {
            $mock.backup.assets = @($mock.backup.assets | Where-Object name -ne $archiveName)
        }
        if ($Case -eq 'source approval replaced') { $mock.backup.assets[2].id++ }
        if ($Case -eq 'wrong journal') { $mock.backup.tag_name = 'fqapp-rollback-21-test' }
        $mock.release.id = 20
        $mock.release.assets = @($primary)
        if (Test-Path "$dir/verified.json") {
            if ($Case -eq 'staged tamper') { Add-Content "$dir/$archiveName" '!' }
            if ($Case -eq 'new pack') { $mock.release.assets += $portable }
            & "$root/preview_reuse.ps1" restore '1.0.207' $dir
        }
        if ($Expected -notin 'both','manual','none') { throw 'Expected rejection' }
    } catch {
        if ($Expected -in 'both','manual','none' -or $_.Exception.Message -cnotmatch $Expected) { throw }
    }
    $wanted = ''
    if ($Expected -eq 'both') { $wanted = "$archiveName,$feedName" }
    if ($Expected -eq 'manual' -or $Case -in 'release replaced','zip replaced','withdraw at deletion','feed timeout','ZIP changed after claim') { $wanted = $archiveName }
    if ($Case -eq 'zip timeout' -and $mock.claimed) { throw 'ZIP failure consumed approval' }
    if ($Case -eq 'feed timeout' -and !$mock.claimed) { throw 'Feed attempted without approval' }
    if (($mock.uploads -join ',') -cne $wanted) { throw "Unexpected assets for $Case" }
    $changed = Test-Path "$dir/new-windows.sha256"
    if ($changed -ne ($Case -in 'wrong normal','new version') -or
        ($changed -and (Get-Content "$dir/new-windows.sha256") -cne (Get-Digest "$Work/base2.zip"))) {
        throw "Wrong pack request decision for $Case"
    }
    if ($mock.history -ne [int]$Manual.IsPresent) { throw "Unexpected historical lookup for $Case" }
    Write-Host "PASS preview reuse: $Case"
}

$names = 'GITHUB_REPOSITORY','WINDOWS_SHA','SHA','RELEASE_TAG','GH_TOKEN','PREVIOUS_RELEASE_ID','REPLACEMENT_ID'
$original = @{}
foreach ($name in $names) { $original[$name] = [Environment]::GetEnvironmentVariable($name) }
Push-Location $root
try {
    $env:GITHUB_REPOSITORY = 'ch6vip/novel-sound'
    $env:SHA = '9'*40 # mixed platform release, not the Windows commit
    $env:GH_TOKEN = ''
    $env:PREVIOUS_RELEASE_ID = '10'
    $env:REPLACEMENT_ID = '20'
    Test-Refresh 'source ZIP withdrawn' 'Source preview changed'
    Test-Refresh 'source approval replaced' 'Source preview changed'
    Test-Refresh 'wrong journal' 'Source preview changed'
    Test-Refresh 'ZIP changed after claim' 'New preview no longer matches'
    Test-Refresh 'approved' 'both'
    Test-Refresh 'revoked' 'manual' -Manual
    Test-Refresh 'expired' 'cannot be matched' -Manual
    Test-Refresh 'untrusted run' 'cannot be matched' -Manual
    Test-Refresh 'changed launcher' 'cannot be matched' -Manual
    Test-Refresh 'changed approved zip' 'Feed does not describe'
    Test-Refresh 'bad slot' 'Bad slot signature'
    Test-Refresh 'withdraw during check' 'changed during verification'
    Test-Refresh 'withdraw at deletion' 'Approval was withdrawn'
    Test-Refresh 'zip timeout' 'ZIP upload timeout'
    Test-Refresh 'feed timeout' 'Feed upload timeout'
    Test-Refresh 'formal' 'Invalid preview target'
    Test-Refresh 'different commit' 'Wrong slot build'
    Test-Refresh 'wrong normal' 'none'
    Test-Refresh 'new version' 'none'
    Test-Refresh 'no normal' 'none'
    Test-Refresh 'ambiguous normal' 'none'
    Test-Refresh 'withdrawn zip' 'none'
    Test-Refresh 'wrong feed' 'Wrong feed build'
    Test-Refresh 'orphan feed' 'none'
    Test-Refresh 'bad signature' 'Bad feed signature'
    Test-Refresh 'staged tamper' 'no longer matches'
    Test-Refresh 'new pack' 'no longer matches'
    Test-Refresh 'release replaced' 'no longer matches'
    Test-Refresh 'zip replaced' 'no longer matches'
    if ((Get-ChildItem out).Count -ne 1 -or (Get-Digest "out/$baseName") -ne (Get-Digest "$Work/base2.zip")) {
        throw 'Changed ordinary output'
    }
} finally {
    Pop-Location
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $original[$name]) }
}
