# steam-redemption

Audit, flag, and relock suspicious Steam achievements using `samrewritten-cli`.

Did you ever use SAM Rewritten or similar tools to unlock all achievements for a game, just to regret it later? These scripts are for you.

These PowerShell scripts help you clean up your Steam achievement history by either reading SamRewritten's local action journal directly or scanning your Steam achievement timestamps for bulk unlock bursts.

## Prerequisites

- **Windows** with PowerShell
- **Steam** running and signed in
- **[SamRewritten](https://github.com/PaulCombal/SamRewritten)** (`samrewritten-cli.exe`) installed and added to your system `PATH`

To verify `samrewritten-cli` is in your `PATH`:

```powershell
samrewritten-cli --version
```

If it is not recognized, add the folder containing `samrewritten-cli.exe` (e.g., `C:\Program Files\SamRewritten`) to your User `PATH` and reopen PowerShell.

## Getting Started

Clone the repository and navigate into the folder to run any of the scripts:

```powershell
cd <wherever-you-keep-your-repos-or-tools>
git clone https://github.com/therkelsen/sam-regret.git
cd sam-regret
```

## Repository Structure

```text
steam-redemption/
├── LockAppId.ps1
├── Lock-FromSamHistory.ps1
├── Lock-LibraryScan.ps1
├── cache/                # gitignored - cached achievements_<AppId>.json files
├── reports/              # gitignored - generated flagged_<AppId>.txt & flagged_library.txt
├── .gitignore
└── README.md
```

## Scripts & Usage

### 1. `Lock-FromSamHistory.ps1`
Reads SamRewritten's local `action_journal.jsonl` and finds achievements whose **latest** recorded action is an unlock (`before: false`, `after: true`). Resolves game names via Steam, groups by game, and prompts `[y/N/q]` to relock them in batches of 50.

```powershell
# Default journal location (%LOCALAPPDATA%\samrewritten\action_journal.jsonl)
.\Lock-FromSamHistory.ps1

# Use a custom or backup journal file
.\Lock-FromSamHistory.ps1 -JournalPath ".\action_journal.jsonl"
```

### 2. `LockAppId.ps1`
Audits a **single game** by Steam App ID. Exports its achievements to `cache\achievements_<AppId>.json`, detects burst sessions, writes a report to `reports\flagged_<AppId>.txt`, and interactively prompts `[y/N/q]` per session.

```powershell
# Export, flag, save report, and interactively relock
.\LockAppId.ps1 550

# Only generate the report without prompting to relock
.\LockAppId.ps1 550 -ScanOnly

# Force re-export from Steam and customize burst thresholds
.\LockAppId.ps1 550 -RefreshCache -SessionGapMinutes 10 -MinBurstCount 4
```

**Parameters:**
- `-AppId` (required, positional): Steam App ID to audit.
- `-SessionGapMinutes` (default `5`): Maximum gap between unlocks before splitting into a new session.
- `-MinBurstCount` (default `3`): Minimum number of achievements in a session to flag it.
- `-ScanOnly`: Generate the report and exit without prompting to relock.
- `-RefreshCache`: Re-export achievement data from Steam even if cached locally.

### 3. `Lock-LibraryScan.ps1`
Scans **every owned game** in your Steam library for suspicious unlock bursts, caches each game's JSON in `cache\`, writes a combined `reports\flagged_library.txt`, and optionally walks you through relocking each flagged session.

*(Note: The first run on a large library will take a while because `samrewritten-cli` is invoked once per game. Subsequent runs reuse `cache\` and finish quickly.)*

```powershell
# Scan your library and interactively relock flagged sessions
.\Lock-LibraryScan.ps1

# Only scan and generate reports\flagged_library.txt
.\Lock-LibraryScan.ps1 -ScanOnly

# Stricter threshold (5+ achievements within a 2-minute gap)
.\Lock-LibraryScan.ps1 -SessionGapMinutes 2 -MinBurstCount 5

# Force re-exporting all games from Steam
.\Lock-LibraryScan.ps1 -RefreshCache
```

**Parameters:**
- `-SessionGapMinutes` (default `5`): Maximum gap between unlocks before splitting into a new session.
- `-MinBurstCount` (default `3`): Minimum number of achievements in a session to flag it.
- `-ScanOnly`: Generate the report and exit without prompting to relock.
- `-RefreshCache`: Re-export achievement data from Steam even if cached locally.

## Notes

- All scripts use `samrewritten-cli --stealth` so games are not launched visibly while reading or locking achievements.
- Relocking commands are automatically batched in chunks of 50 achievements to avoid Windows command-line length limits.