# The release job may request an automatic master preview pack, never
# approve. Manual signing and upgrade approval still require review.
param(
    [Parameter(Mandatory)][ValidateSet('request','preflight','check','publish')][string]$Phase,
    [long]$ReleaseId,
    [string]$Zip,
    [string]$ZipSHA256
)
$ErrorActionPreference = 'Stop'
$repo = 'ch6vip/novel-sound'
$runId = $env:WINDOWS_RUN_ID
$version = $env:VERSION
$hash = $env:PREVIEW_NORMAL_SHA256
if ($env:GITHUB_REPOSITORY -cne $repo -or $env:GITHUB_REF -cne 'refs/heads/master' -or
    $runId -notmatch '\A[1-9][0-9]*\z' -or $hash -cnotmatch '\A[0-9a-f]{64}\z' -or
    ($Phase -ne 'preflight' -and $env:WINDOWS_SHA -cnotmatch '\A[0-9a-f]{40}\z') -or
    $version -cnotmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z') {
    throw 'Invalid Windows preview request'
}

if ($Phase -eq 'preflight' -and ($env:MODE -cne 'pack' -or $env:RELEASE_TAG -cne 'preview' -or
    $env:SOURCES -or $env:INVENTORY_ID -or $env:ZIP_SHA256)) {
    throw 'An automatic request can only pack a preview'
}

function Get-Metadata($Endpoint) {
    $json = gh api "repos/$repo/$Endpoint"
    if ($LASTEXITCODE) { throw 'Cannot check preview pack prerequisites' }
    $json | ConvertFrom-Json
}

$environment = Get-Metadata 'environments/windows-signing'
if (!($environment.protection_rules | Where-Object {
    $_.type -ceq 'required_reviewers' -and $_.reviewers.Count -gt 0
})) { throw 'The windows-signing environment must require review' }

# GitHub enforces the environment's branch list. Independently require the
# official master ref above and refuse an absent or unrestricted environment.
$preview = Get-Metadata 'environments/windows-signing-preview'
if ($preview.deployment_branch_policy.custom_branch_policies -ne $true) {
    throw 'The windows-signing-preview environment must restrict deployment branches'
}

# Pin the release ID before signing and never clobber a concurrent manual pack.
$current = Get-Metadata 'releases/tags/preview'
$normal = @($current.assets | Where-Object { $_.name -ceq "fqapp-windows-v$version.zip" })
$portable = "fqapp-windows-portable-v$version.zip"
if ($current.draft -or !$current.prerelease -or $current.tag_name -cne 'preview' -or
    $normal.Count -ne 1 -or $normal[0].state -cne 'uploaded' -or $normal[0].digest -cne "sha256:$hash" -or
    ($current.assets | Where-Object { $_.name -like 'fqapp-windows-portable-*' })) {
    if ($Phase -eq 'preflight') {
        Write-Host 'Skipping preview pack: preview has changed or already has portable assets.'
        return
    }
    throw 'Preview has changed or already has portable assets'
}

if ($Phase -in 'request','preflight') {
    $run = Get-Metadata "actions/runs/$runId"
    if ($run.path -cne '.github/workflows/windows.yml' -or $run.conclusion -cne 'success' -or
        $run.event -cne 'push' -or $run.head_repository.full_name -cne $repo -or
        $run.head_branch -cne 'master' -or $run.head_sha -cnotmatch '\A[0-9a-f]{40}\z' -or
        ($Phase -eq 'request' -and $run.head_sha -cne $env:WINDOWS_SHA)) {
        throw 'Not the selected master Windows build'
    }
    $list = Get-Metadata "actions/runs/$runId/artifacts?per_page=100"
    foreach ($name in 'novel-sound-windows-x64-preview','novel-sound-windows-portable-app') {
        if (@($list.artifacts | Where-Object { $_.name -ceq $name -and !$_.expired }).Count -ne 1) {
            throw "Missing Windows build artifact: $name"
        }
    }
    if ($Phase -eq 'preflight') {
        'ready=true' >> $env:GITHUB_OUTPUT
        return
    }
    $fields = @('mode=pack','release_tag=preview',"version=$version",
                "windows_run_id=$runId","preview_normal_sha256=$hash")
    $options = foreach ($field in $fields) { '-f'; $field }
    gh workflow run windows-portable-sign.yml --repo $repo --ref master @options
    if ($LASTEXITCODE) { throw 'Cannot request preview pack' }
    Write-Host "Requested automatic preview pack for Windows run $runId ($env:WINDOWS_SHA)."
    return
}

if ($env:MODE -cne 'pack' -or $env:RELEASE_TAG -cne 'preview' -or
    $ReleaseId -le 0 -or $current.id -ne $ReleaseId) { throw 'Preview signing target changed' }
if ($Phase -eq 'check') { return }

if ([IO.Path]::GetFileName($Zip) -cne $portable) { throw 'Wrong portable ZIP' }
$digest = (Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash.ToLowerInvariant()
if ($digest -cne $ZipSHA256) { throw 'ZIP does not match the signing job' }
$uri = "https://uploads.github.com/repos/$repo/releases/$ReleaseId/assets?name=$portable"
$uploaded = Invoke-RestMethod -Method Post -Uri $uri -MaximumRedirection 0 -InFile $Zip `
    -ContentType 'application/octet-stream' -Headers @{ Authorization = "Bearer $env:GH_TOKEN" }
if ($uploaded.state -cne 'uploaded' -or $uploaded.name -cne $portable -or $uploaded.digest -cne "sha256:$digest") {
    throw 'Portable upload mismatch'
}
