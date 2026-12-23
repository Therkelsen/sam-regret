param(
    [string]$JournalPath = "$env:LOCALAPPDATA\samrewritten\action_journal.jsonl"
)

if (-not (Test-Path $JournalPath)) {
    Write-Host "Journal not found: $JournalPath" -ForegroundColor Red
    exit 1
}

if (-not (Get-Command samrewritten-cli -ErrorAction SilentlyContinue)) {
    Write-Host "samrewritten-cli not found in PATH. Add 'C:\Program Files\SamRewritten' to your PATH and reopen PowerShell." -ForegroundColor Red
    exit 1
}

# Build AppID -> Game Name map from samrewritten-cli
Write-Host "Loading game names from Steam..." -ForegroundColor Cyan
$AppNames = @{}
try {
    $AppsJson = samrewritten-cli --stealth list-apps 2>$null | ConvertFrom-Json
    foreach ($App in $AppsJson) {
        $id   = if ($null -ne $App.app_id) { $App.app_id } elseif ($null -ne $App.id) { $App.id } else { $App.appid }
        $name = if ($null -ne $App.name) { $App.name } else { $App.app_name }
        if ($null -ne $id -and -not [string]::IsNullOrWhiteSpace($name)) {
            $AppNames["$id"] = "$name"
        }
    }
} catch {
    Write-Host "Could not load game names; falling back to AppIDs only." -ForegroundColor DarkYellow
}

# Track the latest state of every achievement in the journal
$Latest = @{}

Get-Content $JournalPath -Encoding UTF8 |
    Where-Object { $_.Trim() -ne '' } |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.change.kind -eq 'achievement' } |
    Sort-Object at |
    ForEach-Object {
        $key = "$($_.app_id):$($_.change.id)"
        $Latest[$key] = [PSCustomObject]@{
            AppId  = "$($_.app_id)"
            Id     = $_.change.id
            Name   = $_.change.name
            Before = $_.change.before
            After  = $_.change.after
            At     = $_.at
        }
    }

# Only keep achievements currently recorded as unlocked via SAM (before=false, after=true)
$ToRelock = $Latest.Values | Where-Object { $_.Before -eq $false -and $_.After -eq $true }

if (-not $ToRelock -or $ToRelock.Count -eq 0) {
    Write-Host "No SAM-unlocked achievements left to relock according to the journal." -ForegroundColor Green
    exit 0
}

$ByApp = $ToRelock | Group-Object AppId | Sort-Object Count -Descending

Write-Host "Found $($ToRelock.Count) achievement(s) across $($ByApp.Count) game(s) in journal." -ForegroundColor Cyan

foreach ($App in $ByApp) {
    $AppId     = $App.Name
    $GameName  = if ($AppNames.ContainsKey($AppId)) { $AppNames[$AppId] } else { "Unknown Game" }
    $GameLabel = "$GameName (AppID $AppId)"
    $Items     = $App.Group | Sort-Object Name

    Write-Host "`n================================================================" -ForegroundColor Yellow
    Write-Host "$GameLabel : $($Items.Count) achievement(s)" -ForegroundColor Yellow
    Write-Host "================================================================" -ForegroundColor Yellow

    $PreviewCount = [Math]::Min(10, $Items.Count)
    for ($i = 0; $i -lt $PreviewCount; $i++) {
        Write-Host "  - $($Items[$i].Id) ($($Items[$i].Name))"
    }
    if ($Items.Count -gt $PreviewCount) {
        Write-Host "  ... and $($Items.Count - $PreviewCount) more." -ForegroundColor DarkGray
    }

    $Choice = Read-Host "`nRelock all $($Items.Count) SAM-unlocked achievements for $($GameLabel)? [y/N/q]"
    if ($Choice -match '^(q|quit)$') {
        Write-Host "Stopped by user." -ForegroundColor Cyan
        break
    }
    elseif ($Choice -match '^(y|yes)$') {
        $Ids = @($Items | ForEach-Object { $_.Id })
        Write-Host "Locking $($Ids.Count) achievements for $GameLabel..." -ForegroundColor Green
        for ($i = 0; $i -lt $Ids.Count; $i += 50) {
            $EndIndex = [Math]::Min($i + 49, $Ids.Count - 1)
            $Batch = @($Ids[$i..$EndIndex])
            samrewritten-cli --stealth lock $AppId @Batch
        }
    }
    else {
        Write-Host "Skipped $GameLabel." -ForegroundColor DarkGray
    }
}

Write-Host "`nDone!" -ForegroundColor Cyan
