param(
    [int]$SessionGapMinutes = 5, # Split into a new session if gap between unlocks > 5 min
    [int]$MinBurstCount     = 3, # Only flag sessions with 3 or more achievements
    [switch]$ScanOnly,           # Only generate the report; don't prompt to relock
    [switch]$RefreshCache        # Force re-exporting JSON even if cached
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8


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

$ReportPath = Join-Path $ReportsDir "flagged_library.txt"

# 1. Load all owned apps from Steam
Write-Host "Loading owned apps from Steam..." -ForegroundColor Cyan
$AppsRaw = samrewritten-cli --stealth list-apps 2>$null | ConvertFrom-Json
if (-not $AppsRaw -or $AppsRaw.Count -eq 0) {
    Write-Host "No apps returned by list-apps. Make sure Steam is running and signed in." -ForegroundColor Red
    exit 1
}

$Apps = $AppsRaw | ForEach-Object {
    $id   = if ($null -ne $_.app_id) { $_.app_id } elseif ($null -ne $_.id) { $_.id } else { $_.appid }
    $name = if ($null -ne $_.name) { $_.name } else { $_.app_name }
    if ($null -ne $id) {
        [PSCustomObject]@{
            AppId = "$id"
            Name  = if ([string]::IsNullOrWhiteSpace($name)) { "Unknown Game" } else { "$name" }
        }
    }
} | Sort-Object Name

Write-Host "Found $($Apps.Count) apps. Scanning for suspicious unlock bursts..." -ForegroundColor Cyan

$FlaggedSessions = [System.Collections.Generic.List[object]]::new()
$Lines = [System.Collections.Generic.List[string]]::new()
$Lines.Add("Library-Wide Flagged Achievement Sessions")
$Lines.Add("Criteria: >= $MinBurstCount achievements within a $SessionGapMinutes-min gap window")
$Lines.Add("Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$Lines.Add("================================================================")

$Index = 0
foreach ($App in $Apps) {
    $Index++
    $AppId    = $App.AppId
    $GameName = $App.Name
    $JsonPath = Join-Path $CacheDir "achievements_$AppId.json"

    Write-Progress -Activity "Scanning Steam Library" -Status "[$Index/$($Apps.Count)] $GameName ($AppId)" -PercentComplete (($Index / $Apps.Count) * 100)

    if ($RefreshCache -or -not (Test-Path $JsonPath)) {
        samrewritten-cli --stealth list-achievements $AppId > $JsonPath 2>$null
    }

    if (-not (Test-Path $JsonPath) -or (Get-Item $JsonPath).Length -eq 0) {
        continue
    }

    try {
        $Data = Get-Content $JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        continue
    }

    if (-not $Data) { continue }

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

    if (-not $Unlocked -or $Unlocked.Count -lt $MinBurstCount) {
        continue
    }

    $ByDay = $Unlocked | Group-Object Date
    foreach ($Day in $ByDay) {
        $SortedDay = $Day.Group | Sort-Object UnlockTime
        $Sessions = [System.Collections.Generic.List[object]]::new()
        $CurrentSession = [System.Collections.Generic.List[object]]::new()
        $CurrentSession.Add($SortedDay[0])

        for ($i = 1; $i -lt $SortedDay.Count; $i++) {
            $Gap = ($SortedDay[$i].Unix - $SortedDay[$i - 1].Unix) / 60.0
            if ($Gap -gt $SessionGapMinutes) {
                $Sessions.Add($CurrentSession)
                $CurrentSession = [System.Collections.Generic.List[object]]::new()
            }
            $CurrentSession.Add($SortedDay[$i])
        }
        $Sessions.Add($CurrentSession)

        $SessionNum = 0
        foreach ($Sess in $Sessions) {
            $SessionNum++
            if ($Sess.Count -ge $MinBurstCount) {
                $Start = $Sess[0].UnlockTime.ToString("HH:mm:ss")
                $End   = $Sess[$Sess.Count - 1].UnlockTime.ToString("HH:mm:ss")
                $Ids   = @($Sess | ForEach-Object { $_.Id })

                $Obj = [PSCustomObject]@{
                    AppId   = $AppId
                    Game    = $GameName
                    Header  = "$GameName (AppID $AppId) | [$($Day.Name)] Session $SessionNum : $Start -> $End ($($Sess.Count) achievements)"
                    Items   = @($Sess | ForEach-Object { "[$($_.UnlockTime.ToString('HH:mm:ss'))] $($_.Id) ($($_.Name))" })
                    Ids     = $Ids
                }
                $FlaggedSessions.Add($Obj)

                $Lines.Add("")
                $Lines.Add($Obj.Header)
                foreach ($Item in $Obj.Items) {
                    $Lines.Add("  - $Item")
                }
                $Lines.Add("  Lock command:")
                $Lines.Add("  samrewritten-cli --stealth lock $AppId $($Ids -join ' ')")
            }
        }
    }
}

Write-Progress -Activity "Scanning Steam Library" -Completed

if ($FlaggedSessions.Count -eq 0) {
    $Lines.Add("`nNo suspicious burst sessions found across your library.")
}

$Lines | Set-Content -Path $ReportPath -Encoding UTF8
Write-Host "`nDone! Found $($FlaggedSessions.Count) flagged session(s). Saved to: $ReportPath" -ForegroundColor Green

if ($ScanOnly -or $FlaggedSessions.Count -eq 0) {
    exit 0
}

# Interactive relock review (batched in chunks of 50)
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

    $Choice = Read-Host "`nRelock these $($Sess.Ids.Count) achievements for $($Sess.Game) (AppID $($Sess.AppId))? [y/N/q]"
    if ($Choice -match '^(q|quit)$') {
        Write-Host "Stopped by user." -ForegroundColor Cyan
        break
    }
    elseif ($Choice -match '^(y|yes)$') {
        Write-Host "Locking $($Sess.Ids.Count) achievements..." -ForegroundColor Green
        for ($i = 0; $i -lt $Sess.Ids.Count; $i += 50) {
            $EndIndex = [Math]::Min($i + 49, $Sess.Ids.Count - 1)
            $Batch = @($Sess.Ids[$i..$EndIndex])
            samrewritten-cli --stealth lock $Sess.AppId @Batch
        }
    }
    else {
        Write-Host "Skipped." -ForegroundColor DarkGray
    }
}

Write-Host "`nAll done!" -ForegroundColor Cyan
