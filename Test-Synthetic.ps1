$ErrorActionPreference = 'Stop'
$helper = Join-Path $PSScriptRoot 'Move-Dsh.ps1'
. $helper
$fixture = Join-Path (Get-Location).Path ('dsh-migration-fixture-' + [guid]::NewGuid().ToString('N'))
$src = Join-Path $fixture 'source-home'
$projectOne = Join-Path $fixture 'sources\demo-A'
$projectTwo = Join-Path $fixture 'sources\demo-B'
$missing = Join-Path $fixture 'sources\demo-C'
$packageDir = Join-Path $fixture 'bundle'
$restore = Join-Path $fixture 'restored-home'
$WorkspaceBase = Join-Path $fixture 'restored-projects'
foreach ($p in @('profiles\desktop','storages','sessions','electron-user-data','node_modules\real','chats\.sessions\test')) { [void][IO.Directory]::CreateDirectory((Join-Path $src $p)) }
foreach ($p in @($projectOne,$projectTwo)) { [void][IO.Directory]::CreateDirectory($p) }
[IO.File]::WriteAllText((Join-Path $src 'profiles\desktop\package.json'),'{}')
[IO.File]::WriteAllText((Join-Path $src '.credentials.yaml'),'fixture-only: synthetic-value')
[IO.File]::WriteAllText((Join-Path $src 'sessions\history.txt'),'sample history')
[IO.File]::WriteAllText((Join-Path $src 'electron-user-data\private-fixture.txt'),'fixture')
[IO.File]::WriteAllText((Join-Path $src 'node_modules\real\ready.txt'),'module')
[IO.File]::WriteAllText((Join-Path $projectOne 'app.txt'),'first project')
[IO.File]::WriteAllText((Join-Path $projectTwo 'app.txt'),'second project')
[void](New-Item -ItemType Junction -Path (Join-Path $src 'node_modules\alias') -Target (Join-Path $src 'node_modules\real'))
Write-Json (Join-Path $src 'storages\workspace.json') @{ tables=@{workspaces=@{ A=@{path=$projectOne};B=@{path=$projectTwo};C=@{path=$missing};D=@{path=(Join-Path $src 'chats\.sessions\test')} }}}
Write-Output ('Fixture: ' + $fixture)
New-Backup $packageDir $src
$manifest = Open-Package $packageDir
if (@($manifest.Roots).Count -ne 3 -or @($manifest.Missing).Count -ne 1 -or @($manifest.Links).Count -ne 1) { throw 'Fixture manifest did not preserve expected roots and links.' }
if (Test-Path -LiteralPath (Join-Path $packageDir 'home\electron-user-data')) { throw 'Desktop cache was retained.' }
Restore-Backup $packageDir $manifest $restore
Assert-ApiFile $src $restore
if (!(Test-Path -LiteralPath (Join-Path $restore 'node_modules\alias\ready.txt'))) {throw 'Junction not reconstructed.'}
if (@(Get-ChildItem -LiteralPath $WorkspaceBase -Directory).Count -ne 2) {throw 'Missing restored projects.'}
if (!(Test-Path -LiteralPath (Join-Path $restore 'sessions\history.txt'))) {throw 'Session missing.'}
try { Restore-Backup $packageDir $manifest $restore; throw 'Overwrite guard did not fire.' } catch { if ($_.Exception.Message -notmatch 'Restore would overwrite') {throw} }
$originalProfile = $env:USERPROFILE
$env:USERPROFILE = $fixture
$WorkspaceBase = ''
try {
    Restore-Backup $packageDir $manifest (Join-Path $fixture 'restored-home-defaults')
    $fallbackProjects = @(Get-ChildItem -LiteralPath $fixture -Directory -Filter 'DSH-Projects-*')
    if ($fallbackProjects.Count -ne 1 -or @(Get-ChildItem -LiteralPath $fallbackProjects[0].FullName -Directory).Count -ne 2) { throw 'Fallback did not preserve both projects.' }
    if ([IO.File]::ReadAllText((Join-Path $projectOne 'app.txt')) -ne 'first project') { throw 'Existing project contents changed.' }
} finally { $env:USERPROFILE = $originalProfile }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $packageDir 'Move-Dsh.ps1') -Mode Verify
if ($LASTEXITCODE -ne 0) { throw 'Packaged Verify entry point failed.' }
[IO.File]::AppendAllText((Join-Path $packageDir 'home\.credentials.yaml'), 'corrupted fixture file')
try { $null = Open-Package $packageDir; throw 'Credential integrity check did not fire.' } catch { if ($_.Exception.Message -notmatch 'integrity check') { throw } }
# Capture progress records so the assertions also work without an interactive terminal.
& {
    $records = [Collections.Generic.List[object]]::new()
    function Write-Progress([string]$Activity, [string]$Status, [int]$PercentComplete, [switch]$Completed) {
        $records.Add([pscustomobject]@{ Activity=$Activity; Percent=$PercentComplete; Completed=[bool]$Completed })
    }
    foreach ($operation in @('DSH backup', 'DSH restore')) {
        $records.Clear()
        $transfer = @{
            Activity=$operation; Visible=$true; TotalBytes=400; WrittenBytes=100
            TotalFiles=4; WrittenFiles=1; Timer=[Diagnostics.Stopwatch]::StartNew()
        }
        Show-TransferProgress $transfer 'Writing' -Force
        $transfer.WrittenBytes = $transfer.TotalBytes
        $transfer.WrittenFiles = $transfer.TotalFiles
        Show-TransferProgress $transfer 'Finalizing' -Force
        Show-TransferProgress $transfer 'Complete' -Complete
        Stop-TransferProgress $transfer
        if ($records.Count -ne 4 -or $records[0].Percent -ne 25 -or $records[1].Percent -ne 99 -or
            $records[2].Percent -ne 100 -or !$records[3].Completed -or $records[3].Activity -ne $operation) {
            throw "Incorrect progress records for $operation."
        }
    }
}
# Exercise selection when an unchecked workspace is inside a checked workspace or DSH Home.
$nestedProject = Join-Path $projectOne 'nested'
[void][IO.Directory]::CreateDirectory($nestedProject)
[IO.File]::WriteAllText((Join-Path $nestedProject 'nested.txt'), 'unselected nested project')
$indexPath = Join-Path $src 'storages\workspace.json'
$index = Read-Json $indexPath
$index.tables.workspaces | Add-Member -NotePropertyName E -NotePropertyValue @{path=$nestedProject}
Write-Json $indexPath $index
$log = @{Path=(Join-Path $fixture 'operation.log'); Available=$true}
$selectedPackage = Join-Path $fixture 'selected-bundle'
New-Backup $selectedPackage $src $null @{Paths=@($projectOne)} $log
$selectedManifest = Open-Package $selectedPackage
$copiedIndex = Read-Json (Join-Path $selectedPackage 'home\storages\workspace.json')
if (@($selectedManifest.Roots).Count -ne 2 -or ($copiedIndex.tables.workspaces.PSObject.Properties.Name -join ',') -ne 'A') {
    throw 'The filtered backup did not preserve exactly the selected workspace.'
}
if (!(Test-Path -LiteralPath (Join-Path $selectedPackage 'workspace-1\app.txt')) -or
    (Test-Path -LiteralPath (Join-Path $selectedPackage 'workspace-1\nested')) -or
    (Test-Path -LiteralPath (Join-Path $selectedPackage 'home\chats\.sessions\test'))) {
    throw 'The filtered backup did not respect nested workspace boundaries.'
}
$WorkspaceBase = Join-Path $fixture 'selected-projects'
Restore-Backup $selectedPackage $selectedManifest (Join-Path $fixture 'selected-home') $log
$logText = [IO.File]::ReadAllText($log.Path)
if ($logText -notmatch 'selected=1' -or $logText -notmatch 'junctions attempted=1 unresolved=0' -or
    $logText.Contains($fixture) -or $logText -match 'app\.txt|synthetic-value|sample history') {
    throw 'The operation log did not preserve diagnostics without fixture details.'
}
Write-Output 'Fixture PASS'