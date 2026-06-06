param(
  [switch]$CreateShortcuts,
  [switch]$Launch,
  [switch]$ForceUpdate,
  [switch]$FullReinstall
)

$ErrorActionPreference = "Stop"

function Fail([string]$msg) {
  Write-Host ""
  Write-Host "ERROR: $msg" -ForegroundColor Red
  exit 1
}

function Info([string]$msg) {
  Write-Host $msg -ForegroundColor Cyan
}

$here = Split-Path -Parent $MyInvocation.MyCommand.Path

function Ensure-Dir([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) {
    New-Item -ItemType Directory -Path $path | Out-Null
  }
}

function Copy-IfMissing([string]$src, [string]$dst) {
  if (-not (Test-Path -LiteralPath $dst)) {
    Copy-Item -LiteralPath $src -Destination $dst -Force
  }
}

function Ensure-Python() {
  $py = Get-Command python -ErrorAction SilentlyContinue
  if (-not $py) {
    Fail "Python не найден. Установите Python 3.11+ и убедитесь, что 'python' есть в PATH."
  }
}

function Run([string]$exe, [string[]]$argumentList, [string]$cwd) {
  if ($null -eq $argumentList -or $argumentList.Count -eq 0) {
    $p = Start-Process -FilePath $exe -WorkingDirectory $cwd -Wait -PassThru -NoNewWindow
  } else {
    $p = Start-Process -FilePath $exe -ArgumentList $argumentList -WorkingDirectory $cwd -Wait -PassThru -NoNewWindow
  }
  if ($p.ExitCode -ne 0) {
    Fail "Command failed ($exe $($argumentList -join ' ')). ExitCode=$($p.ExitCode)"
  }
}

function Download-File([string]$url, [string]$dest) {
  Info "Downloading: $url"
  try {
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dest
  } catch {
    Fail "Failed to download: $url`n$($_.Exception.Message)"
  }
}

function Read-Installed-Revision([string]$installRoot) {
  $revFile = Join-Path $installRoot "installed-revision.txt"
  if (Test-Path -LiteralPath $revFile) {
    try { return (Get-Content -LiteralPath $revFile -ErrorAction SilentlyContinue | Select-Object -First 1).Trim() } catch { }
  }
  return ""
}

function Write-Installed-Revision([string]$installRoot, [string]$rev) {
  $revFile = Join-Path $installRoot "installed-revision.txt"
  Set-Content -Encoding ASCII -LiteralPath $revFile -Value $rev
}

function Get-Remote-Revision([string]$owner, [string]$repo, [string]$branch) {
  $api = "https://api.github.com/repos/$owner/$repo/commits/$branch"
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Uri $api -Headers @{ "User-Agent" = "journal-parser-installer" }
    $json = $resp.Content | ConvertFrom-Json
    return [string]$json.sha
  } catch {
    return ""
  }
}

function Create-Shortcut([string]$shortcutPath, [string]$targetPath, [string]$workingDir, [string]$arguments, [string]$iconPath) {
  $wsh = New-Object -ComObject WScript.Shell
  $sc = $wsh.CreateShortcut($shortcutPath)
  $sc.TargetPath = $targetPath
  $sc.WorkingDirectory = $workingDir
  $sc.Arguments = $arguments
  if ($iconPath -and (Test-Path -LiteralPath $iconPath)) {
    $sc.IconLocation = $iconPath
  }
  $sc.Save()
}

function Get-StartMenuDir() {
  $programs = [Environment]::GetFolderPath("Programs")
  return Join-Path $programs "journal-parser"
}

function Get-DesktopShortcutPath([string]$name) {
  $desktop = [Environment]::GetFolderPath("Desktop")
  return Join-Path $desktop $name
}

# --- Config (dev repo where code lives) ---
$OWNER  = "AlesBan"
$REPO   = "journal-parser"
$BRANCH = "main"
# -----------------------------------------

Ensure-Python

$installRoot = (Get-Location).Path
Ensure-Dir (Join-Path $installRoot "filters")
Ensure-Dir (Join-Path $installRoot "reports")

# Preserve user's filters (only copy defaults if missing).
$userFilters = Join-Path $installRoot "filters"
$defaults = Join-Path $here "filters"
if (Test-Path -LiteralPath $defaults) {
  Copy-IfMissing (Join-Path $defaults "include.txt") (Join-Path $userFilters "include.txt")
  Copy-IfMissing (Join-Path $defaults "exclude.txt") (Join-Path $userFilters "exclude.txt")
}

# Full reinstall wipes venv
if ($FullReinstall) {
  $venv = Join-Path $installRoot ".venv"
  if (Test-Path -LiteralPath $venv) {
    Info "Removing existing venv..."
    try { Remove-Item -Recurse -Force -LiteralPath $venv } catch { }
  }
}

$installed = Read-Installed-Revision $installRoot
$remote = Get-Remote-Revision $OWNER $REPO $BRANCH
if (-not $ForceUpdate) {
  if ($remote -and $installed -and ($remote -eq $installed)) {
    Info "Already up to date."
    if (-not $CreateShortcuts -and -not $Launch) { exit 0 }
  }
}

# Download dev repo source zip into _tmp
$tmpDir = Join-Path $installRoot "_tmp"
if (Test-Path -LiteralPath $tmpDir) { Remove-Item -Recurse -Force -LiteralPath $tmpDir }
Ensure-Dir $tmpDir

$zipUrl = "https://github.com/$OWNER/$REPO/archive/refs/heads/$BRANCH.zip"
$zipPath = Join-Path $tmpDir "src.zip"
Download-File $zipUrl $zipPath

Info "Extracting..."
Expand-Archive -LiteralPath $zipPath -DestinationPath $tmpDir -Force
$extracted = Get-ChildItem -LiteralPath $tmpDir -Directory | Where-Object { $_.Name -like "$REPO-*" } | Select-Object -First 1
if (-not $extracted) { Fail "Unexpected archive layout (cannot find extracted folder)." }

# Overlay app files into install root, but keep user filters/ and reports/
Info "Installing files..."
Get-ChildItem -LiteralPath $extracted.FullName -Force | ForEach-Object {
  $name = $_.Name
  if ($name -in @(".git", ".github", "installer", "filters", "reports")) { return }
  $dst = Join-Path $installRoot $name
  if (Test-Path -LiteralPath $dst) { Remove-Item -Recurse -Force -LiteralPath $dst }
  Copy-Item -Recurse -Force -LiteralPath $_.FullName -Destination $dst
}

# Ensure app icon exists in root (for window + shortcuts)
$ico = Join-Path $installRoot "app.ico"
if (-not (Test-Path -LiteralPath $ico)) {
  $srcIco = Join-Path $here "app.ico"
  if (Test-Path -LiteralPath $srcIco) { Copy-Item -Force -LiteralPath $srcIco -Destination $ico }
}

# venv + deps
Info "Creating venv..."
Run "python" @("-m","venv",".venv") $installRoot

Info "Installing dependencies..."
$py = Join-Path $installRoot ".venv\\Scripts\\python.exe"
Run $py @("-m","pip","install","--upgrade","pip") $installRoot
Run $py @("-m","pip","install","-r","requirements.txt") $installRoot

# Store revision
if ($remote) { Write-Installed-Revision $installRoot $remote }

# Cleanup temp
Remove-Item -Recurse -Force -LiteralPath $tmpDir

Write-Host "Installed/updated in: $installRoot" -ForegroundColor Green

if ($CreateShortcuts) {
  $startMenu = Get-StartMenuDir
  Ensure-Dir $startMenu
  $runBat = Join-Path $installRoot "Run.bat"
  $updateBat = Join-Path $installRoot "Update.bat"

  Create-Shortcut (Join-Path $startMenu "journal-parser.lnk") $runBat $installRoot "" $ico
  Create-Shortcut (Join-Path $startMenu "Обновить journal-parser.lnk") $updateBat $installRoot "" $ico
  Create-Shortcut (Get-DesktopShortcutPath "journal-parser.lnk") $runBat $installRoot "" $ico
}

if ($Launch) {
  $pythonw = Join-Path $installRoot ".venv\\Scripts\\pythonw.exe"
  if (Test-Path -LiteralPath $pythonw) {
    Start-Process -FilePath $pythonw -ArgumentList "-m journal_parser.gui_app" -WorkingDirectory $installRoot | Out-Null
  }
}

