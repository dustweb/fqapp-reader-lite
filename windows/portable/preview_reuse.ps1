# Called only around release.yml's rolling preview recreation. The current
# release is the sole source of assets. Never fetch a feed from run history.
param(
    [Parameter(Mandatory)][ValidateSet('save','restore')][string]$Phase,
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Work
)
$ErrorActionPreference = 'Stop'
$repo = 'ch6vip/novel-sound'
if ($env:GITHUB_REPOSITORY -cne $repo -or $env:RELEASE_TAG -cne 'preview' -or
    $Version -cnotmatch '\A(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}\z' -or
    $env:WINDOWS_SHA -cnotmatch '\A[a-f0-9]{40}\z') { throw 'Invalid preview target' }

$normal = "fqapp-windows-v$Version.zip"
$zip = "fqapp-windows-portable-v$Version.zip"
$feed = "$zip.signed"
$plan = Join-Path $Work 'verified.json'
function Get-Digest($Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
$normalHash = Get-Digest "out/$normal"
$build = "preview $env:WINDOWS_SHA $Version $normalHash"

function Get-Metadata($Endpoint) {
    $json = gh api "repos/$repo/$Endpoint"
    if ($LASTEXITCODE) { throw 'Could not read GitHub metadata' }
    $json | ConvertFrom-Json
}

function Get-Asset($Release, $Name, $Limit) {
    $found = @($Release.assets | Where-Object { $_.name -ieq $Name })
    if (!$found.Count) { return }
    $a = $found[0]
    if ($found.Count -ne 1 -or $a.name -cne $Name -or $a.state -cne 'uploaded' -or
        $a.id -notmatch '^[1-9][0-9]*$' -or $a.size -le 0 -or $a.size -gt $Limit -or
        $a.digest -cnotmatch '\Asha256:[0-9a-f]{64}\z') { throw "Invalid asset: $Name" }
    $a
}

function Get-Preview {
    $release = Get-Metadata 'releases/tags/preview'
    if ($release.draft -or !$release.prerelease -or $release.tag_name -cne 'preview' -or
        $release.id -notmatch '^[1-9][0-9]*$') { throw 'Invalid preview release' }
    $release
}

function Save-Asset($Asset) {
    gh release download preview --repo $repo --pattern $Asset.name --dir $Work
    if ($LASTEXITCODE) { throw 'Preview asset download failed' }
    $path = Join-Path $Work $Asset.name
    if ((Get-Item -LiteralPath $path).Length -ne $Asset.size -or
        "sha256:$(Get-Digest $path)" -cne $Asset.digest) { throw 'Preview asset changed' }
}

# Same byte envelope and domain separators as Package.Signed. Do not extract
# or execute the archive. The whole ZIP (including the launcher outside A)
# must ALSO match the signed feed or the protected pack job's artifact.
function Read-Signed([byte[]]$Bytes, $Kind) {
    if ($Bytes.Length -le 513 -or $Bytes[512] -ne 10) { throw 'Bad signature envelope' }
    $signature = [Convert]::FromBase64String([Text.Encoding]::ASCII.GetString($Bytes, 0, 512))
    $rsa = [Security.Cryptography.RSA]::Create()
    try {
        $rsa.FromXmlString((Get-Content "$PSScriptRoot/public-key.xml" -Raw).Trim())
        if ($rsa.KeySize -ne 3072 -or !$rsa.VerifyData($Bytes, 513, $Bytes.Length-513,
                $signature, [Security.Cryptography.HashAlgorithmName]::SHA256,
                [Security.Cryptography.RSASignaturePadding]::Pkcs1)) { throw "Bad $Kind signature" }
    } finally { $rsa.Dispose() }
    $lines = [Text.UTF8Encoding]::new($false,$true).GetString($Bytes,513,$Bytes.Length-513).Split([char]10)
    if ($lines.Count -lt 3 -or $lines[0] -cne "fqapp-$Kind-v1 windows-x64 $repo" -or
        $lines[1] -cne $build) { throw "Wrong $Kind build" }
    $lines
}

function Get-Inventory {
    $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $Work $zip))
    try {
        $entries = @($archive.Entries | Where-Object { $_.FullName -ieq 'versions/A/slot.signed' })
        if ($entries.Count -ne 1 -or $entries[0].FullName -cne 'versions/A/slot.signed' -or
            $entries[0].Length -gt 4MB) { throw 'Invalid inventory' }
        $stream = $entries[0].Open()
        try {
            $bytes = [byte[]]::new($entries[0].Length)
            $stream.ReadExactly($bytes)
            if ($stream.ReadByte() -ne -1) { throw 'Oversized inventory' }
        } finally { $stream.Dispose() }
        Read-Signed $bytes 'slot' | Out-Null
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    } finally { $archive.Dispose() }
}

function Confirm-Pack($Digest) {
    $list = Get-Metadata 'actions/artifacts?name=windows-portable-packed&per_page=10'
    foreach ($item in $list.artifacts) {
        if ($item.expired -or $item.name -cne 'windows-portable-packed' -or
            $item.workflow_run.head_branch -cne 'master') { continue }
        $id = $item.workflow_run.id
        if ($id -notmatch '^[1-9][0-9]*$') { continue }
        $run = Get-Metadata "actions/runs/$id"
        if ($run.path -cne '.github/workflows/windows-portable-sign.yml' -or
            $run.head_repository.full_name -cne $repo -or $run.head_branch -cne 'master' -or
            $run.event -cne 'workflow_dispatch' -or $run.conclusion -cne 'success') { continue }
        # Only compare with the most recent successful master pack. Never
        # stage its contents, even if the current release has no portable ZIP.
        $dir = Join-Path $Work 'reference'
        gh run download $id --repo $repo --name windows-portable-packed --dir $dir
        if (!$LASTEXITCODE -and "sha256:$(Get-Digest (Join-Path $dir $zip))" -ceq $Digest) { return }
        break
    }
    throw 'Manual ZIP cannot be matched to a protected pack'
}

function Save-Preview {
    $old = Get-Preview
    if ($env:PREVIOUS_RELEASE_ID -and $old.id -ne $env:PREVIOUS_RELEASE_ID) { throw 'Preview changed' }
    # A missing optional ZIP (including a withdrawal or failed verification)
    # is never itself a reason to request another signature.
    $prior = @($old.assets | Where-Object { $_.name -cmatch '^fqapp-windows-v[0-9]+\.[0-9]+\.[0-9]+\.zip$' })
    if ($prior.Count -ne 1) { return }
    $previous = Get-Asset $old $prior[0].name 512MB
    if ($previous.digest -cne "sha256:$normalHash") {
        Set-Content -LiteralPath (Join-Path $Work 'new-windows.sha256') -Value $normalHash
        return
    }
    $asset = Get-Asset $old $zip 512MB
    if (!$asset -or $previous.name -cne $normal) { return }
    Save-Asset $asset
    $inventory = Get-Inventory
    $permit = Get-Asset $old $feed 64KB
    if ($permit) {
        Save-Asset $permit
        $lines = Read-Signed ([IO.File]::ReadAllBytes((Join-Path $Work $feed))) 'feed'
        if ($lines.Count -lt 7 -or $lines[2] -cne $inventory -or $lines[3] -cne $zip -or
            "sha256:$($lines[4])" -cne $asset.digest -or $lines[5] -cne [string]$asset.size) {
            throw 'Feed does not describe this ZIP'
        }
        $seen = @{}
        foreach ($source in $lines[6..($lines.Count-1)]) {
            if ($source -cnotmatch '\A[0-9a-f]{64}\z' -or $source -ceq $inventory -or $seen[$source]) {
                throw 'Invalid upgrade sources'
            }
            $seen[$source] = $true
        }
    } else { Confirm-Pack $asset.digest }

    $current = Get-Preview
    if ($current.id -ne $old.id -or (Get-Asset $current $zip 512MB).id -ne $asset.id -or
        (Get-Asset $current $normal 512MB).digest -cne "sha256:$normalHash" -or
        (Get-Asset $current $feed 64KB).id -ne $permit.id) { throw 'Preview changed during verification' }
    # Saving must be read-only: the old release may be restored on failure.
    @{ old = $old.id; zipId = $asset.id; zip = $asset.digest; feed = $permit.digest; permit = $permit.id } |
        ConvertTo-Json | Set-Content -LiteralPath $plan
}

function Confirm-Source($Saved, $Id) {
    # A local copy cannot authorize restoring a ZIP or approval that has
    # since been withdrawn, replaced or moved to a different rollback.
    $old = Get-Metadata "releases/$($Saved.old)"
    $sourceZip = Get-Asset $old $zip 512MB
    $permit = Get-Asset $old $feed 64KB
    if ($old.id -ne $Saved.old -or !$old.draft -or !$old.prerelease -or
        $old.tag_name -cnotlike "fqapp-rollback-$Id-*" -or
        (Get-Asset $old $normal 512MB).digest -cne "sha256:$normalHash" -or
        $sourceZip.id -ne $Saved.zipId -or $sourceZip.digest -cne $Saved.zip -or
        $permit.id -ne $Saved.permit -or $permit.digest -cne $Saved.feed) {
        throw 'Source preview changed during transfer'
    }
}

function Confirm-Target($Saved, $Id, $UploadedZip) {
    $current = Get-Preview
    $portable = Get-Asset $current $zip 512MB
    if ($current.id -ne $Id -or (Get-Metadata 'git/ref/tags/preview').object.sha -cne $env:SHA -or
        (Get-Asset $current $normal 512MB).digest -cne "sha256:$normalHash" -or
        (!$UploadedZip -and $portable) -or
        ($UploadedZip -and ($portable.digest -cne $Saved.zip -or $portable.id -ne $UploadedZip.id)) -or
        (Get-Asset $current $feed 64KB)) {
        throw 'New preview no longer matches'
    }
}

function Restore-Preview {
    $saved = Get-Content -LiteralPath $plan -Raw | ConvertFrom-Json
    $id = (Get-Preview).id
    if ($id -eq $saved.old -or $saved.old -ne $env:PREVIOUS_RELEASE_ID -or $id -ne $env:REPLACEMENT_ID) {
        throw 'Unexpected source or replacement ID'
    }
    $uploaded = $null
    foreach ($name in $zip,$feed) {
        $isZip = $name -ceq $zip
        $digest = if ($isZip) { $saved.zip } else { $saved.feed }
        if (!$digest) { return }
        $path = Join-Path $Work $name
        if ("sha256:$(Get-Digest $path)" -cne $digest) { throw 'New preview no longer matches' }
        Confirm-Source $saved $id
        Confirm-Target $saved $id $uploaded
        if (!$isZip) {
            # Claim approval only after the new ZIP and target have been verified.
            # A concurrent withdrawal or ambiguous response must stop reuse.
            if (!$saved.permit) { throw 'Missing approval ID' }
            gh api --method DELETE "repos/$repo/releases/assets/$($saved.permit)" --silent
            if ($LASTEXITCODE) { throw 'Approval was withdrawn or could not be transferred' }
            Confirm-Target $saved $id $uploaded
        }
        # Pin the release ID, never overwrite a concurrent pack/approval.
        $uri = "https://uploads.github.com/repos/$repo/releases/$id/assets?name=$name"
        $uploaded = Invoke-RestMethod -Method Post -Uri $uri -MaximumRedirection 0 -InFile $path `
            -ContentType 'application/octet-stream' -Headers @{ Authorization = "Bearer $env:GH_TOKEN" }
        if ($uploaded.id -notmatch '^[1-9][0-9]*$' -or $uploaded.state -cne 'uploaded' -or $uploaded.name -cne $name -or
            $uploaded.digest -cne $digest) { throw 'Upload mismatch' }
        Write-Host "Reused $name"
    }
}

if ($Phase -eq 'save') { Save-Preview } else { Restore-Preview }
