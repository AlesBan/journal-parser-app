$ErrorActionPreference = "Stop"

$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Full reinstall/update in the same folder (clone root).
powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "install.ps1") -ForceUpdate -FullReinstall -CreateShortcuts

