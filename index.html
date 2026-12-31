# ===========================================================================
#  loader  -  public entry point
#  Run with:  irm jayminai.github.io | iex
#
#  Asks for administrator rights, then downloads and runs the menu
#  (menu.ps1 in the Jayminai/tools repo). Edit the menu there.
# ===========================================================================

$ErrorActionPreference = 'Stop'

$LoaderUrl = 'https://jayminai.github.io/'
$MenuUrl   = 'https://raw.githubusercontent.com/Jayminai/tools/main/menu.ps1'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---- Re-launch as Administrator if needed ---------------------------------
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Requesting administrator rights...' -ForegroundColor Yellow
    $cmd = "irm '$LoaderUrl' | iex"
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -Command `"$cmd`""
    return
}

try {
    $menu = Invoke-RestMethod "$($MenuUrl)?t=$(Get-Random)" -UseBasicParsing
} catch {
    Write-Host "Could not download the menu: $($_.Exception.Message)" -ForegroundColor Red
    return
}

& ([scriptblock]::Create($menu))
