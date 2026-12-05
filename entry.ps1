# entry.ps1 - Windows wrapper for entry.sh.
#
# Usage: .\entry.ps1 <flutter command> [flutter arguments...]
#
#   .\entry.ps1 run
#   .\entry.ps1 build windows --release
#   .\entry.ps1 pub get
#
# All arguments are Flutter's own and are passed through unchanged. The tree
# preparation lives in entry.sh and needs a POSIX shell, which Git for Windows
# provides; this file only finds it.

$ErrorActionPreference = 'Stop'

$bash = (Get-Command bash.exe -ErrorAction SilentlyContinue).Source
if (-not $bash) {
    foreach ($candidate in @(
        "$env:ProgramFiles\Git\bin\bash.exe",
        "${env:ProgramFiles(x86)}\Git\bin\bash.exe",
        "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe"
    )) {
        if (Test-Path $candidate) { $bash = $candidate; break }
    }
}
if (-not $bash) {
    Write-Error "Git Bash not found. Install Git for Windows, or run entry.sh from WSL."
    exit 1
}

& $bash "$PSScriptRoot/entry.sh" @args
exit $LASTEXITCODE
