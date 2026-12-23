param(
    [Parameter(Mandatory = $true, Position = 0)]
    [int]$AppId,

    [int]$SessionGapMinutes = 5, # Split into a new session if gap between unlocks > 5 min
    [int]$MinBurstCount     = 3, # Only flag sessions with 3 or more achievements
    [switch]$ScanOnly,           # Only generate the report; don't prompt to relock
    [switch]$RefreshCache        # Force re-exporting JSON even if cached
)

# Verify samrewritten-cli is available in PATH
if (-not (Get-Command samrewritten-cli -ErrorAction SilentlyContinue)) {
    Write-Host "samrewritten-cli not found in PATH. Add 'C:\Program Files\SamRewritten' to your PATH and reopen PowerShell." -ForegroundColor Red
    exit 1
}

# Repo-relative folders
$CacheDir   = Join-Path $PSScriptRoot "cache"
$ReportsDir = Join-Path $PSScriptRoot "reports"
foreach ($Dir in @($CacheDir, $ReportsDir)) {
    if (-not (Test-Path $Dir)) {
        New-Item -ItemType Directory -Path $Dir | Out-Null
    }
}

$JsonPath   = Join-Path $CacheDir "achievements_$AppId.json"
$ReportPath = Join-Path $ReportsDir "flagged_$AppId.txt"

# Export achievements if not cached (or when -RefreshCache is set)
if ($RefreshCache -or -not (Test-Path $JsonPath)) {
    Write-Host "Exporting achievements for AppID $AppId..." -ForegroundColor Cyan
    samrewritten-cli --stealth list-achievements $AppId > $JsonPath
    if (-not (Test-Path $JsonPath) -or (Get-Item $JsonPath).Length -eq 0) {
        Write-Host "Failed to export achievements for AppID $AppId." -ForegroundColor Red
        exit 1
    }
}

# Load & filter unlocked achievements
$Data = Get-Content $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
$Unlocked = $Data |
    Where-Object { $_.is_achieved -eq $true -and $_.unlock_time.secs_since_epoch -gt 0 } |
    ForEach-Object {
        $unix = [long]$_.unlock_time.secs_since_epoch
        $dt   = [DateTimeOffset]::FromUnixTimeSeconds($unix).LocalDateTime
        [PSCustomObject]@{
            Id         = $_.id
            Name       = $_.name
            UnlockTime = $dt
            Date       = $dt.ToString("yyyy-MM-dd")
            Unix       = $unix
        }
    } | Sort-Object UnlockTime

# Group by day and split into sessions based on $SessionGapMinutes
$FlaggedSessions = @()
$Lines = @()
$Lines += "Flagged Achievement Sessions for AppID $AppId"
$Lines += "Criteria: >= $MinBurstCount achievements within a $SessionGapMinutes-min gap window"
$Lines += "================================================================"

$ByDay = $Unlocked | Group-Object Date
foreach ($Day in $ByDay) {
    $SortedDay = $Day.Group | Sort-Object UnlockTime
    $Sessions = @()
    $CurrentSession = @($SortedDay[0])

    for ($i = 1; $i -lt $SortedDay.Count; $i++) {
        $Gap = ($SortedDay[$i].Unix - $SortedDay[$i - 1].Unix) / 60.0
        if ($Gap -gt $SessionGapMinutes) {
            $Sessions += ,$CurrentSession
            $CurrentSession = @($SortedDay[$i])
        } else {
            $CurrentSession += $SortedDay[$i]
        }
    }
    $Sessions += ,$CurrentSession

    $SessionNum = 0
    foreach ($Sess in $Sessions) {
        $SessionNum++
        if ($Sess.Count -ge $MinBurstCount) {
            $Start = $Sess[0].UnlockTime.ToString("HH:mm:ss")
            $End   = $Sess[-1].UnlockTime.ToString("HH:mm:ss")
            $Ids   = @($Sess | ForEach-Object { $_.Id })

            $Obj = [PSCustomObject]@{
                Header = "[$($Day.Name)] Session $SessionNum : $Start -> $End ($($Sess.Count) achievements)"
                Items  = @($Sess | ForEach-Object { "[$($_.UnlockTime.ToString('HH:mm:ss'))] $($_.Id) ($($_.Name))" })
                Ids    = $Ids
            }
            $FlaggedSessions += $Obj

            $Lines += ""
            $Lines += $Obj.Header
            foreach ($Item in $Obj.Items) {
                $Lines += "  - $Item"
            }
            $Lines += "  Lock command:"
            $Lines += "  samrewritten-cli --stealth lock $AppId $($Ids -join ' ')"
        }
    }
}

if ($FlaggedSessions.Count -eq 0) {
    $Lines += "`nNo suspicious burst sessions found."
}

$Lines | Set-Content -Path $ReportPath -Encoding UTF8
Write-Host "Done! Found $($FlaggedSessions.Count) flagged session(s). Saved to: $ReportPath" -ForegroundColor Green

if ($ScanOnly -or $FlaggedSessions.Count -eq 0) {
    exit 0
}

# Interactive relock review (batched in chunks of 50 to avoid CLI length limits)
foreach ($Sess in $FlaggedSessions) {
    Write-Host "`n================================================================" -ForegroundColor Yellow
    Write-Host $Sess.Header -ForegroundColor Yellow
    Write-Host "================================================================" -ForegroundColor Yellow

    $PreviewCount = [Math]::Min(15, $Sess.Items.Count)
    for ($i = 0; $i -lt $PreviewCount; $i++) {
        Write-Host "  - $($Sess.Items[$i])"
    }
    if ($Sess.Items.Count -gt $PreviewCount) {
        Write-Host "  ... and $($Sess.Items.Count - $PreviewCount) more." -ForegroundColor DarkGray
    }

    $Choice = Read-Host "`nRelock these $($Sess.Ids.Count) achievements for AppID $($AppId)? [y/N/q]"
    if ($Choice -match '^(q|quit)$') {
        Write-Host "Stopped by user." -ForegroundColor Cyan
        break
    }
    elseif ($Choice -match '^(y|yes)$') {
        Write-Host "Locking $($Sess.Ids.Count) achievements..." -ForegroundColor Green
        for ($i = 0; $i -lt $Sess.Ids.Count; $i += 50) {
            $EndIndex = [Math]::Min($i + 49, $Sess.Ids.Count - 1)
            $Batch = @($Sess.Ids[$i..$EndIndex])
            samrewritten-cli --stealth lock $AppId @Batch
        }
    }
    else {
        Write-Host "Skipped." -ForegroundColor DarkGray
    }
}

Write-Host "`nDone!" -ForegroundColor Cyan
