# No dispatches, real releases or credentials. Use release_test's signed ZIP.
param([string]$Work)
$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot 'preview_pack.ps1'
$fixture = "$Work/release2/fqapp-windows-portable-v1.0.207.zip"
$expected = Get-Digest "$Work/base2.zip"
$packed = Get-Digest $fixture
$mock = @{requests=@(); uploads=@(); restricted=$true}
$review = @{type='required_reviewers'; reviewers=@(@{type='User'})}
$primary = @{name='fqapp-windows-v1.0.207.zip'; state='uploaded'; digest="sha256:$expected"}
$page = @{id=123; tag_name='preview'; prerelease=$true; draft=$false; assets=@($primary)}
$run = @{path='.github/workflows/windows.yml'; conclusion='success'; head_branch='master'
         event='push';head_sha='2'*40;head_repository=@{full_name='ch6vip/novel-sound'}}
$staged = @{name='novel-sound-windows-portable-app'; expired=$false}

function gh {
    $global:LASTEXITCODE = 0
    switch -Wildcard ($args -join ' ') {
        'api */environments/windows-signing' { @{protection_rules=@($review)} | ConvertTo-Json -Depth 5 }
        'api */environments/windows-signing-preview' {
            @{deployment_branch_policy=@{custom_branch_policies=$mock.restricted}} | ConvertTo-Json
        }
        'api */releases/tags/preview' { $page | ConvertTo-Json -Depth 5 }
        'api */actions/runs/42' { $run | ConvertTo-Json }
        'api */actions/runs/42/artifacts*' {
            @{artifacts=@($staged,@{name='novel-sound-windows-x64-preview';expired=$false})} | ConvertTo-Json
        }
        'workflow run *' { $mock.requests += ($args -join ' ') }
        default { throw "Unexpected GitHub call: $args" }
    }
}
function Invoke-RestMethod($Uri,$InFile,$Method,$Headers,$MaximumRedirection,$ContentType) {
    $mock.uploads += $Uri
    if ($Method -cne 'Post' -or $InFile -cne $fixture) { throw 'Unexpected portable upload' }
    @{state='uploaded';name=(Split-Path $InFile -Leaf);digest="sha256:$(Get-Digest $InFile)"}
}
function Test-Refusal($Reason, $Phase='request', $Hash=$packed) {
    try { & $scriptPath $Phase -ReleaseId 123 -Zip $fixture -ZipSHA256 $Hash }
    catch {
        if ($_.Exception.Message -cnotmatch $Reason) { throw }
        Write-Host "PASS preview pack denied ($Phase): $Reason"
        return
    }
    throw "Expected refusal: $Reason"
}

$vars = @{GITHUB_REPOSITORY='ch6vip/novel-sound';GITHUB_REF='refs/heads/master';WINDOWS_RUN_ID='42'
          WINDOWS_SHA='2'*40;VERSION='1.0.207';PREVIEW_NORMAL_SHA256=$expected
          MODE='pack';RELEASE_TAG='preview';GH_TOKEN='';GITHUB_OUTPUT="$Work/preflight-output"
          SOURCES='';INVENTORY_ID='';ZIP_SHA256=''}
$previous = @{}
foreach ($name in $vars.Keys) {
    $previous[$name] = [Environment]::GetEnvironmentVariable($name)
    [Environment]::SetEnvironmentVariable($name, $vars[$name])
}
try {
    $env:GITHUB_REPOSITORY = 'fixture/fork'
    Test-Refusal 'Invalid Windows preview'
    $env:GITHUB_REPOSITORY = $vars.GITHUB_REPOSITORY
    $env:GITHUB_REF = 'refs/tags/v1.0.207'
    Test-Refusal 'Invalid Windows preview'
    $env:GITHUB_REF = $vars.GITHUB_REF
    $mock.restricted = $false
    Test-Refusal 'must restrict deployment branches' preflight
    Test-Refusal 'must restrict deployment branches' publish
    $mock.restricted = $true
    $review.type = 'wait_timer'
    Test-Refusal 'must require review'
    $review.type = 'required_reviewers'
    $run.event = 'pull_request'
    Test-Refusal 'Not the selected'
    $run.event = 'push'
    $run.head_sha = '3'*40
    Test-Refusal 'Not the selected'
    $run.head_sha = $vars.WINDOWS_SHA
    $staged.expired = $true
    Test-Refusal 'Missing Windows build'
    $staged.expired = $false
    & $scriptPath request
    $command = "workflow run windows-portable-sign.yml --repo ch6vip/novel-sound --ref master " +
               "-f mode=pack -f release_tag=preview -f version=1.0.207 -f windows_run_id=42 -f preview_normal_sha256=$expected"
    if ($mock.requests.Count -ne 1 -or $mock.requests[0] -cne $command) { throw 'Expected exactly one pack-only request' }

    # Exercise the key used by the workflow scheduler, before any step runs.
    $workflow = Get-Content "$PSScriptRoot/../../.github/workflows/windows-portable-sign.yml" -Raw
    $group = [regex]::Match($workflow, "(?m)^  group: .*?format\('([^']+)', inputs\.preview_normal_sha256\)").Groups[1].Value
    $old = 'a'*64
    $new = 'b'*64
    if (!$group -or ($group -f $old) -eq ($group -f $new)) {
        throw 'Replaying an older Windows ZIP must not share the new ZIP concurrency group'
    }
    if ($workflow -cnotmatch '(?m)^  cancel-in-progress: false\r?$') {
        throw 'Duplicate requests must not interrupt a running pack'
    }
    Write-Host 'PASS independent concurrency groups for different Windows ZIPs'

    # Replay A after B was released. Only B can request a pack, even if the
    # preview page was rebuilt with a new ID but the same ordinary ZIP.
    $env:WINDOWS_SHA = ''
    $primary.digest = "sha256:$new"
    foreach ($attempt in @($new, $old, $new)) {
        $env:PREVIEW_NORMAL_SHA256 = $attempt
        $page.id++
        Set-Content -LiteralPath $env:GITHUB_OUTPUT -Value '' -NoNewline
        & $scriptPath preflight
        $ready = (Get-Content -LiteralPath $env:GITHUB_OUTPUT) -contains 'ready=true'
        if ($ready -ne ($attempt -ceq $new)) { throw 'Stale preflight decision' }
    }
    $page.assets += @{name='fqapp-windows-portable-v1.0.207.zip'}
    Set-Content -LiteralPath $env:GITHUB_OUTPUT -Value '' -NoNewline
    & $scriptPath preflight
    if ((Get-Item $env:GITHUB_OUTPUT).Length) { throw 'Existing pack must not request a pack' }
    $page.assets = @($primary)
    $run.head_branch = 'other'
    Test-Refusal 'Not the selected' preflight
    $run.head_branch = 'master'
    $staged.expired = $true
    Test-Refusal 'Missing Windows build' preflight
    $staged.expired = $false
    $env:MODE = 'approve'
    Test-Refusal 'only pack' preflight
    $env:MODE = 'pack'
    $env:SOURCES = 'manual'
    Test-Refusal 'only pack' preflight
    $env:SOURCES = ''
    if ($mock.requests.Count -ne 1 -or $mock.uploads.Count) { throw 'Preflight must be read-only' }
    Write-Host 'PASS stale replay, refreshed page and already packed preview before signing'
    $page.id = 123
    $env:PREVIEW_NORMAL_SHA256 = $expected
    $primary.digest = "sha256:$expected"
    $env:WINDOWS_SHA = $vars.WINDOWS_SHA

    $env:MODE = 'approve'
    Test-Refusal 'signing target changed' check
    $env:MODE = 'pack'
    $primary.digest = 'sha256:' + '0'*64
    Test-Refusal 'Preview has changed' check
    $primary.digest = "sha256:$expected"
    & $scriptPath check -ReleaseId 123
    $review.reviewers = @()
    Test-Refusal 'must require review' publish
    $review.reviewers = @(@{type='User'})
    $page.id = 124
    Test-Refusal 'signing target changed' publish
    $page.id = 123
    $page.assets += @{name='fqapp-windows-portable-v1.0.207.zip.signed'}
    Test-Refusal 'already has portable assets' publish
    $page.assets[1].name = 'fqapp-windows-portable-v1.0.207.zip'
    Test-Refusal 'already has portable assets' publish
    $page.assets = @($primary)
    Test-Refusal 'does not match the signing job' publish ('0'*64)
    Test-Refusal 'does not match the signing job' publish ''
    & $scriptPath publish -ReleaseId 123 -Zip $fixture -ZipSHA256 $packed
    if ($mock.uploads.Count -ne 1 -or $mock.uploads[0] -cne 'https://uploads.github.com/repos/ch6vip/novel-sound/releases/123/assets?name=fqapp-windows-portable-v1.0.207.zip') {
        throw 'Expected exactly one ZIP upload to the selected release'
    }
    Write-Host 'PASS one preview pack request and one upload, no approval or clobber'
} finally {
    foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name,$previous[$name]) }
}
