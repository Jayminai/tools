# ===========================================================================
#  menu.ps1  -  the menu that the loader runs (public, no password)
#  Edit this file on GitHub (Jayminai/tools) to add or change tools.
#
#  To add a tool: add an entry to $Tools at the bottom.
#    Name = what shows in the menu
#    Run  = a scriptblock { ... }
#  Big scripts are kept as text in $Code_xxx below and run with Invoke-Tool,
#  exactly the way their original .cmd launchers ran them.
#  Every tool run is logged to C:\ITSupport\log.txt on the PC.
# ===========================================================================

$MenuVersion = '2026-12-31'   # change this date whenever you edit the menu

function Wait-Menu { Write-Host; Read-Host 'Press Enter to return to the menu' | Out-Null }
function Invoke-Tool([string]$Code) { & ([scriptblock]::Create($Code)) }
function Confirm-Action([string]$Prompt) {
    $a = ([string](Read-Host "$Prompt (Y/N)")).Trim().ToUpper()
    return ($a -eq 'Y')
}
function Get-ReportDir {
    $d = 'C:\ITSupport'
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}
function Get-InstalledApps {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    Get-ItemProperty $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
        Select-Object @{n='Name';e={$_.DisplayName}}, @{n='Version';e={$_.DisplayVersion}}, Publisher, @{n='Installed';e={$_.InstallDate}} |
        Sort-Object Name -Unique
}
function Write-Log([string]$Text) {
    try {
        $line = '{0:yyyy-MM-dd HH:mm:ss} | {1} | {2} | {3}' -f (Get-Date), $env:COMPUTERNAME, [Security.Principal.WindowsIdentity]::GetCurrent().Name, $Text
        Add-Content -Path (Join-Path (Get-ReportDir) 'log.txt') -Value $line -ErrorAction Stop
    } catch {}
}
# The person signed in at the PC (may differ from the admin account running this)
function Get-SignedInUser {
    $u = (Get-CimInstance Win32_ComputerSystem).UserName
    if (-not $u) { return $null }
    try { $sid = ([Security.Principal.NTAccount]$u).Translate([Security.Principal.SecurityIdentifier]).Value } catch { return $null }
    $p = Get-CimInstance Win32_UserProfile -Filter "SID='$sid'" -ErrorAction SilentlyContinue
    [pscustomobject]@{ Name = $u; SID = $sid; Profile = $p.LocalPath; IsMe = ($sid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) }
}

# ----------------------------- Windows 11 Quick Check ----------------------
$Code_Win11Check = @'
# ======================= PowerShell section =======================
$ErrorActionPreference = 'SilentlyContinue'
$results = New-Object System.Collections.ArrayList
function Add-Result([string]$Check, [string]$Status, [string]$Detail) {
    [void]$results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
}
function Write-Spec([string]$Label, $Value) { Write-Host ('  {0,-24}: {1}' -f $Label, $Value) }

function Get-CpuSupport([string]$Name, [string]$Maker) {
    $n = ($Name -replace '\((R|r|TM|tm)\)', '') -replace '\s+', ' '
    if ($Maker -match 'Intel' -or $n -match 'Intel') {
        if ($n -match 'Core ?2 (Duo|Quad|Extreme|Solo)|Pentium 4|Pentium D') { return @('FAIL', 'Very old Intel processor - not supported') }
        if ($n -match 'Core ?Ultra' -or $n -match 'Core [3579] \d{3}') { return @('PASS', 'Intel Core Ultra / Core Series - supported') }
        if ($n -match 'Core i[3579][- ]?(\d{3,5})') {
            $num = $Matches[1]
            if ($num.Length -eq 3) { $gen = 1 } elseif ($num.StartsWith('1')) { $gen = [int]$num.Substring(0, 2) } else { $gen = [int]$num.Substring(0, 1) }
            if ($gen -ge 8) { return @('PASS', "Intel Core generation $gen - supported") }
            return @('FAIL', "Intel Core generation $gen - 8th gen or newer required")
        }
        if ($n -match 'Core m[357][- ]?(\d)') {
            $gen = [int]$Matches[1]
            if ($gen -ge 8) { return @('PASS', "Intel Core m generation $gen - supported") }
            return @('FAIL', "Intel Core m generation $gen - 8th gen or newer required")
        }
        return @('WARN', 'Intel Xeon/Pentium/Celeron/Atom - verify on Microsoft''s list')
    }
    if ($Maker -match 'AMD' -or $n -match 'AMD') {
        if ($n -match 'Ryzen AI|Ryzen Z\d') { return @('PASS', 'AMD Ryzen AI / Z series - supported') }
        if ($n -match 'Ryzen.*?(\d)\d{3}') {
            $series = [int]$Matches[1]
            if ($series -ge 2) { return @('PASS', "AMD Ryzen ${series}000 series - supported") }
            return @('FAIL', 'AMD Ryzen 1000 series - not supported')
        }
        return @('WARN', 'AMD Athlon/EPYC/other - verify on Microsoft''s list')
    }
    if ($n -match 'Snapdragon|Qualcomm|ARM' -or $Maker -match 'Qualcomm') { return @('WARN', 'ARM processor - verify on Microsoft''s list') }
    return @('WARN', 'Processor not recognised - verify on Microsoft''s list')
}

Write-Host ''
Write-Host '  Checking this PC, please wait (up to a minute)...' -ForegroundColor Yellow

# ---------- Gather ----------
$cs    = Get-CimInstance Win32_ComputerSystem
$cpus  = @(Get-CimInstance Win32_Processor)
$cpu   = $cpus[0]
$bios  = Get-CimInstance Win32_BIOS
$board = Get-CimInstance Win32_BaseBoard
$gpus  = @(Get-CimInstance Win32_VideoController)
$mem   = @(Get-CimInstance Win32_PhysicalMemory)

# Logged-in user (the person at the PC, even when the script runs under an admin account)
$loggedUser = $cs.UserName
if (-not $loggedUser) {
    $exp = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Select-Object -First 1
    if ($exp) {
        $o = Invoke-CimMethod -InputObject $exp -MethodName GetOwner
        if ($o.User) { $loggedUser = if ($o.Domain) { "$($o.Domain)\$($o.User)" } else { $o.User } }
    }
}
if (-not $loggedUser) { $loggedUser = "$env:USERDOMAIN\$env:USERNAME" }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Serial number
$bad = '^(To be filled|Default string|System Serial Number|Chassis Serial Number|0+|None|N/A)'
$serial = $bios.SerialNumber
if (-not $serial -or $serial -match $bad) {
    $alt = (Get-CimInstance Win32_SystemEnclosure).SerialNumber
    if ($alt -and $alt -notmatch $bad) { $serial = $alt } elseif (-not $serial) { $serial = 'Not available' }
}

# RAM
$ramBytes = [double](($mem | Measure-Object -Property Capacity -Sum).Sum)
if (-not $ramBytes) { $ramBytes = [double]$cs.TotalPhysicalMemory }
$ramGB = [math]::Round($ramBytes / 1GB, 1)

# System disk (no admin needed)
$sysDiskGB = $null
$vol = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
$part = Get-CimAssociatedInstance -InputObject $vol -ResultClassName Win32_DiskPartition | Select-Object -First 1
if ($part) {
    $drive = Get-CimAssociatedInstance -InputObject $part -ResultClassName Win32_DiskDrive | Select-Object -First 1
    if ($drive) { $sysDiskGB = [math]::Round($drive.Size / 1GB) }
}
if (-not $sysDiskGB) { $sysDiskGB = [math]::Round($vol.Size / 1GB) }

# Firmware type
$fwType = $env:firmware_type
if (-not $fwType) { $fwType = 'Unknown' }

# Secure Boot (registry - no admin needed)
$sbVal = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State').UEFISecureBootEnabled
if ($fwType -eq 'Legacy')  { $sbStatus = 'FAIL'; $sbText = 'Not available (Legacy BIOS mode)' }
elseif ($sbVal -eq 1)      { $sbStatus = 'PASS'; $sbText = 'Enabled' }
elseif ($sbVal -eq 0)      { $sbStatus = 'WARN'; $sbText = 'Supported but disabled - enable in UEFI' }
else {
    try {
        if (Confirm-SecureBootUEFI -ErrorAction Stop) { $sbStatus = 'PASS'; $sbText = 'Enabled' }
        else { $sbStatus = 'WARN'; $sbText = 'Supported but disabled - enable in UEFI' }
    } catch { $sbStatus = 'WARN'; $sbText = 'Could not determine' }
}
$sbShort = if ($sbStatus -eq 'PASS') { 'Enabled' } elseif ($sbStatus -eq 'FAIL') { 'Not supported' } else { $sbText }

# TPM: detailed WMI if admin, otherwise device check (no admin needed)
$tpmStatus = $null; $tpmText = $null
$tpm = Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftTpm' -ClassName Win32_Tpm
if ($tpm) {
    $tpmVer = ($tpm.SpecVersion -split ',')[0].Trim()
    $tv = 0.0; [void][double]::TryParse($tpmVer, [ref]$tv)
    if ($tv -ge 2.0 -and $tpm.IsEnabled_InitialValue) { $tpmStatus = 'PASS'; $tpmText = "TPM $tpmVer enabled" }
    elseif ($tv -ge 2.0) { $tpmStatus = 'WARN'; $tpmText = "TPM $tpmVer present but disabled" }
    else { $tpmStatus = 'FAIL'; $tpmText = "TPM $tpmVer - version 2.0 required" }
} else {
    $tpmDev = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='SecurityDevices'")
    $tpm20  = $tpmDev | Where-Object { $_.DeviceID -match 'MSFT0101' -or ($_.HardwareID -join ' ') -match 'MSFT0101' -or ($_.CompatibleID -join ' ') -match 'MSFT0101' -or $_.Name -match 'Trusted Platform Module 2' } | Select-Object -First 1
    if ($tpm20) {
        if ($tpm20.Status -eq 'OK') { $tpmStatus = 'PASS'; $tpmText = 'TPM 2.0 enabled (run as admin to confirm)' }
        else { $tpmStatus = 'WARN'; $tpmText = 'TPM 2.0 present but not working' }
    } elseif (-not $isAdmin) {
        $tpmStatus = 'WARN'; $tpmText = 'Could not verify - run as administrator'
    } elseif ($tpmDev | Where-Object { $_.Name -match 'Trusted Platform' }) {
        $tpmStatus = 'FAIL'; $tpmText = 'Older TPM (1.2) - version 2.0 required'
    } else {
        $tpmStatus = 'FAIL'; $tpmText = 'No TPM detected (check UEFI for TPM / PTT / fTPM)'
    }
}

# Graphics via DxDiag
$wddm = $null; $ddi = $null
$dxFile = Join-Path $env:TEMP ('w11check_dxdiag_' + [guid]::NewGuid().ToString('N') + '.txt')
try {
    $p = Start-Process -FilePath "$env:SystemRoot\System32\dxdiag.exe" -ArgumentList "/whql:off /t `"$dxFile`"" -PassThru -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(90)
    while (-not $p.HasExited -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    if (-not $p.HasExited) { $p | Stop-Process -Force }
    $wait = (Get-Date).AddSeconds(5)
    while (-not (Test-Path $dxFile) -and (Get-Date) -lt $wait) { Start-Sleep -Milliseconds 250 }
    if (Test-Path $dxFile) {
        $dx = Get-Content $dxFile
        $w = @($dx | Select-String 'Driver Model:\s*WDDM\s*([\d\.]+)' | ForEach-Object { [double]$_.Matches[0].Groups[1].Value })
        if ($w.Count) { $wddm = ($w | Measure-Object -Maximum).Maximum }
        $d = @($dx | Select-String 'DDI Version:\s*(\d+)' | ForEach-Object { [int]$_.Matches[0].Groups[1].Value })
        if ($d.Count) { $ddi = ($d | Measure-Object -Maximum).Maximum }
        Remove-Item $dxFile -Force
    }
} catch {}

# Display resolution
$res = $gpus | Where-Object { $_.CurrentHorizontalResolution } | Sort-Object CurrentVerticalResolution -Descending | Select-Object -First 1

# ---------- Checks ----------
$archName = switch ($cpu.Architecture) { 0 {'x86 (32-bit)'} 9 {'x64 (64-bit)'} 12 {'ARM64'} 5 {'ARM'} default {"Code $($cpu.Architecture)"} }
if ($cpu.Architecture -eq 9 -or $cpu.Architecture -eq 12) { Add-Result '64-bit processor' 'PASS' $archName }
else { Add-Result '64-bit processor' 'FAIL' "$archName - 64-bit required" }

$cores = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
if ($cores -ge 2) { Add-Result 'CPU cores (2+)' 'PASS' "$cores cores" } else { Add-Result 'CPU cores (2+)' 'FAIL' "$cores core - 2 required" }

$ghz = '{0:N2} GHz' -f ($cpu.MaxClockSpeed / 1000)
if ($cpu.MaxClockSpeed -ge 1000) { Add-Result 'CPU speed (1 GHz+)' 'PASS' $ghz } else { Add-Result 'CPU speed (1 GHz+)' 'FAIL' $ghz }

$cpuCheck = Get-CpuSupport $cpu.Name $cpu.Manufacturer
Add-Result 'Supported CPU model' $cpuCheck[0] $cpuCheck[1]

if ($ramGB -ge 4) { Add-Result 'RAM (4 GB+)' 'PASS' "$ramGB GB" } else { Add-Result 'RAM (4 GB+)' 'FAIL' "$ramGB GB - 4 GB required" }

if ($sysDiskGB -ge 64) { Add-Result 'Storage (64 GB+)' 'PASS' "$sysDiskGB GB system disk" } else { Add-Result 'Storage (64 GB+)' 'FAIL' "$sysDiskGB GB - 64 GB required" }

switch ($fwType) {
    'UEFI'   { Add-Result 'UEFI firmware' 'PASS' 'UEFI' }
    'Legacy' { Add-Result 'UEFI firmware' 'FAIL' 'Legacy BIOS - switch to UEFI mode' }
    default  { Add-Result 'UEFI firmware' 'WARN' 'Could not determine' }
}

Add-Result 'Secure Boot capable' $sbStatus $sbText
Add-Result 'TPM 2.0' $tpmStatus $tpmText

if ($wddm -and $ddi) {
    if ($wddm -ge 2.0 -and $ddi -ge 12) { Add-Result 'DirectX 12 / WDDM 2.0' 'PASS' "DDI $ddi, WDDM $wddm" }
    else { Add-Result 'DirectX 12 / WDDM 2.0' 'FAIL' "DDI $ddi, WDDM $wddm" }
} else { Add-Result 'DirectX 12 / WDDM 2.0' 'WARN' 'Could not determine' }

if ($res) {
    $r = '{0} x {1}' -f $res.CurrentHorizontalResolution, $res.CurrentVerticalResolution
    if ($res.CurrentVerticalResolution -ge 720) { Add-Result 'Display (720p+)' 'PASS' $r } else { Add-Result 'Display (720p+)' 'FAIL' "$r - 720p required" }
} else { Add-Result 'Display (720p+)' 'WARN' 'Could not determine' }

# ---------- Requirements that can be bypassed: show WARN instead of FAIL ----------
$ignorable = @{
    'Supported CPU model'   = '(can be bypassed)'
    'UEFI firmware'         = '(can be bypassed)'
    'Secure Boot capable'   = '(can be bypassed)'
    'TPM 2.0'               = '(can be bypassed)'
    'DirectX 12 / WDDM 2.0' = '(installs, but poor graphics performance)'
}
foreach ($r in $results) {
    if ($ignorable.ContainsKey($r.Check) -and $r.Status -eq 'FAIL') {
        $r.Status = 'WARN'
        $r.Detail = $r.Detail + ' ' + $ignorable[$r.Check]
    }
}

# ---------- Output ----------
Clear-Host
Write-Host ''
Write-Host '  WINDOWS 11 REQUIREMENT CHECKS' -ForegroundColor Cyan
Write-Host ('=' * 76) -ForegroundColor Cyan
Write-Spec 'Computer name' $env:COMPUTERNAME
Write-Spec 'Logged-in user' $loggedUser
Write-Spec 'Manufacturer'  $cs.Manufacturer
Write-Spec 'Model'         $cs.Model
Write-Spec 'Serial number' $serial
Write-Spec 'Motherboard'   ('{0} {1}' -f $board.Manufacturer, $board.Product)
$bdate = if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { 'unknown date' }
Write-Spec 'BIOS version'  ('{0} ({1})' -f $bios.SMBIOSBIOSVersion, $bdate)
Write-Spec 'Firmware type' $fwType
Write-Spec 'Secure Boot'   $sbShort
Write-Host ''

foreach ($r in $results) {
    $color = switch ($r.Status) { 'PASS' {'Green'} 'FAIL' {'Red'} default {'Yellow'} }
    Write-Host ('  {0,-24}' -f $r.Check) -NoNewline
    Write-Host ('[{0}]' -f $r.Status) -ForegroundColor $color -NoNewline
    Write-Host ('  ' + $r.Detail)
}

Write-Host ''
$fails = @($results | Where-Object { $_.Status -eq 'FAIL' })
$warns = @($results | Where-Object { $_.Status -eq 'WARN' })
if ($fails.Count -gt 0) {
    Write-Host '  RESULT: DOES NOT MEET REQUIREMENTS' -ForegroundColor Red
} elseif ($warns.Count -gt 0) {
    Write-Host '  RESULT: PARTIALLY MEETS REQUIREMENTS (Install with caution)' -ForegroundColor Yellow
    Write-Host ('  Review: ' + (($warns | ForEach-Object { $_.Check }) -join ', ')) -ForegroundColor Yellow
} else {
    Write-Host '  RESULT: MEETS REQUIREMENTS' -ForegroundColor Green
}
'@

# ----------------------------- PC Speed-Up Cleaner -------------------------
$Code_SpeedUp = @'
# ======================= PowerShell section =======================
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# ---------- Helpers ----------
function Write-Header([string]$Text) {
    Write-Host ''
    Write-Host ('=' * 70) -ForegroundColor Cyan
    Write-Host ('  ' + $Text) -ForegroundColor Cyan
    Write-Host ('=' * 70) -ForegroundColor Cyan
}

function Read-YesNo([string]$Prompt) {
    Write-Host $Prompt -NoNewline -ForegroundColor White
    while ($true) {
        $k = [Console]::ReadKey($true).KeyChar
        if ($k -eq 'y' -or $k -eq 'Y') { Write-Host 'Yes' -ForegroundColor Green; return $true }
        if ($k -eq 'n' -or $k -eq 'N') { Write-Host 'No'  -ForegroundColor DarkGray; return $false }
    }
}

function Read-Choice([string]$Prompt, [string[]]$Keys) {
    Write-Host $Prompt -NoNewline -ForegroundColor White
    while ($true) {
        $k = ([string][Console]::ReadKey($true).KeyChar).ToUpper()
        if ($Keys -contains $k) { Write-Host $k -ForegroundColor Green; return $k }
    }
}

function Write-Task([string]$Text) { Write-Host ('  ' + $Text) -NoNewline }
function Write-Ok([string]$Text = 'done.') { Write-Host (' ' + $Text) -ForegroundColor Green }

# ---------- Live progress ----------
# One status line that keeps updating: spinner + time + what is happening.
# The spinner only turns while the script is alive, so a frozen window is easy to spot.
$script:spinI = 0
function Show-Line([string]$Text) {
    $script:spinI = ($script:spinI + 1) % 4
    $w = [Math]::Max(40, [Console]::WindowWidth - 1)
    $line = '  {0} {1}' -f '|/-\'[$script:spinI], $Text
    if ($line.Length -gt $w) { $line = $line.Substring(0, $w) }
    Write-Host ("`r" + $line.PadRight($w)) -NoNewline
}
function End-Line([string]$Text, [string]$Color = 'Green') {
    $w = [Math]::Max(40, [Console]::WindowWidth - 1)
    Write-Host ("`r" + ('  ' + $Text).PadRight($w)) -ForegroundColor $Color
}
function Format-Size([double]$b) {
    if ($b -lt 0) { $b = 0 }
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
    return ('{0:N0} KB' -f ($b / 1KB))
}
function Get-FreeBytes {
    $t = [long]0
    foreach ($d in [IO.DriveInfo]::GetDrives()) { if ($d.DriveType -eq 'Fixed' -and $d.IsReady) { $t += $d.AvailableFreeSpace } }
    return $t
}
# Results shown at the end
$results = New-Object System.Collections.ArrayList
function Add-Result([string]$Step, [string]$Text, [string]$Color = 'Green') { [void]$results.Add([pscustomobject]@{ Step = $Step; Text = $Text; Color = $Color }) }

# Fast folder emptying: robocopy mirrors an empty folder over the target.
# Folders are emptied IN PARALLEL (up to 8 at once), with live progress.
# /XJ = never follow junctions, /R:0 /W:0 = skip locked files instantly.
$emptyDir = Join-Path $env:ProgramData ('psu_empty_' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $emptyDir -Force)
$rcPending = New-Object System.Collections.ArrayList
$rcSeen    = @{}
function Clear-Folder([string]$Path, [string[]]$Keep = @()) {
    if (-not $Path) { return }
    $Path = $Path.TrimEnd('\')
    if ($Path.Length -lt 4 -or $rcSeen.ContainsKey($Path.ToLower())) { return }   # never a drive root, never twice
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $rcSeen[$Path.ToLower()] = $true
    [void]$rcPending.Add([pscustomobject]@{ Path = $Path; Keep = $Keep })
}
# Empties every queued folder; returns the space freed (bytes)
function Invoke-Folders([string]$Label) {
    $total = $rcPending.Count
    $free0 = Get-FreeBytes
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $running = New-Object System.Collections.ArrayList
    $next = 0; $done = 0
    while ($done -lt $total) {
        foreach ($p in @($running)) { if ($p.HasExited) { $running.Remove($p); $done++ } }
        while ($running.Count -lt 8 -and $next -lt $total) {
            $j = $rcPending[$next]; $next++
            $a = '"{0}" "{1}" /MIR /XJ /R:0 /W:0 /NFL /NDL /NJH /NJS /NP /NC /NS' -f $emptyDir, $j.Path
            if ($j.Keep.Count) { $a += ' /XF ' + (($j.Keep | ForEach-Object { '"' + $_ + '"' }) -join ' ') }
            $p = Start-Process -FilePath 'robocopy.exe' -ArgumentList $a -WindowStyle Hidden -PassThru
            if ($p) { [void]$running.Add($p) } else { $done++ }
        }
        $cur = if ($running.Count) { ' | now: ' + (Split-Path ($rcPending[[Math]::Max(0, $next - 1)].Path) -Leaf) } else { '' }
        Show-Line ('{0} {1:mm\:ss} | folders {2} of {3} | freed {4}{5}' -f $Label, $sw.Elapsed, $done, $total, (Format-Size ((Get-FreeBytes) - $free0)), $cur)
        Start-Sleep -Milliseconds 300
    }
    $freed = [Math]::Max(0, (Get-FreeBytes) - $free0)
    End-Line ('{0} done in {1:mm\:ss} - {2} folders, {3} freed.' -f $Label, $sw.Elapsed, $total, (Format-Size $freed))
    $rcPending.Clear()
    return $freed
}

# Last percentage a program printed (SFC "45% complete", DISM "[== 45.0% ==]", defrag "45% complete")
function Get-LastPercent([string]$File) {
    try {
        $fs = New-Object IO.FileStream($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $n = [int][Math]::Min($fs.Length, 8192)
        if ($n -le 0) { $fs.Close(); return '' }
        [void]$fs.Seek(-$n, [IO.SeekOrigin]::End)
        $buf = New-Object byte[] $n; [void]$fs.Read($buf, 0, $n); $fs.Close()
        $txt = [Text.Encoding]::Default.GetString($buf) -replace "`0", ''
        $m = [regex]::Matches($txt, '(\d{1,3}(?:[\.,]\d+)?)\s*%')
        if ($m.Count) { return $m[$m.Count - 1].Groups[1].Value }
    } catch {}
    return ''
}

# Run a program hidden with live progress: percentage (when the program reports one),
# and how long since it last changed - so "slow" and "frozen" can be told apart.
# Returns the program's output text.
function Invoke-Watched([string]$Exe, [string]$Arguments, [string]$Label) {
    $outFile = Join-Path $env:TEMP ('psu_out_' + [guid]::NewGuid().ToString('N') + '.txt')
    $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -PassThru -RedirectStandardOutput $outFile
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $still = [Diagnostics.Stopwatch]::StartNew()
    $pct = ''; $lastSize = -1
    while (-not $p.HasExited) {
        $now = Get-LastPercent $outFile
        $size = (Get-Item -LiteralPath $outFile -ErrorAction SilentlyContinue).Length
        if (($now -and $now -ne $pct) -or ($size -ne $lastSize)) { $still.Restart() }
        if ($now) { $pct = $now }
        $lastSize = $size
        $txt = '{0} {1:hh\:mm\:ss} | {2}' -f $Label, $sw.Elapsed, $(if ($pct) { "$pct%" } else { 'working...' })
        if ($still.Elapsed.TotalSeconds -ge 30) { $txt += (' | working - no new output for {0:mm\:ss}' -f $still.Elapsed) }
        Show-Line $txt
        Start-Sleep -Milliseconds 500
    }
    End-Line ('{0} done in {1:hh\:mm\:ss}.' -f $Label, $sw.Elapsed)
    $text = ''
    if (Test-Path $outFile) {
        $bytes = [IO.File]::ReadAllBytes($outFile)
        if ($bytes.Length -gt 1 -and $bytes[1] -eq 0) { $text = [Text.Encoding]::Unicode.GetString($bytes) }
        else { $text = [Text.Encoding]::Default.GetString($bytes) }
        $text = $text -replace "`0", ''
        Remove-Item $outFile -Force
    }
    return $text
}

# Stop services without hanging forever (Stop-Service can wait indefinitely)
function Stop-ServicesQuick([string[]]$Names, [int]$TimeoutSec = 30) {
    foreach ($n in $Names) { & sc.exe stop $n 2>&1 | Out-Null }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        $busy = @(Get-Service -Name $Names -ErrorAction SilentlyContinue | Where-Object { $_.Status -ne 'Stopped' })
        if ($busy.Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return $false
}

# Windows has an update/repair waiting for a restart - DISM and SFC can't do useful work until then
function Test-RepairRebootPending {
    Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
}

# Did a built-in Windows maintenance task already succeed recently?
function Get-RecentTaskRun([string]$TaskPath, [string]$TaskName, [int]$Days) {
    $ti = Get-ScheduledTaskInfo -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($ti -and $ti.LastTaskResult -eq 0 -and $ti.LastRunTime -gt (Get-Date).AddDays(-$Days)) { return $ti.LastRunTime }
    return $null
}

# ---------- Intro ----------
Clear-Host
Write-Header 'PC SPEED-UP CLEANER'
Write-Host '  You will answer a few quick questions first.'
Write-Host '  After that, everything runs on its own - no need to wait at the PC.'
Write-Host ''
Write-Host '  IMPORTANT: Save any open work (documents, emails, forms) first.' -ForegroundColor Yellow
if (-not $isAdmin) { Write-Host '  Running without administrator rights - steps 5-7 will be skipped.' -ForegroundColor Yellow }

# =====================================================================
# STEP 1 - Close heavy apps & browsers (interactive, done right away)
# =====================================================================
Write-Header 'STEP 1 of 7: Close heavy apps and browsers'
Write-Host '  Choose open apps to close. Browsers reopen your tabs next time.'
Write-Host '  Unsaved work in the apps you close may be lost.'
Write-Host ''
if (Read-YesNo '  Run this step? (Y/N): ') {
    $exclude = @('explorer','dwm','csrss','winlogon','fontdrvhost','sihost','ctfmon','svchost','RuntimeBroker',
                 'SearchHost','SearchApp','SearchUI','StartMenuExperienceHost','ShellExperienceHost','TextInputHost',
                 'ApplicationFrameHost','LockApp','powershell','pwsh','cmd','conhost','WindowsTerminal','OpenConsole',
                 'SecurityHealthSystray','MsMpEng','lsass','smss','services','wininit','taskhostw','dllhost','Idle','System')
    $sess = (Get-Process -Id $PID).SessionId

    $apps = @(Get-Process | Where-Object { $_.SessionId -eq $sess -and $exclude -notcontains $_.ProcessName } |
        Group-Object ProcessName | ForEach-Object {
            $grp = $_.Group
            $win = $grp | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
            if ($win) {
                $desc = $win.Description
                if (-not $desc) { $desc = $_.Name }
                [pscustomobject]@{ Name = $_.Name; Label = $desc; MemMB = [math]::Round((($grp | Measure-Object WorkingSet64 -Sum).Sum) / 1MB); Procs = $grp }
            }
        } | Sort-Object MemMB -Descending | Select-Object -First 15)

    if ($apps.Count -eq 0) {
        Write-Host '  No open apps found.' -ForegroundColor DarkGray
    } else {
        Write-Host ''
        Write-Host '  Open apps (highest memory use first):' -ForegroundColor White
        for ($i = 0; $i -lt $apps.Count; $i++) {
            $label = $apps[$i].Label
            if ($label.Length -gt 40) { $label = $label.Substring(0, 37) + '...' }
            Write-Host ('   {0,2}. {1,-42} {2,7:N0} MB' -f ($i + 1), $label, $apps[$i].MemMB)
        }
        Write-Host ''
        Write-Host '  Enter the numbers to close (e.g. 1,3,5), A for all, or press Enter to skip:' -ForegroundColor White
        $answer = (Read-Host '  Your choice').Trim()

        $chosen = @()
        if ($answer -match '^[Aa]$') { $chosen = $apps }
        elseif ($answer) {
            $picked = @{}
            foreach ($part in ($answer -split '[,\s]+')) {
                $n = 0
                if ([int]::TryParse($part, [ref]$n) -and $n -ge 1 -and $n -le $apps.Count -and -not $picked.ContainsKey($n)) {
                    $picked[$n] = $true; $chosen += $apps[$n - 1]
                }
            }
        }

        if ($chosen.Count -gt 0) {
            Write-Task ('Closing {0} app(s)...' -f $chosen.Count)
            foreach ($app in $chosen) { foreach ($p in $app.Procs) { try { [void]$p.CloseMainWindow() } catch {} } }
            $names = @($chosen | ForEach-Object { $_.Name })
            $deadline = (Get-Date).AddSeconds(10)
            do {
                Start-Sleep -Milliseconds 500
                $left = @(Get-Process -Name $names -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sess })
            } while ($left.Count -gt 0 -and (Get-Date) -lt $deadline)
            Write-Ok

            if ($left.Count -gt 0) {
                $stuck = @($chosen | Where-Object { $left.ProcessName -contains $_.Name } | ForEach-Object { $_.Label })
                Write-Host ('  Still open (may be asking to save): {0}' -f ($stuck -join ', ')) -ForegroundColor Yellow
                if (Read-YesNo '  Force close them? Unsaved work will be lost. (Y/N): ') {
                    $left | Stop-Process -Force -ErrorAction SilentlyContinue
                    Write-Host '  Force closed.' -ForegroundColor Green
                }
            }
        } else {
            Write-Host '  Nothing closed.' -ForegroundColor DarkGray
        }
    }
}

# =====================================================================
# Choose mode for steps 2-7 (asked upfront)
# =====================================================================
Write-Header 'CHOOSE WHAT TO RUN'
Write-Host '  Q = Quick clean  - temp files, browser cache, drive TRIM        (about 1-3 min)'
Write-Host '  F = Full         - Quick + Windows Update cleanup + system file repair'
Write-Host '                     (15-60 min - use only if the PC has errors/crashes)'
Write-Host '  C = Choose each step yourself'
Write-Host ''
$mode = Read-Choice '  Your choice (Q/F/C): ' @('Q','F','C')

$do2 = $do3 = $do5 = $do6 = $do7 = $false
switch ($mode) {
    'Q' { $do2 = $true; $do3 = $true; $do7 = $isAdmin }
    'F' { $do2 = $true; $do3 = $true; $do5 = $isAdmin; $do6 = $isAdmin; $do7 = $isAdmin }
    'C' {
        $do2 = Read-YesNo '  Step 2 - Delete temporary files? (Y/N): '
        $do3 = Read-YesNo '  Step 3 - Clear browser cache (not passwords/history)? (Y/N): '
        if ($isAdmin) {
            $do5 = Read-YesNo '  Step 5 - Windows Update cleanup (not while updates install)? (Y/N): '
            $do6 = Read-YesNo '  Step 6 - Check and repair Windows system files (5-30 min)? (Y/N): '
            $do7 = Read-YesNo '  Step 7 - Optimise drives? (Y/N): '
        }
    }
}
# Recycle Bin is always asked separately because it cannot be undone
$do4 = Read-YesNo '  Step 4 - Empty the Recycle Bin (cannot be undone)? (Y/N): '
if (-not $isAdmin) { Write-Host '  Steps 5-7 skipped - they need administrator rights.' -ForegroundColor Yellow }

Write-Header 'RUNNING - you can leave the PC now'
$swTotal = [Diagnostics.Stopwatch]::StartNew()

# User profile folders (all users when admin, otherwise just the current user)
$profilePaths = @($env:USERPROFILE)
if (($do2 -or $do3) -and $isAdmin) {
    $profilePaths = @(Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special -and $_.LocalPath -and (Test-Path $_.LocalPath) } | ForEach-Object { $_.LocalPath })
}

# =====================================================================
# STEPS 2-4 - Temp files, browser cache, Recycle Bin (all run in parallel)
# =====================================================================
if ($do3) {
    $running = @(Get-Process -Name chrome, msedge, firefox, brave -ErrorAction SilentlyContinue | Select-Object -ExpandProperty ProcessName -Unique)
    if ($running.Count -gt 0) {
        Write-Host ('  Note: {0} is open, so part of its cache will be skipped.' -f ($running -join ', ')) -ForegroundColor Yellow
    }
}

if ($do2 -or $do3 -or $do4) {
    $what = @()
    if ($do2) { $what += 'temp files' }
    if ($do3) { $what += 'browser cache' }
    if ($do4) { $what += 'Recycle Bin' }
    Show-Line 'Finding folders to clean...'

    # STEP 2 - Temporary files
    if ($do2) {
        foreach ($prof in $profilePaths) { Clear-Folder (Join-Path $prof 'AppData\Local\Temp') }
        Clear-Folder $env:TEMP
        if ($isAdmin) { Clear-Folder (Join-Path $env:SystemRoot 'Temp') }
    }

    # STEP 3 - Browser cache
    if ($do3) {
        $chromium = @('Google\Chrome\User Data', 'Microsoft\Edge\User Data', 'BraveSoftware\Brave-Browser\User Data')
        foreach ($prof in $profilePaths) {
            $local = Join-Path $prof 'AppData\Local'
            foreach ($rel in $chromium) {
                $ud = Join-Path $local $rel
                if (-not (Test-Path -LiteralPath $ud)) { continue }
                foreach ($bp in (Get-ChildItem -LiteralPath $ud -Directory -Force | Where-Object { $_.Name -match '^(Default|Profile \d+|Guest Profile)$' })) {
                    foreach ($sub in 'Cache', 'Code Cache', 'GPUCache') { Clear-Folder (Join-Path $bp.FullName $sub) }
                }
                foreach ($sub in 'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache') { Clear-Folder (Join-Path $ud $sub) }
            }
            $ff = Join-Path $local 'Mozilla\Firefox\Profiles'
            if (Test-Path -LiteralPath $ff) {
                foreach ($fp in (Get-ChildItem -LiteralPath $ff -Directory -Force)) {
                    foreach ($sub in 'cache2', 'startupCache', 'thumbnails') { Clear-Folder (Join-Path $fp.FullName $sub) }
                }
            }
        }
    }

    # STEP 4 - Recycle Bin
    if ($do4) {
        $sid = $null
        $u = (Get-CimInstance Win32_ComputerSystem).UserName
        if ($u) { try { $sid = ([Security.Principal.NTAccount]$u).Translate([Security.Principal.SecurityIdentifier]).Value } catch {} }
        if ($sid -and $isAdmin) {
            foreach ($d in (Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) {
                Clear-Folder ('{0}\$Recycle.Bin\{1}' -f $d.DeviceID, $sid) -Keep @('desktop.ini')
            }
        } else {
            Clear-RecycleBin -Force -ErrorAction SilentlyContinue
        }
    }

    $freed = Invoke-Folders ('Clearing ' + ($what -join ', '))
    Add-Result ('Clear ' + ($what -join ', ')) ('freed ' + (Format-Size $freed))
}

# =====================================================================
# STEP 5 - Windows Update cleanup
# =====================================================================
$repairPending = $false
if ($do5) {
    Show-Line 'Stopping Windows Update for a moment (up to 30 s)...'
    if (Stop-ServicesQuick @('wuauserv', 'bits') 30) {
        Clear-Folder (Join-Path $env:SystemRoot 'SoftwareDistribution\Download')
        $freed = Invoke-Folders 'Clearing downloaded update files'
        Add-Result 'Downloaded update files' ('freed ' + (Format-Size $freed))
    } else {
        End-Line 'Downloaded update files: skipped (Windows Update is busy).' 'Yellow'
        Add-Result 'Downloaded update files' 'skipped - Windows Update busy' 'Yellow'
    }
    Start-Service -Name bits, wuauserv -ErrorAction SilentlyContinue
    try { Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue } catch {}

    # Old-component cleanup is the slow part. Skip it if Windows' own monthly
    # cleanup task already did it recently, or if a restart is pending.
    $lastClean = Get-RecentTaskRun '\Microsoft\Windows\Servicing\' 'StartComponentCleanup' 30
    if (Test-RepairRebootPending) {
        $repairPending = $true
        Write-Host '  Old Windows components: skipped - a restart is pending. Restart, then run again.' -ForegroundColor Yellow
        Add-Result 'Old Windows components' 'skipped - restart pending' 'Yellow'
    } elseif ($lastClean) {
        Write-Host ('  Old Windows components: already cleaned by Windows on {0:d MMM} - skipped.' -f $lastClean) -ForegroundColor Green
        Add-Result 'Old Windows components' ('already cleaned by Windows on {0:d MMM}' -f $lastClean)
    } else {
        Write-Host '  DISM can sit on one percentage (often 20%, 40% or 62%) for several minutes - that is normal.' -ForegroundColor DarkGray
        $free0 = Get-FreeBytes
        [void](Invoke-Watched "$env:SystemRoot\System32\dism.exe" '/Online /Cleanup-Image /StartComponentCleanup' 'Removing old Windows components')
        Add-Result 'Old Windows components' ('cleaned - freed ' + (Format-Size ((Get-FreeBytes) - $free0)))
    }
}

# =====================================================================
# STEP 6 - System file repair (SFC first, DISM only if needed)
# =====================================================================
if ($do6) {
    if ($repairPending -or (Test-RepairRebootPending)) {
        Write-Host '  System file check: skipped - Windows needs a restart first. Restart, then run again.' -ForegroundColor Yellow
        Add-Result 'System file check' 'skipped - restart pending' 'Yellow'
    } else {
        $sfcExe  = "$env:SystemRoot\System32\sfc.exe"
        $dismExe = "$env:SystemRoot\System32\dism.exe"
        $out = Invoke-Watched $sfcExe '/scannow' 'Checking system files (SFC)'

        if ($out -match 'did not find any integrity violations') {
            Write-Host '  No problems found - repair not needed.' -ForegroundColor Green
            Add-Result 'System file check' 'no problems found'
        } elseif ($out -match 'successfully repaired') {
            Write-Host '  Damaged files were found and repaired.' -ForegroundColor Green
            Add-Result 'System file check' 'damaged files repaired'
        } elseif ($out -match 'repair pending|requires reboot') {
            Write-Host '  Windows needs a restart before it can finish - restart, then run again.' -ForegroundColor Yellow
            Add-Result 'System file check' 'restart needed first' 'Yellow'
        } else {
            Write-Host '  Problems need a deeper repair - running DISM (needs internet).' -ForegroundColor Yellow
            Write-Host '  DISM can sit on one percentage (often 20%, 40% or 62%) for several minutes - that is normal.' -ForegroundColor DarkGray
            [void](Invoke-Watched $dismExe '/Online /Cleanup-Image /RestoreHealth' 'Repairing Windows image (DISM)')
            $out2 = Invoke-Watched $sfcExe '/scannow' 'Re-checking system files (SFC)'
            if ($out2 -match 'did not find any integrity violations|successfully repaired') {
                Write-Host '  System files repaired.' -ForegroundColor Green
                Add-Result 'System file check' 'repaired (with DISM)'
            } else {
                Write-Host '  Some files could not be repaired - please contact IT.' -ForegroundColor Yellow
                Add-Result 'System file check' 'some files could not be repaired - contact IT' 'Red'
            }
        }
    }
}

# =====================================================================
# STEP 7 - Drive optimisation (TRIM SSDs, defrag HDDs only if needed)
# =====================================================================
if ($do7) {
    $lastOpt = Get-RecentTaskRun '\Microsoft\Windows\Defrag\' 'ScheduledDefrag' 7
    if ($lastOpt) {
        Write-Host ('  Drives: already optimised by Windows on {0:d MMM} - skipped.' -f $lastOpt) -ForegroundColor Green
        Add-Result 'Drives' ('already optimised by Windows on {0:d MMM}' -f $lastOpt)
    } else {
        # Look up disk types once (not once per drive)
        $mediaByDisk = @{}
        foreach ($pd in @(Get-PhysicalDisk)) { $mediaByDisk[[string]$pd.DeviceId] = [string]$pd.MediaType }

        $vols = @(Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter -and $_.FileSystem -eq 'NTFS' })
        foreach ($v in $vols) {
            $L = $v.DriveLetter
            $diskNo = [string](Get-Partition -DriveLetter $L).DiskNumber
            $media = $mediaByDisk[$diskNo]

            $defrag = "$env:SystemRoot\System32\defrag.exe"
            if ($media -eq 'SSD') {
                [void](Invoke-Watched $defrag ('{0}: /L /U /V' -f $L) ('Drive {0}: (SSD) TRIM' -f $L))
                Add-Result ('Drive {0}: (SSD)' -f $L) 'TRIM done'
            } elseif ($media -eq 'HDD') {
                $an = Invoke-Watched $defrag ('{0}: /A /U /V' -f $L) ('Drive {0}: (HDD) checking fragmentation' -f $L)
                if ($an -match 'fragmented space\s*=\s*(\d+)\s*%' -and [int]$Matches[1] -lt 10) {
                    Write-Host ('  Drive {0}: {1}% fragmented - defrag not needed.' -f $L, $Matches[1]) -ForegroundColor Green
                    Add-Result ('Drive {0}: (HDD)' -f $L) ('{0}% fragmented - not needed' -f $Matches[1])
                } else {
                    Write-Host '  Defragmenting - this can take a long time on a hard drive.' -ForegroundColor DarkGray
                    [void](Invoke-Watched $defrag ('{0}: /D /U /V' -f $L) ('Drive {0}: (HDD) defrag' -f $L))
                    Add-Result ('Drive {0}: (HDD)' -f $L) 'defragmented'
                }
            } else {
                [void](Invoke-Watched $defrag ('{0}: /O /U /V' -f $L) ('Drive {0}: optimising' -f $L))
                Add-Result ('Drive {0}:' -f $L) 'optimised'
            }
        }
    }
}

# ---------- Tidy up ----------
Remove-Item -LiteralPath $emptyDir -Recurse -Force -ErrorAction SilentlyContinue

# =====================================================================
# Complete
# =====================================================================
Write-Host ''
Write-Host ('=' * 70) -ForegroundColor Green
Write-Host ('  ALL TASKS COMPLETE - finished in {0:hh\:mm\:ss}' -f $swTotal.Elapsed) -ForegroundColor Green
Write-Host ('=' * 70) -ForegroundColor Green
foreach ($r in $results) {
    Write-Host ('  {0,-34}' -f $r.Step) -NoNewline
    Write-Host $r.Text -ForegroundColor $r.Color
}
Write-Host ''
Write-Host ''
Write-Host '  For best results, restart your PC now (Start > Power > Restart).' -ForegroundColor White
'@

# ----------------------------- Rename User and Join Domain -----------------
$Code_JoinDomain = @'
# ======================= OPTIONAL DEFAULTS (edit here) =======================
# Works for any organization. Anything left blank is asked when the tool starts
# (with a suggestion detected from the PC/network), and can be changed with S in the menu.
$script:NewUserName = ''   # local account to rename to / create, e.g. 'ITAdmin'   ('' = ask)
$script:DomainName  = ''   # Active Directory domain, e.g. 'contoso.local'         ('' = ask/detect)
$script:NamePrefix  = ''   # first part of computer names, e.g. 'ABC'              ('' = ask, may stay empty)
# Optional code lists shown as numbered choices when building a computer name.
# Leave empty to type any code (e.g. HQ, IT). Example:  $Locations = [ordered]@{ HQ = 'Head office'; BR1 = 'Branch 1' }
$Locations    = [ordered]@{}
$Departments  = [ordered]@{}
$NumberDigits = 4      # e.g. 0012. Fewer digits are used automatically if the name would pass 15 characters.
# Passwords are always typed in when the script runs - never stored here.
# ==============================================================================

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.DirectoryServices.AccountManagement

# ---------- Helpers ----------
function Write-Header([string]$Text) {
    Write-Host ''
    Write-Host ('=' * 70) -ForegroundColor Cyan
    Write-Host ('  ' + $Text) -ForegroundColor Cyan
    Write-Host ('=' * 70) -ForegroundColor Cyan
}
function Write-Ok([string]$t)   { Write-Host ('  ' + $t) -ForegroundColor Green }
function Write-Info([string]$t) { Write-Host ('  ' + $t) -ForegroundColor DarkGray }
function Write-Warn([string]$t) { Write-Host ('  ' + $t) -ForegroundColor Yellow }
function Write-Err([string]$t)  { Write-Host ('  ' + $t) -ForegroundColor Red }

# Y = run, N = skip this step, Q = stop here
function Read-Step([string]$Prompt) {
    Write-Host ''
    Write-Host ('  {0}  [Y] Yes   [N] Skip   [Q] Stop: ' -f $Prompt) -NoNewline -ForegroundColor White
    while ($true) {
        $k = ([string][Console]::ReadKey($true).KeyChar).ToUpper()
        switch ($k) {
            'Y' { Write-Host 'Yes'  -ForegroundColor Green;    return 'Y' }
            'N' { Write-Host 'Skip' -ForegroundColor DarkGray; return 'N' }
            'Q' { Write-Host 'Stop' -ForegroundColor Red;      return 'Q' }
        }
    }
}
function Read-YesNo([string]$Prompt) {
    Write-Host $Prompt -NoNewline -ForegroundColor White
    while ($true) {
        $k = ([string][Console]::ReadKey($true).KeyChar).ToUpper()
        if ($k -eq 'Y') { Write-Host 'Yes' -ForegroundColor Green; return $true }
        if ($k -eq 'N') { Write-Host 'No'  -ForegroundColor DarkGray; return $false }
    }
}

# Does the local account already have this password? (checks without changing anything)
function Test-LocalPassword([string]$User, [string]$Pwd) {
    try {
        $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext([System.DirectoryServices.AccountManagement.ContextType]::Machine)
        $ok = $ctx.ValidateCredentials($User, $Pwd)
        $ctx.Dispose()
        return $ok
    } catch { return $false }
}

# This PC's password rules (local policy, or the domain's if the PC is on a domain)
function Get-PasswordPolicy {
    $pol = [pscustomobject]@{ MinLength = 0; Complex = $false; History = 0 }
    foreach ($line in @(net accounts 2>$null)) {
        if ($line -match '^Minimum password length\D*(\d+)') { $pol.MinLength = [int]$Matches[1] }
        if ($line -match '^Length of password history maintained\D*(\d+)') { $pol.History = [int]$Matches[1] }
    }
    try {
        $tmp = Join-Path $env:TEMP ('rjd_sec_' + [guid]::NewGuid().ToString('N') + '.inf')
        secedit /export /cfg $tmp /areas SECURITYPOLICY /quiet | Out-Null
        if ((Get-Content $tmp -ErrorAction SilentlyContinue) -match '^PasswordComplexity\s*=\s*1') { $pol.Complex = $true }
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    } catch {}
    return $pol
}

function Show-PasswordRules($pol) {
    Write-Info 'Password rules on this PC:'
    Write-Info ('  - At least {0} characters' -f [Math]::Max($pol.MinLength, 1))
    if ($pol.Complex) {
        Write-Info '  - At least 3 of: CAPITAL letters, small letters, numbers, symbols (e.g. ! @ #)'
        Write-Info ("  - Must NOT contain the user name '{0}'" -f $NewUserName)
    }
    if ($pol.History -gt 0) { Write-Info ('  - Must not be one of the last {0} passwords used' -f $pol.History) }
}

# Returns '' if the password is OK, otherwise the reason it would be rejected
function Test-PasswordRules([string]$Pwd, $pol) {
    if ($Pwd.Length -lt $pol.MinLength) { return ('It is {0} characters - at least {1} are required.' -f $Pwd.Length, $pol.MinLength) }
    if ($pol.Complex) {
        if ($NewUserName.Length -ge 3 -and $Pwd.IndexOf($NewUserName, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return ("It contains the user name '{0}', which Windows does not allow." -f $NewUserName)
        }
        $kinds = 0
        if ($Pwd -cmatch '[A-Z]') { $kinds++ }
        if ($Pwd -cmatch '[a-z]') { $kinds++ }
        if ($Pwd -match '\d')     { $kinds++ }
        if ($Pwd -match '[^A-Za-z0-9]') { $kinds++ }
        if ($kinds -lt 3) { return 'It needs at least 3 of: capital letters, small letters, numbers, symbols.' }
    }
    return ''
}

# Ask for the new password twice; returns $true when one was entered (blank = skip)
$script:pwdSecure = $null
$script:pwdPlain  = $null
function Get-NewPassword {
    if ($script:pwdSecure) { return $true }   # already entered earlier in this run
    $pol = Get-PasswordPolicy
    while ($true) {
        Write-Host ''
        Show-PasswordRules $pol
        $p1 = Read-Host ("  Enter new password for '{0}' (leave blank to skip)" -f $NewUserName) -AsSecureString
        $t1 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1))
        if (-not $t1) { return $false }
        $why = Test-PasswordRules $t1 $pol
        if ($why) {
            Write-Err ('That password will be rejected: ' + $why)
            continue
        }
        $p2 = Read-Host '  Confirm password' -AsSecureString
        $t2 = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2))
        if ($t1 -cne $t2) {
            Write-Err 'Passwords do not match - please try again.'
            continue
        }
        $script:pwdSecure = $p1
        $script:pwdPlain  = $t1
        return $true
    }
}

function Get-State {
    $script:cs   = Get-CimInstance Win32_ComputerSystem
    $script:acct = if ($NewUserName) { Get-LocalUser -Name $NewUserName -ErrorAction SilentlyContinue } else { $null }
    $script:onDomain = ($DomainName -and $script:cs.PartOfDomain -and $script:cs.Domain -ieq $DomainName)
}

# Returns '' if the name is a valid Windows computer name, otherwise the reason it is not
function Test-NameValid([string]$Name) {
    if (-not $Name) { return 'No name entered.' }
    if ($Name.Length -gt 15) { return ('It is {0} characters - Windows allows at most 15.' -f $Name.Length) }
    if ($Name -notmatch '^[A-Za-z0-9-]+$') { return 'Use only letters, numbers and hyphens (-).' }
    if ($Name -match '^\d+$') { return 'It cannot be only numbers.' }
    if ($Name.StartsWith('-') -or $Name.EndsWith('-')) { return 'It cannot start or end with a hyphen.' }
    return ''
}

# Returns '' if the computer name looks deliberately chosen, otherwise the reason it needs renaming
function Test-PcName([string]$Name) {
    $why = Test-NameValid $Name
    if ($why) { return $why }
    if ($Name -match '^(DESKTOP|LAPTOP|WIN|PC|USER)-[A-Z0-9]{4,}$') { return 'It still has the random name Windows gave it.' }
    if ($NamePrefix -and -not $Name.ToUpper().StartsWith($NamePrefix.ToUpper() + '-')) { return ("It does not start with the prefix '{0}-'." -f $NamePrefix) }
    return ''
}

# Best guess for this PC's domain: current domain, then the network's DNS suffix
function Get-SuggestedDomain {
    $c = Get-CimInstance Win32_ComputerSystem
    if ($c.PartOfDomain) { return $c.Domain }
    $sfx = @(Get-DnsClient -ErrorAction SilentlyContinue | Where-Object { $_.ConnectionSpecificSuffix } | ForEach-Object { $_.ConnectionSpecificSuffix } | Select-Object -Unique)
    foreach ($s in $sfx) {
        if (Resolve-DnsName -Name ("_ldap._tcp.dc._msdcs.{0}" -f $s) -Type SRV -DnsOnly -ErrorAction SilentlyContinue) { return $s }
    }
    if ($sfx.Count) { return $sfx[0] }
    return ''
}

# Ask for a value, showing a suggestion; Enter keeps the suggestion ('-' clears it)
function Read-Setting([string]$Prompt, [string]$Suggest) {
    $hint = if ($Suggest) { "Enter = $Suggest, - = none" } else { 'Enter = none' }
    $a = ([string](Read-Host ("  {0} ({1})" -f $Prompt, $hint))).Trim()
    if ($a -eq '-') { return '' }
    if (-not $a) { return $Suggest }
    return $a
}

function Set-Settings([switch]$All) {
    Write-Header 'SETTINGS FOR THIS PC'
    Write-Info 'These are only used for this run. Press Enter to accept a suggestion.'
    Write-Host ''
    if ($All -or -not $script:DomainName) {
        $sug = if ($script:DomainName) { $script:DomainName } else { Get-SuggestedDomain }
        $script:DomainName = Read-Setting 'Domain to join (e.g. contoso.local)' $sug
    }
    if ($All -or -not $script:NewUserName) {
        $script:NewUserName = Read-Setting 'Local account name to rename to / create' $script:NewUserName
    }
    if ($All -or -not $script:NamePrefix) {
        $sug = $script:NamePrefix
        if (-not $sug -and $env:COMPUTERNAME -match '^([A-Z0-9]{2,6})-' -and $env:COMPUTERNAME -notmatch '^(DESKTOP|LAPTOP|WIN)-') { $sug = $Matches[1] }
        $script:NamePrefix = (Read-Setting 'Computer name prefix (e.g. ABC for ABC-HQ-IT-0001)' $sug).ToUpper()
    }
    $script:domainCred = $null
}

# Numbered list; the user types a number or a code. Enter = $Default ('' = skip)
# With an empty list, any short code can be typed.
function Read-FromList([string]$Title, $Map, [string]$Default) {
    if ($Map.Count -eq 0) {
        $hint = if ($Default) { "Enter = $Default" } else { 'Enter = none' }
        while ($true) {
            $a = ([string](Read-Host ("  {0} code, e.g. HQ or IT ({1})" -f $Title.TrimEnd(':'), $hint))).Trim().ToUpper()
            if (-not $a) { return $Default }
            if ($a -match '^[A-Z0-9]{1,6}$') { return $a }
            Write-Err 'Use 1-6 letters or numbers.'
        }
    }
    $keys = @($Map.Keys)
    Write-Host ('  ' + $Title) -ForegroundColor White
    for ($i = 0; $i -lt $keys.Count; $i += 2) {
        $line = '   {0,2}. {1,-6} {2,-20}' -f ($i + 1), $keys[$i], $Map[$keys[$i]]
        if ($i + 1 -lt $keys.Count) { $line += '   {0,2}. {1,-6} {2}' -f ($i + 2), $keys[$i + 1], $Map[$keys[$i + 1]] }
        Write-Host $line
    }
    $hint = if ($Default) { "Enter = $Default" } else { 'Enter = skip' }
    while ($true) {
        $a = ([string](Read-Host ("  Number or code ({0})" -f $hint))).Trim().ToUpper()
        if (-not $a) { return $Default }
        $n = 0
        if ([int]::TryParse($a, [ref]$n) -and $n -ge 1 -and $n -le $keys.Count) { return [string]$keys[$n - 1] }
        if ($Map.Contains($a)) { return $a }
        Write-Err ("Not in the list - type a number from 1 to {0} or one of the codes." -f $keys.Count)
    }
}

# Domain account: asked once, then reused for the name check, the rename and the join
$script:domainCred = $null
function Get-DomainCred([string]$Why) {
    if ($script:domainCred) { return $script:domainCred }
    Write-Host ('  Enter a domain account allowed to join PCs (e.g. {0}\admin) {1}.' -f ($DomainName.Split('.')[0].ToUpper()), $Why) -ForegroundColor White
    try { $script:domainCred = Get-Credential -Message ("Domain account for {0}" -f $DomainName) } catch {}
    return $script:domainCred
}

# All computer names on the domain that start with $Prefix ($null if the domain could not be read)
$script:adError = ''
function Get-DomainComputerNames([string]$Prefix, $Cred) {
    try {
        $root = New-Object System.DirectoryServices.DirectoryEntry(("LDAP://{0}" -f $DomainName), $Cred.UserName, $Cred.GetNetworkCredential().Password)
        $ds = New-Object System.DirectoryServices.DirectorySearcher($root)
        $ds.Filter = "(&(objectCategory=computer)(name=$Prefix*))"
        $ds.PageSize = 1000
        [void]$ds.PropertiesToLoad.Add('name')
        $res = $ds.FindAll()
        $names = @(foreach ($r in $res) { [string]$r.Properties['name'][0] })
        $res.Dispose()
        return ,$names
    } catch { $script:adError = $_.Exception.Message; return $null }
}

# Next free name: highest number in use for this location + department, plus 1.
# Also skips any name that still has a DNS record (old PCs that were removed from AD but not DNS).
function Get-NamePrefix([string]$Loc, [string]$Dept) {
    $parts = @($NamePrefix, $Loc, $Dept) | Where-Object { $_ }
    if (-not $parts) { return '' }
    return (($parts -join '-') + '-').ToUpper()
}
function New-PcName([string]$Loc, [string]$Dept, [string[]]$Taken) {
    $prefix = Get-NamePrefix $Loc $Dept
    $digits = [Math]::Min($NumberDigits, 15 - $prefix.Length)
    if ($digits -lt 1) { return $null }
    $max = 0
    $rx = '^' + [regex]::Escape($prefix) + '(\d{1,9})$'
    foreach ($t in $Taken) { if ($t -match $rx) { $v = [int]$Matches[1]; if ($v -gt $max) { $max = $v } } }
    $n = $max + 1
    while ($true) {
        $cand = $prefix + $n.ToString().PadLeft($digits, '0')
        if ($cand.Length -gt 15) { return $null }
        $inDns = $null
        if ($DomainName) { try { $inDns = Resolve-DnsName ("{0}.{1}" -f $cand, $DomainName) -DnsOnly -QuickTimeout -ErrorAction Stop } catch {} }
        if (($Taken -notcontains $cand) -and -not $inDns) { return $cand }
        $n++
    }
}

# A rename that is waiting for a restart (returns the new name, or $null)
function Get-PendingPcName {
    $a = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName' -ErrorAction SilentlyContinue).ComputerName
    $p = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName
    if ($a -and $p -and $a -ne $p) { return $p }
    return $null
}

$os = Get-CimInstance Win32_OperatingSystem
$restartNeeded = $false
$newPcName  = $null     # name chosen in item 3, applied together with the domain join (one restart)
$lastResult = @{}       # item number -> result from earlier in this session
function Update-StepNames {
    $u = if ($NewUserName) { "'$NewUserName'" } else { '(no name set)' }
    $pfx = if ($NamePrefix) { "$NamePrefix-..." } else { 'choose or type' }
    $d = if ($DomainName) { $DomainName } else { '(no domain set)' }
    $script:StepNames = @{
        1 = "Rename local user to $u"
        2 = "Set password for $u"
        3 = "Computer name ($pfx)"
        4 = "Join domain $d"
    }
}

# First run: ask for anything not filled in above
Clear-Host
Set-Settings
Update-StepNames

# What each item needs right now: @(State, note). State = OK / NEEDED / OPTIONAL / BLOCKED
function Get-ItemStatus([int]$n) {
    Get-State
    if ($n -eq 1) {
        if (-not $NewUserName) { return @('BLOCKED', 'No local account name - press S to set one') }
        if ($script:acct) { return @('OK', "Account '$NewUserName' exists") }
        return @('NEEDED', "No '$NewUserName' account yet")
    }
    if ($n -eq 2) {
        if (-not $NewUserName) { return @('BLOCKED', 'No local account name - press S to set one') }
        if (-not $script:acct) { return @('BLOCKED', 'Do item 1 first') }
        if ([string]$lastResult[2] -match '^Done|^Already') { return @('OK', 'Set in this session') }
        if ($lastResult[1] -eq 'Done (new account created)') { return @('OK', 'Set when the account was created') }
        if ($lastResult[1] -eq 'Done') { return @('NEEDED', 'Account was just renamed - set its password') }
        if (-not $script:acct.Enabled) { return @('NEEDED', 'Account is disabled') }
        return @('OPTIONAL', 'Cannot be checked automatically - choose it to set/confirm')
    }
    if ($n -eq 3) {
        if ($newPcName) { return @('OK', "Will become $newPcName with the domain join") }
        $p  = Get-PendingPcName
        $nm = if ($p) { $p } else { $env:COMPUTERNAME }
        $why = Test-PcName $nm
        if (-not $why) { return @('OK', $(if ($p) { "$nm (after restart)" } else { $nm })) }
        return @('NEEDED', "$nm - $why")
    }
    if ($n -eq 4) {
        if (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\Netlogon\JoinDomain') { return @('OK', 'Joined - restart to finish') }
        if (-not $DomainName) { return @('BLOCKED', 'No domain set - press S to set one') }
        if ($script:onDomain) { return @('OK', "Joined to $DomainName") }
        if ($os.Caption -match 'Home') { return @('BLOCKED', 'Windows Home cannot join a domain') }
        return @('NEEDED', $(if ($script:cs.PartOfDomain) { "On $($script:cs.Domain) - not $DomainName" } else { 'Not joined (workgroup)' }))
    }
}

# Rename the PC locally (used when the name is not applied through the domain join)
function Invoke-LocalRename {
    Write-Host ("  Renaming this PC to '{0}'..." -f $newPcName) -NoNewline
    try {
        Rename-Computer -NewName $newPcName -Force -ErrorAction Stop -WarningAction SilentlyContinue
        Write-Host ' done (takes effect after restart).' -ForegroundColor Green
        return "Done - $newPcName (restart required)"
    } catch {
        Write-Host ' failed.' -ForegroundColor Red
        Write-Err $_.Exception.Message
        return 'Failed'
    }
}

# =====================================================================
# MENU LOOP
# =====================================================================
$firstMenu = $true
while ($true) {
    Get-State
    if ($firstMenu) { Clear-Host }
    $firstMenu = $false
    Write-Header 'RENAME USER AND JOIN DOMAIN - MENU'
    Write-Host ('  Computer name  : {0}' -f $env:COMPUTERNAME)
    Write-Host ('  Signed-in user : {0}' -f $cs.UserName)
    Write-Host ('  Domain status  : {0}' -f $(if ($cs.PartOfDomain) { "Joined to $($cs.Domain)" } else { 'Not joined (workgroup)' }))
    Write-Info ('Settings: domain = {0} | local account = {1} | name prefix = {2}   (S to change)' -f `
        $(if ($DomainName) { $DomainName } else { '-' }), $(if ($NewUserName) { $NewUserName } else { '-' }), $(if ($NamePrefix) { $NamePrefix } else { '-' }))
    Write-Host ''
    $status = @{}
    foreach ($n in 1..4) {
        $s = @(Get-ItemStatus $n); $status[$n] = $s
        $tag   = @{ OK = '[  OK  ]'; NEEDED = '[NEEDED]'; OPTIONAL = '[ opt. ]'; BLOCKED = '[  --  ]' }[$s[0]]
        $color = @{ OK = 'Green';    NEEDED = 'Yellow';   OPTIONAL = 'Gray';     BLOCKED = 'DarkGray' }[$s[0]]
        Write-Host ('   {0}. {1,-42} ' -f $n, $StepNames[$n]) -NoNewline
        Write-Host ('{0} {1}' -f $tag, $s[1]) -ForegroundColor $color
    }
    if ($restartNeeded) { Write-Host ''; Write-Warn 'A restart is needed to finish the changes made so far (you will be asked when you quit).' }
    Write-Host ''
    Write-Host '  Enter the numbers to run (e.g. 3,4),  A = everything marked NEEDED,  S = settings,  Q = quit.' -ForegroundColor White

    # ---------- Read the choice ----------
    $runAll = $false; $quit = $false; $settings = $false; $queue = New-Object System.Collections.Generic.List[int]
    while ($true) {
        $ans = ([string](Read-Host '  Your choice')).Trim().ToUpper()
        if (-not $ans -or $ans -eq 'Q') { $quit = $true; break }
        if ($ans -eq 'S') { $settings = $true; break }
        if ($ans -eq 'A') { $runAll = $true; foreach ($n in 1..4) { $queue.Add($n) }; break }
        $bad = @(); $nums = @()
        foreach ($part in ($ans -split '[,\s]+' | Where-Object { $_ })) {
            $n = 0
            if ([int]::TryParse($part, [ref]$n) -and $n -ge 1 -and $n -le 4) { if ($nums -notcontains $n) { $nums += $n } } else { $bad += $part }
        }
        if ($bad.Count -eq 0 -and $nums.Count) { foreach ($n in ($nums | Sort-Object)) { $queue.Add($n) }; break }
        Write-Err 'Use numbers 1-4 (e.g. 3,4), A, S or Q.'
    }
    if ($quit) { break }
    if ($settings) {
        if ($newPcName) { Write-Warn ("The chosen name '{0}' is cleared - pick it again after changing settings." -f $newPcName); $newPcName = $null }
        Set-Settings -All; Update-StepNames; continue
    }
    if ($runAll -and -not @($status.Values | Where-Object { $_[0] -eq 'NEEDED' }).Count) {
        Write-Ok 'Nothing is needed - everything is already set up.'
        Write-Host ''; Write-Host '  Press any key to return to the menu...' -ForegroundColor DarkGray; [void][Console]::ReadKey($true)
        continue
    }

    # ---------- Run the chosen items (in order 1-4) ----------
    $results = @{}      # item number -> result (plain hashtable: [ordered] would treat numbers as positions)
    $qi = 0
    while ($qi -lt $queue.Count) {
        $n = $queue[$qi]; $qi++
        if ($runAll) {
            # "A" re-checks each item just before it runs, so only what is still needed runs
            $s = @(Get-ItemStatus $n)
            if ($s[0] -ne 'NEEDED') { $results[$n] = 'Not needed'; continue }
        }
        Get-State
        Write-Header ('{0}. {1}' -f $n, $StepNames[$n])

        # Ask for a missing setting right when it is needed
        if ($n -le 2 -and -not $NewUserName) {
            $script:NewUserName = Read-Setting 'Local account name to rename to / create' ''
            Update-StepNames; Get-State
            if (-not $NewUserName) { Write-Warn 'No account name entered - skipped.'; $results[$n] = 'Skipped - no account name'; $lastResult[$n] = $results[$n]; continue }
        }
        if ($n -eq 4 -and -not $DomainName) {
            $script:DomainName = Read-Setting 'Domain to join (e.g. contoso.local)' (Get-SuggestedDomain)
            Update-StepNames; Get-State
            if (-not $DomainName) { Write-Warn 'No domain entered - skipped.'; $results[$n] = 'Skipped - no domain'; $lastResult[$n] = $results[$n]; continue }
        }

        # ---------------- 1. Rename local user ----------------
        if ($n -eq 1) {
            if ($acct) {
                Write-Ok ("Already done - a local account named '{0}' exists." -f $NewUserName)
                $results[$n] = 'Already done'
            } else {
                $users = @(Get-LocalUser | Where-Object { $_.Enabled -and $_.Name -notin @('Administrator','Guest','DefaultAccount','WDAGUtilityAccount') })
                $current = ($cs.UserName -split '\\')[-1]
                if ($users.Count -eq 0) {
                    Write-Err 'No local user accounts found to rename.'
                    $results[$n] = 'Failed - no local accounts'
                } else {
                    Write-Host '  Local accounts on this PC:' -ForegroundColor White
                    $defaultIndex = 0
                    for ($i = 0; $i -lt $users.Count; $i++) {
                        $tag = ''
                        if ($users[$i].Name -eq $current) { $tag = '  <- signed in'; $defaultIndex = $i }
                        if ($users[$i].PrincipalSource -eq 'MicrosoftAccount') { $tag += '  (Microsoft account)' }
                        Write-Host ('   {0}. {1}{2}' -f ($i + 1), $users[$i].Name, $tag)
                    }
                    $ans = Read-Host ('  Account to rename (number, Enter = {0})' -f $users[$defaultIndex].Name)
                    $k = 0
                    if ($ans -and [int]::TryParse($ans, [ref]$k) -and $k -ge 1 -and $k -le $users.Count) { $target = $users[$k - 1] }
                    else { $target = $users[$defaultIndex] }

                    if ($target.PrincipalSource -eq 'MicrosoftAccount') {
                        Write-Warn ("'{0}' uses a Microsoft account - it can't be renamed/re-passworded here." -f $target.Name)
                        if (-not (Read-YesNo ("  Create a new local account '{0}' instead? (Y/N): " -f $NewUserName))) {
                            $results[$n] = 'Skipped'
                        } elseif (-not (Get-NewPassword)) {
                            Write-Warn 'No password entered - account not created.'
                            $results[$n] = 'Skipped - no password'
                        } else {
                            try {
                                New-LocalUser -Name $NewUserName -Password $script:pwdSecure -FullName $NewUserName | Out-Null
                                $isAdm = $false
                                try { $isAdm = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Where-Object { $_.SID -eq $target.SID }).Count -gt 0 }
                                catch { $isAdm = @(net localgroup administrators 2>$null) -contains $target.Name }
                                Add-LocalGroupMember -SID $(if ($isAdm) { 'S-1-5-32-544' } else { 'S-1-5-32-545' }) -Member $NewUserName
                                Write-Ok ("Account '{0}' created ({1})." -f $NewUserName, $(if ($isAdm) { 'administrator' } else { 'standard user' }))
                                $results[$n] = 'Done (new account created)'
                            } catch {
                                if ($_.Exception.GetType().Name -eq 'InvalidPasswordException') {
                                    Write-Err 'Windows rejected the password because it does not meet the password rules (often: it contains the user name, or is too short).'
                                } else { Write-Err ('Failed: ' + $_.Exception.Message) }
                                $script:pwdSecure = $null; $script:pwdPlain = $null
                                $results[$n] = 'Failed'
                            }
                        }
                    } else {
                        try {
                            Rename-LocalUser -SID $target.SID -NewName $NewUserName
                            Set-LocalUser -SID $target.SID -FullName $NewUserName
                            Write-Ok ("Renamed '{0}' to '{1}'." -f $target.Name, $NewUserName)
                            $results[$n] = 'Done'
                            $restartNeeded = $true
                        } catch { Write-Err ('Failed: ' + $_.Exception.Message); $results[$n] = 'Failed' }
                    }
                }
            }
        }

        # ---------------- 2. Set password ----------------
        elseif ($n -eq 2) {
            if (-not $acct) {
                Write-Warn ("Not possible yet - there is no local account named '{0}' (run item 1 first)." -f $NewUserName)
                $results[$n] = 'Skipped - account missing'
            } elseif ($results[1] -eq 'Done (new account created)') {
                Write-Ok 'Already done - the password was set when the account was created.'
                $results[$n] = 'Already done'
            } elseif (-not (Get-NewPassword)) {
                Write-Warn 'No password entered - password not changed.'
                $results[$n] = 'Skipped - no password'
            } elseif ($acct.Enabled -and (Test-LocalPassword $NewUserName $script:pwdPlain)) {
                Write-Ok 'Already done - the account already has this password. No change made.'
                $results[$n] = 'Already done'
            } else {
                $tries = 0
                while ($true) {
                    $tries++
                    try {
                        Set-LocalUser -Name $NewUserName -Password $script:pwdSecure -ErrorAction Stop
                        Enable-LocalUser -Name $NewUserName -ErrorAction SilentlyContinue
                        if (Test-LocalPassword $NewUserName $script:pwdPlain) { Write-Ok 'Password set and verified.'; $results[$n] = 'Done' }
                        else { Write-Warn 'Password was set but could not be verified.'; $results[$n] = 'Done (not verified)' }
                        break
                    } catch {
                        $ex = $_.Exception
                        if ($ex.GetType().Name -eq 'InvalidPasswordException' -or $ex.Message -match 'policy|complex|length|history') {
                            Write-Err 'Windows rejected this password because it does not meet the password rules.'
                            Write-Warn 'Common causes: it contains the user name, it is too short, or it was used before.'
                        } else { Write-Err ('Failed: ' + $ex.Message) }
                        $script:pwdSecure = $null; $script:pwdPlain = $null
                        if ($tries -ge 3 -or -not (Read-YesNo '  Try a different password? (Y/N): ')) { $results[$n] = 'Failed'; break }
                        if (-not (Get-NewPassword)) { $results[$n] = 'Skipped - no password'; break }
                    }
                }
            }
        }

        # ---------------- 3. Computer name ----------------
        elseif ($n -eq 3) {
            $pendName = Get-PendingPcName
            $curName  = if ($newPcName) { $newPcName } elseif ($pendName) { $pendName } else { $env:COMPUTERNAME }
            Write-Host ('  Current name: {0}{1}' -f $curName, $(if ($newPcName -or $pendName) { '  (not applied yet)' } else { '' }))
            $why = Test-PcName $curName
            $go = $true
            if (-not $why) {
                Write-Ok 'The current name looks fine.'
                $go = Read-YesNo '  Rename it anyway? (Y/N): '
                if (-not $go) { $results[$n] = 'Already done' }
            } else { Write-Warn ('Needs renaming: ' + $why) }

            while ($go) {
                Write-Host ''
                Write-Host '  How do you want to name this PC?' -ForegroundColor White
                Write-Host '   1. Type the name myself'
                Write-Host ('   2. Build it from codes + the next free number (e.g. {0}HQ-IT-0004)' -f $(if ($NamePrefix) { "$NamePrefix-" } else { '' }))
                $mode = 'x'
                while ($mode -notin @('1', '2', '')) { $mode = ([string](Read-Host '  Choice (Enter = 2)')).Trim() }
                $cred = $null

                if ($mode -eq '1') {
                    $nn = ([string](Read-Host '  New computer name (Enter = skip)')).Trim().ToUpper()
                    if (-not $nn) { $results[$n] = 'Skipped'; break }
                    $bad = Test-NameValid $nn
                    if ($bad) { Write-Err $bad; continue }
                    if ($DomainName -and (Resolve-DnsName ("{0}.{1}" -f $nn, $DomainName) -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue)) {
                        Write-Warn ("A computer named '{0}' already exists on the network." -f $nn)
                        if (-not (Read-YesNo '  Use this name anyway? (Y/N): ')) { continue }
                    }
                    if ($onDomain) {
                        $cred = Get-DomainCred 'to rename this PC on the domain'
                        if (-not $cred) { Write-Warn 'No credentials entered - computer not renamed.'; $results[$n] = 'Skipped - no credentials'; break }
                    }
                } else {
                    Write-Host ''
                    $loc = Read-FromList 'Location:' $Locations ''
                    $dept = Read-FromList 'Department:' $Departments ''
                    $prefix = Get-NamePrefix $loc $dept
                    if (-not $prefix) { Write-Err 'Enter at least a prefix (S in the menu), a location or a department.'; continue }

                    $taken = @()
                    if ($DomainName) {
                        $cred = Get-DomainCred 'to check which names are already taken'
                        if (-not $cred) { Write-Warn 'No credentials entered - computer not renamed.'; $results[$n] = 'Skipped - no credentials'; break }
                        Write-Host ('  Checking the domain for existing {0}... names' -f $prefix) -NoNewline
                        $taken = Get-DomainComputerNames $prefix $cred
                        if ($null -eq $taken) {
                            Write-Host ' failed.' -ForegroundColor Red
                            Write-Err $script:adError
                            Write-Warn "Check the domain name, username and password, and that this PC's DNS is the domain controller's IP."
                            $script:domainCred = $null
                            if (Read-YesNo '  Try again? (Y/N): ') { continue }
                            $results[$n] = 'Failed - could not read the domain'; break
                        }
                        Write-Host (' {0} in use.' -f $taken.Count) -ForegroundColor Green
                    } else {
                        Write-Info 'No domain set - numbering starts at 1 and is not checked against a domain.'
                    }

                    $nn = New-PcName $loc $dept $taken
                    if (-not $nn) { Write-Err ("{0}... is too long for a computer name (max 15 characters) - use shorter codes." -f $prefix); continue }
                }
                Write-Host ''
                Write-Host ('  New computer name: {0}' -f $nn) -ForegroundColor Cyan
                if (-not (Read-YesNo '  Use this name? (Y = yes, N = choose again): ')) { continue }

                if ($onDomain) {
                    # Already on the domain: rename straight away with the domain account
                    try {
                        Rename-Computer -NewName $nn -DomainCredential $cred -Force -ErrorAction Stop -WarningAction SilentlyContinue
                        Write-Ok ("Computer renamed to '{0}' - takes effect after restart." -f $nn)
                        $results[$n] = "Done - $nn (restart required)"
                        $restartNeeded = $true
                    } catch {
                        Write-Err ('Failed: ' + $_.Exception.Message)
                        if ($_.Exception.Message -match 'already exists') { Write-Warn 'That name was just taken - picking again.'; continue }
                        $results[$n] = 'Failed'
                    }
                } else {
                    # Not on the domain yet: best done together with the join (one restart,
                    # and the computer is created in the domain with the correct name)
                    $newPcName = $nn
                    if ($queue.IndexOf(4, $qi) -ge 0) {
                        Write-Ok ("'{0}' will be applied together with the domain join (next item)." -f $nn)
                        $results[$n] = "Will rename to $nn with the join"
                    } elseif ($status[4][0] -ne 'BLOCKED' -and (Read-YesNo '  Join the domain now as well? Recommended - one restart for both (Y/N): ')) {
                        $queue.Add(4)
                        $results[$n] = "Will rename to $nn with the join"
                    } else {
                        $results[$n] = Invoke-LocalRename
                        if ($results[$n] -match '^Done') { $restartNeeded = $true }
                        $newPcName = $null
                    }
                }
                break
            }
        }

        # ---------------- 4. Join domain ----------------
        elseif ($n -eq 4) {
            if ($onDomain) {
                Write-Ok ("Already done - this PC is joined to {0}." -f $DomainName)
                $results[$n] = 'Already done'
            } elseif ($os.Caption -match 'Home') {
                Write-Err ("{0} cannot join a domain (needs Pro, Enterprise or Education)." -f $os.Caption)
                $results[$n] = 'Not possible - Windows Home'
            } else {
                if ($cs.PartOfDomain) { Write-Warn ("This PC is currently joined to {0}. Joining {1} will move it." -f $cs.Domain, $DomainName) }
                if (-not $newPcName -and (Test-PcName $env:COMPUTERNAME)) {
                    Write-Warn ("The computer name '{0}' needs renaming ({1}) - it will join with this name." -f $env:COMPUTERNAME, (Test-PcName $env:COMPUTERNAME))
                    if (Read-YesNo '  Choose a proper name first (item 3)? (Y/N): ') { $queue.Insert($qi, 4); $queue.Insert($qi, 3); $results[$n] = 'Moved after item 3'; continue }
                }

                Write-Host '  Looking for a domain controller...' -NoNewline
                $dc = Resolve-DnsName -Name ("_ldap._tcp.dc._msdcs.{0}" -f $DomainName) -Type SRV -DnsOnly -ErrorAction SilentlyContinue | Where-Object { $_.NameTarget }
                if ($dc) {
                    Write-Host (' found {0}' -f (($dc | Select-Object -First 1).NameTarget)) -ForegroundColor Green
                } else {
                    Write-Host ' NOT found' -ForegroundColor Red
                    $dns = @(Get-DnsClientServerAddress -AddressFamily IPv4 | Where-Object { $_.ServerAddresses } | ForEach-Object { $_.ServerAddresses } | Select-Object -Unique)
                    Write-Warn ("This PC's DNS must be the domain controller's IP. Current DNS: {0}" -f ($dns -join ', '))
                }

                $cred = Get-DomainCred 'to join this PC'
                if (-not $cred) {
                    Write-Warn 'No credentials entered - domain join skipped.'
                    $results[$n] = 'Skipped - no credentials'
                } else {
                    try {
                        Write-Host '  Joining domain...' -NoNewline
                        $joinArgs = @{ DomainName = $DomainName; Credential = $cred; Force = $true; ErrorAction = 'Stop' }
                        if ($newPcName) { $joinArgs.NewName = $newPcName; Write-Host (' (and renaming to {0})' -f $newPcName) -NoNewline }
                        Add-Computer @joinArgs -WarningAction SilentlyContinue
                        Write-Host ' done.' -ForegroundColor Green
                        $results[$n] = 'Done - restart required'
                        if ($newPcName) { $results[3] = "Done - $newPcName (restart required)"; $lastResult[3] = $results[3]; $newPcName = $null }
                        $restartNeeded = $true
                    } catch {
                        Write-Host ' failed.' -ForegroundColor Red
                        $msg = $_.Exception.Message
                        Write-Err $msg
                        if ($msg -match 'password|credential|logon failure|user name') { Write-Warn 'Check the username (DOMAIN\user) and password.'; $script:domainCred = $null }
                        elseif ($msg -match 'could not be contacted|not found|DNS') { Write-Warn "Set this PC's DNS to the domain controller's IP, then try again." }
                        elseif ($msg -match 'already exists') { Write-Warn 'This computer name already exists in the domain - run item 3 to pick another name.'; $newPcName = $null }
                        if ($newPcName) { Write-Info ("The name '{0}' is kept and will be used when you try the join again." -f $newPcName) }
                        $results[$n] = 'Failed'
                    }
                }
            }
        }

        $lastResult[$n] = $results[$n]
    }

    # ---------- Results of this run ----------
    Write-Header 'RESULT'
    foreach ($k in @($results.Keys | Sort-Object)) {
        $v = [string]$results[$k]
        $color = if ($v -match '^Done|^Already') { 'Green' } elseif ($v -match '^Failed|^Not possible') { 'Red' } elseif ($v -match '^Not needed|^Moved') { 'DarkGray' } else { 'Yellow' }
        Write-Host ('  {0}. {1,-42} ' -f $k, $StepNames[$k]) -NoNewline
        Write-Host $v -ForegroundColor $color
    }
    Write-Host ''
    Write-Host '  Press any key to return to the menu (Q there to quit)...' -ForegroundColor DarkGray
    [void][Console]::ReadKey($true)
}

# =====================================================================
# Finish
# =====================================================================
# A name was chosen but the domain join never happened: offer to apply it on its own
if ($newPcName) {
    Write-Host ''
    if (Read-YesNo ("  The new name '{0}' has not been applied (no domain join). Rename the PC now? (Y/N): " -f $newPcName)) {
        if ((Invoke-LocalRename) -match '^Done') { $restartNeeded = $true }
    }
}

# Sign-in reminder for domain PCs (avoids the "password incorrect" trap)
Get-State
if (($onDomain -or [string]$lastResult[4] -match '^Done') -and $acct) {
    Write-Host ''
    Write-Warn 'SIGN-IN TIP: on a domain PC, type the local account as:'
    Write-Host ('      .\{0}' -f $NewUserName) -ForegroundColor White
    Write-Warn 'Typing just the name signs in to the domain instead, and the password will be "incorrect".'
}

if ($restartNeeded) {
    Write-Host ''
    if (Read-YesNo '  A restart is needed to finish. Restart now? (Y/N): ') {
        Write-Host '  Restarting in 5 seconds...' -ForegroundColor Yellow
        Start-Sleep -Seconds 5
        Restart-Computer -Force
    } else {
        Write-Warn 'Remember to restart the PC to finish.'
    }
}

$script:pwdPlain = $null
'@

# ============================== MENU ENTRIES ===============================
$Tools = [ordered]@{

    '1' = @{
        Name = 'Microsoft Activation Scripts (MAS)'
        Run  = { irm https://get.activated.win | iex }
    }

    '2' = @{
        Name = 'System info'
        Run  = {
            $os   = Get-CimInstance Win32_OperatingSystem
            $cs   = Get-CimInstance Win32_ComputerSystem
            $cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
            $bios = Get-CimInstance Win32_BIOS
            $bad  = '^(To be filled|Default string|System Serial Number|Chassis Serial Number|0+|None|N/A)'
            $serial = $bios.SerialNumber
            if (-not $serial -or $serial -match $bad) {
                $alt = (Get-CimInstance Win32_SystemEnclosure).SerialNumber
                if ($alt -and $alt -notmatch $bad) { $serial = $alt } elseif (-not $serial) { $serial = 'Not available' }
            }
            [pscustomobject]@{
                Computer       = $env:COMPUTERNAME
                Manufacturer   = $cs.Manufacturer
                Model          = $cs.Model
                'Serial number'= $serial
                OS             = "$($os.Caption) ($($os.Version))"
                CPU            = $cpu.Name.Trim()
                'RAM GB'       = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
                Uptime         = '{0}d {1}h {2}m' -f ((Get-Date) - $os.LastBootUpTime).Days, ((Get-Date) - $os.LastBootUpTime).Hours, ((Get-Date) - $os.LastBootUpTime).Minutes
            } | Format-List
            Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' |
                Select-Object DeviceID,
                    @{n='Size GB';e={[math]::Round($_.Size/1GB,1)}},
                    @{n='Free GB';e={[math]::Round($_.FreeSpace/1GB,1)}} |
                Format-Table -AutoSize
        }
    }

    '3' = @{ Name = 'Windows 11 Quick Check';        Run = { Invoke-Tool $Code_Win11Check } }
    '4' = @{ Name = 'PC Speed-Up Cleaner';           Run = { Invoke-Tool $Code_SpeedUp } }
    '5' = @{ Name = 'Rename User and Join Domain';   Run = { Invoke-Tool $Code_JoinDomain } }

    '6' = @{
        Name = 'Flush DNS & reset network stack'
        Run  = {
            ipconfig /flushdns
            netsh winsock reset
            netsh int ip reset
            Write-Host 'Done. A restart is recommended.' -ForegroundColor Green
        }
    }

    # ======================== EVERYDAY IT SUPPORT ========================

    '7' = @{
        Name = 'Network diagnostics (IP, gateway, DNS, internet, domain)'
        Run  = {
            function Test-One([string]$Label, [string]$Target) {
                Write-Host ('  {0,-28}' -f $Label) -NoNewline
                if (-not $Target) { Write-Host 'skipped (none)' -ForegroundColor DarkGray; return }
                if (Test-Connection -ComputerName $Target -Count 2 -Quiet -ErrorAction SilentlyContinue) { Write-Host "OK ($Target)" -ForegroundColor Green }
                else { Write-Host "FAILED ($Target)" -ForegroundColor Red }
            }
            Write-Host "`n  NETWORK ADAPTERS (connected)" -ForegroundColor Cyan
            $cfg = @(Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' })
            $cfg | ForEach-Object {
                [pscustomobject]@{
                    Adapter = $_.InterfaceAlias
                    IPv4    = ($_.IPv4Address.IPAddress -join ', ')
                    Gateway = ($_.IPv4DefaultGateway.NextHop -join ', ')
                    DNS     = (($_.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) -join ', ')
                    MAC     = $_.NetAdapter.MacAddress
                    Speed   = $_.NetAdapter.LinkSpeed
                }
            } | Format-List | Out-Host

            $gw = ($cfg | Where-Object { $_.IPv4DefaultGateway } | Select-Object -First 1).IPv4DefaultGateway.NextHop
            Write-Host '  CONNECTIVITY TESTS' -ForegroundColor Cyan
            Test-One 'Default gateway' $gw
            Test-One 'Internet (8.8.8.8)' '8.8.8.8'
            Write-Host ('  {0,-28}' -f 'DNS lookup (microsoft.com)') -NoNewline
            try {
                $r = Resolve-DnsName microsoft.com -Type A -ErrorAction Stop | Where-Object { $_.IPAddress } | Select-Object -First 1
                Write-Host "OK ($($r.IPAddress))" -ForegroundColor Green
            } catch { Write-Host 'FAILED' -ForegroundColor Red }
            Write-Host ('  {0,-28}' -f 'Public IP') -NoNewline
            try { Write-Host (Invoke-RestMethod 'https://api.ipify.org' -TimeoutSec 6 -UseBasicParsing) -ForegroundColor Green }
            catch { Write-Host 'could not get' -ForegroundColor Yellow }

            $cs = Get-CimInstance Win32_ComputerSystem
            if ($cs.PartOfDomain) {
                Write-Host ('  {0,-28}' -f 'Domain controller') -NoNewline
                $dc = Resolve-DnsName "_ldap._tcp.dc._msdcs.$($cs.Domain)" -Type SRV -DnsOnly -ErrorAction SilentlyContinue | Where-Object { $_.NameTarget } | Select-Object -First 1
                if ($dc) { Write-Host "found ($($dc.NameTarget))" -ForegroundColor Green } else { Write-Host 'NOT found - check DNS settings' -ForegroundColor Red }
                Write-Host ('  {0,-28}' -f 'Trust with domain') -NoNewline
                if (Test-ComputerSecureChannel -ErrorAction SilentlyContinue) { Write-Host 'OK' -ForegroundColor Green }
                else { Write-Host 'BROKEN - repair or rejoin the domain' -ForegroundColor Red }
            }
            $wifi = @(netsh wlan show interfaces 2>$null | Select-String '^\s+(SSID|Signal|Radio type|Receive rate \(Mbps\))\s*:')
            if ($wifi.Count) {
                Write-Host "`n  WI-FI" -ForegroundColor Cyan
                $wifi | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
            }
        }
    }

    '8' = @{
        Name = 'Renew IP address (release / renew / flush DNS)'
        Run  = {
            Write-Host '  Releasing IP...' -ForegroundColor Yellow
            ipconfig /release | Out-Null
            Write-Host '  Renewing IP (can take up to a minute)...' -ForegroundColor Yellow
            ipconfig /renew | Out-Null
            ipconfig /flushdns | Out-Null
            ipconfig /registerdns | Out-Null
            Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' } | ForEach-Object {
                Write-Host ('  {0,-24} {1}' -f $_.InterfaceAlias, ($_.IPv4Address.IPAddress -join ', ')) -ForegroundColor Green
            }
        }
    }

    '9' = @{
        Name = 'Show saved Wi-Fi passwords'
        Run  = {
            $profiles = @(netsh wlan show profiles 2>$null | Select-String 'All User Profile\s*:\s*(.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value.Trim() })
            if (-not $profiles.Count) { Write-Host '  No saved Wi-Fi networks on this PC.' -ForegroundColor Yellow; return }
            for ($i = 0; $i -lt $profiles.Count; $i++) { Write-Host ('   {0,2}. {1}' -f ($i + 1), $profiles[$i]) }
            $n = 0
            $a = Read-Host '  Number of the network (Enter = all)'
            $pick = if ([int]::TryParse($a, [ref]$n) -and $n -ge 1 -and $n -le $profiles.Count) { @($profiles[$n - 1]) } else { $profiles }
            Write-Host ''
            foreach ($p in $pick) {
                $key = cmd /c "netsh wlan show profile name=`"$p`" key=clear" | Select-String 'Key Content\s*:\s*(.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value.Trim() }
                if (-not $key) { $key = '(open network or not stored)' }
                Write-Host ('  {0,-32} ' -f $p) -NoNewline
                Write-Host $key -ForegroundColor Green
            }
        }
    }

    '10' = @{
        Name = 'Printers: show queue / clear stuck jobs'
        Run  = {
            Write-Host "`n  PRINTERS" -ForegroundColor Cyan
            Get-Printer -ErrorAction SilentlyContinue |
                Select-Object Name, PrinterStatus, @{n='Jobs';e={ @(Get-PrintJob -PrinterName $_.Name -ErrorAction SilentlyContinue).Count }}, PortName |
                Format-Table -AutoSize | Out-Host
            if (Confirm-Action '  Clear ALL print jobs and restart the Print Spooler?') {
                Stop-Service Spooler -Force -ErrorAction SilentlyContinue
                Remove-Item "$env:SystemRoot\System32\spool\PRINTERS\*" -Force -Recurse -ErrorAction SilentlyContinue
                Start-Service Spooler
                Write-Host '  Print queue cleared and spooler restarted.' -ForegroundColor Green
            }
        }
    }

    '11' = @{
        Name = 'Reset Windows Update (when updates are stuck/failing)'
        Run  = {
            Write-Host '  Stops the update services, renames the update cache folders, then starts them again.' -ForegroundColor DarkGray
            if (-not (Confirm-Action '  Reset Windows Update components now?')) { return }
            $svcs = 'wuauserv', 'bits', 'cryptsvc', 'msiserver'
            foreach ($s in $svcs) { Write-Host "  Stopping $s..."; & sc.exe stop $s 2>&1 | Out-Null }
            Start-Sleep -Seconds 5
            $stamp = Get-Date -Format 'yyyyMMddHHmmss'
            foreach ($p in "$env:SystemRoot\SoftwareDistribution", "$env:SystemRoot\System32\catroot2") {
                if (Test-Path $p) {
                    try { Rename-Item $p ("{0}.old.{1}" -f (Split-Path $p -Leaf), $stamp) -ErrorAction Stop; Write-Host "  Renamed $p" -ForegroundColor Green }
                    catch { Write-Host "  Could not rename $p (in use) - restart the PC and try again." -ForegroundColor Yellow }
                }
            }
            foreach ($s in $svcs) { Start-Service $s -ErrorAction SilentlyContinue }
            Write-Host '  Done. Open Settings > Windows Update and check for updates.' -ForegroundColor Green
        }
    }

    '12' = @{
        Name = 'Installed software (search / export to CSV)'
        Run  = {
            $apps = @(Get-InstalledApps)
            $f = Read-Host '  Filter by name (Enter = show all)'
            if ($f) { $apps = @($apps | Where-Object { $_.Name -like "*$f*" }) }
            $apps | Format-Table -AutoSize | Out-Host
            Write-Host ('  {0} program(s).' -f $apps.Count)
            if ($apps.Count -and (Confirm-Action '  Save this list to C:\ITSupport?')) {
                $file = Join-Path (Get-ReportDir) ('Software_{0}_{1:yyyyMMdd_HHmm}.csv' -f $env:COMPUTERNAME, (Get-Date))
                $apps | Export-Csv $file -NoTypeInformation
                Write-Host "  Saved: $file" -ForegroundColor Green
            }
        }
    }

    '13' = @{
        Name = 'Disk & battery health'
        Run  = {
            Write-Host "`n  PHYSICAL DISKS" -ForegroundColor Cyan
            $pds = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
            $pds | Select-Object FriendlyName, MediaType, @{n='Size GB';e={[math]::Round($_.Size / 1GB)}}, HealthStatus, OperationalStatus |
                Format-Table -AutoSize | Out-Host
            $rel = foreach ($d in $pds) {
                $r = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
                if ($r) { [pscustomobject]@{ Disk = $d.FriendlyName; 'Temp C' = $r.Temperature; 'Wear %' = $r.Wear; 'Read errors' = $r.ReadErrorsTotal; 'Power-on hours' = $r.PowerOnHours } }
            }
            if ($rel) { $rel | Format-Table -AutoSize | Out-Host }

            Write-Host '  DRIVE SPACE' -ForegroundColor Cyan
            Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
                $pct = if ($_.Size) { [math]::Round($_.FreeSpace * 100 / $_.Size) } else { 0 }
                $c = if ($pct -lt 10) { 'Red' } elseif ($pct -lt 20) { 'Yellow' } else { 'Green' }
                Write-Host ('  {0}  {1,8:N1} GB free of {2,8:N1} GB  ({3}% free)' -f $_.DeviceID, ($_.FreeSpace / 1GB), ($_.Size / 1GB), $pct) -ForegroundColor $c
            }

            $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($bat) {
                Write-Host "`n  BATTERY" -ForegroundColor Cyan
                Write-Host ('  Charge now     : {0}%' -f $bat.EstimatedChargeRemaining)
                $full   = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1).FullChargedCapacity
                $design = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1).DesignedCapacity
                if ($full -and $design) {
                    $h = [math]::Round($full * 100 / $design)
                    $c = if ($h -lt 50) { 'Red' } elseif ($h -lt 75) { 'Yellow' } else { 'Green' }
                    Write-Host ('  Battery health : {0}% of original capacity' -f $h) -ForegroundColor $c
                }
                if (Confirm-Action '  Create a detailed battery report (HTML) in C:\ITSupport?') {
                    $file = Join-Path (Get-ReportDir) ('Battery_{0}_{1:yyyyMMdd_HHmm}.html' -f $env:COMPUTERNAME, (Get-Date))
                    powercfg /batteryreport /output "$file" | Out-Null
                    Write-Host "  Saved: $file" -ForegroundColor Green
                    Start-Process $file
                }
            } else { Write-Host "`n  No battery (desktop PC)." -ForegroundColor DarkGray }
        }
    }

    '14' = @{
        Name = 'Recent crashes, blue screens & errors'
        Run  = {
            $since = (Get-Date).AddDays(-7)
            Write-Host "`n  UNEXPECTED SHUTDOWNS / BLUE SCREENS (last 7 days)" -ForegroundColor Cyan
            $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41, 1001, 6008; StartTime = $since } -ErrorAction SilentlyContinue)
            if ($ev.Count) {
                $ev | Select-Object TimeCreated, @{n='What';e={ switch ($_.Id) { 41 {'Lost power / forced restart'} 6008 {'Unexpected shutdown'} 1001 {'Blue screen (BugCheck)'} } }} |
                    Format-Table -AutoSize | Out-Host
            } else { Write-Host '  None.' -ForegroundColor Green }

            Write-Host "`n  PROGRAM CRASHES (last 7 days)" -ForegroundColor Cyan
            $cr = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since } -ErrorAction SilentlyContinue)
            if ($cr.Count) {
                $cr | ForEach-Object { [string]$_.Properties[0].Value } | Group-Object | Sort-Object Count -Descending |
                    Select-Object -First 10 Count, @{n='Program';e={$_.Name}} | Format-Table -AutoSize | Out-Host
            } else { Write-Host '  None.' -ForegroundColor Green }

            Write-Host "`n  TOP SYSTEM ERRORS (last 24 hours)" -ForegroundColor Cyan
            $er = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Level = 1, 2; StartTime = (Get-Date).AddDays(-1) } -ErrorAction SilentlyContinue)
            if ($er.Count) {
                $er | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 8 Count, @{n='Source';e={$_.Name}},
                    @{n='Latest message';e={ $m = ([string]$_.Group[0].Message) -replace '\s+', ' '; if ($m.Length -gt 80) { $m.Substring(0, 80) + '...' } else { $m } }} |
                    Format-Table -AutoSize -Wrap | Out-Host
            } else { Write-Host '  None.' -ForegroundColor Green }
            Write-Host ('  Last boot: {0}' -f (Get-CimInstance Win32_OperatingSystem).LastBootUpTime)
        }
    }

    '15' = @{
        Name = 'Group Policy update (gpupdate /force)'
        Run  = {
            Write-Host '  Refreshing Group Policy (can take a minute)...' -ForegroundColor Yellow
            gpupdate /force | Out-Host
            Write-Host '  APPLIED COMPUTER POLICIES' -ForegroundColor Cyan
            gpresult /r /scope computer 2>$null | Select-String -Pattern 'Applied Group Policy Objects' -Context 0, 12 | Out-Host
        }
    }

    '16' = @{
        Name = 'Remote Desktop: turn on / off'
        Run  = {
            $k  = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
            $on = (Get-ItemProperty $k).fDenyTSConnections -eq 0
            Write-Host ('  Remote Desktop is currently: {0}' -f $(if ($on) { 'ON' } else { 'OFF' })) -ForegroundColor $(if ($on) { 'Green' } else { 'Yellow' })
            if ((Get-CimInstance Win32_OperatingSystem).Caption -match 'Home') {
                Write-Host '  Windows Home cannot accept Remote Desktop connections.' -ForegroundColor Yellow; return
            }
            if ($on) {
                if (Confirm-Action '  Turn Remote Desktop OFF?') {
                    Set-ItemProperty $k -Name fDenyTSConnections -Value 1
                    Disable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue
                    Write-Host '  Remote Desktop turned off.' -ForegroundColor Green
                }
            } elseif (Confirm-Action '  Turn Remote Desktop ON (secure sign-in required)?') {
                Set-ItemProperty $k -Name fDenyTSConnections -Value 0
                Set-ItemProperty "$k\WinStations\RDP-Tcp" -Name UserAuthentication -Value 1
                Enable-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue
                $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1).IPAddress
                Write-Host "  Remote Desktop turned on. Connect to: $env:COMPUTERNAME  ($ip)" -ForegroundColor Green
            }
        }
    }

    '17' = @{
        Name = 'Fix clock / time sync'
        Run  = {
            w32tm /query /status 2>$null | Select-String 'Source|Last Successful' | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
            Write-Host ('  PC time now: {0}' -f (Get-Date))
            if (Confirm-Action '  Resync the clock now?') {
                Start-Service w32time -ErrorAction SilentlyContinue
                if (-not (Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
                    w32tm /config /manualpeerlist:"time.windows.com,0x9" /syncfromflags:manual /update | Out-Null
                }
                w32tm /resync /force | Out-Host
                Write-Host ('  PC time now: {0}' -f (Get-Date)) -ForegroundColor Green
            }
        }
    }

    '18' = @{
        Name = 'Restart Explorer (frozen taskbar / Start menu)'
        Run  = {
            Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 3
            if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
            Write-Host '  Explorer restarted.' -ForegroundColor Green
        }
    }

    '19' = @{
        Name = 'Local users & administrators'
        Run  = {
            Write-Host "`n  LOCAL ACCOUNTS" -ForegroundColor Cyan
            Get-LocalUser | Select-Object Name, Enabled, @{n='Last logon';e={$_.LastLogon}}, @{n='Password last set';e={$_.PasswordLastSet}} |
                Format-Table -AutoSize | Out-Host
            Write-Host '  ADMINISTRATORS GROUP' -ForegroundColor Cyan
            try { Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Select-Object Name, ObjectClass, PrincipalSource | Format-Table -AutoSize | Out-Host }
            catch { net localgroup administrators | Out-Host }
            Write-Host ('  Signed-in user: {0}' -f (Get-CimInstance Win32_ComputerSystem).UserName)
        }
    }

    '20' = @{
        Name = 'Save full PC report for a ticket (C:\ITSupport)'
        Run  = {
            Write-Host '  Collecting information (about 30 seconds)...' -ForegroundColor Yellow
            $file = Join-Path (Get-ReportDir) ('PCReport_{0}_{1:yyyyMMdd_HHmm}.txt' -f $env:COMPUTERNAME, (Get-Date))
            $os = Get-CimInstance Win32_OperatingSystem; $cs = Get-CimInstance Win32_ComputerSystem
            $bios = Get-CimInstance Win32_BIOS; $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
            $serial = $bios.SerialNumber
            if (-not $serial -or $serial -match '^(To be filled|Default string|System Serial Number|0+|None)') { $serial = (Get-CimInstance Win32_SystemEnclosure).SerialNumber }
            & {
                "PC REPORT  -  $env:COMPUTERNAME  -  $(Get-Date)"
                '=' * 70
                [pscustomobject]@{
                    Computer = $env:COMPUTERNAME; 'Signed-in user' = $cs.UserName; Domain = $cs.Domain
                    Manufacturer = $cs.Manufacturer; Model = $cs.Model; 'Serial number' = $serial
                    BIOS = $bios.SMBIOSBIOSVersion; OS = "$($os.Caption) ($($os.Version))"
                    CPU = $cpu.Name.Trim(); 'RAM GB' = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1); 'Last boot' = $os.LastBootUpTime
                } | Format-List
                '--- DRIVES ---'
                Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID, @{n='Size GB';e={[math]::Round($_.Size / 1GB, 1)}}, @{n='Free GB';e={[math]::Round($_.FreeSpace / 1GB, 1)}} | Format-Table -AutoSize
                '--- DISK HEALTH ---'
                Get-PhysicalDisk -ErrorAction SilentlyContinue | Select-Object FriendlyName, MediaType, HealthStatus | Format-Table -AutoSize
                '--- NETWORK ---'
                ipconfig /all
                '--- PRINTERS ---'
                Get-Printer -ErrorAction SilentlyContinue | Select-Object Name, DriverName, PortName | Format-Table -AutoSize
                '--- RECENT UPDATES ---'
                Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending | Select-Object -First 15 HotFixID, Description, InstalledOn | Format-Table -AutoSize
                '--- INSTALLED SOFTWARE ---'
                Get-InstalledApps | Format-Table -AutoSize
            } | Out-File -FilePath $file -Width 250 -Encoding UTF8
            Write-Host "  Saved: $file" -ForegroundColor Green
            Start-Process notepad.exe $file
        }
    }

    '21' = @{
        Name = 'Install common apps (winget)'
        Run  = {
            if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
                Write-Host '  winget is not available on this PC. Install or update "App Installer" from the Microsoft Store, then try again.' -ForegroundColor Yellow; return
            }
            $catalog = @(
                @('Google Chrome', 'Google.Chrome'), @('Mozilla Firefox', 'Mozilla.Firefox'), @('7-Zip', '7zip.7zip'),
                @('Adobe Acrobat Reader', 'Adobe.Acrobat.Reader.64-bit'), @('VLC media player', 'VideoLAN.VLC'), @('Notepad++', 'Notepad++.Notepad++'),
                @('AnyDesk', 'AnyDesk.AnyDesk'), @('TeamViewer', 'TeamViewer.TeamViewer'), @('Zoom', 'Zoom.Zoom'),
                @('Microsoft Teams', 'Microsoft.Teams'), @('Java Runtime (JRE)', 'Oracle.JavaRuntimeEnvironment'), @('WinRAR', 'RARLab.WinRAR')
            )
            for ($i = 0; $i -lt $catalog.Count; $i += 2) {
                $line = '   {0,2}. {1,-24}' -f ($i + 1), $catalog[$i][0]
                if ($i + 1 -lt $catalog.Count) { $line += '   {0,2}. {1}' -f ($i + 2), $catalog[$i + 1][0] }
                Write-Host $line
            }
            Write-Host '  Type numbers (e.g. 1,3,4), or a program name to search for anything else. Enter = cancel.' -ForegroundColor White
            $a = ([string](Read-Host '  Your choice')).Trim()
            if (-not $a) { return }
            $ids = @()
            if ($a -match '^[\d,\s]+$') {
                foreach ($p in ($a -split '[,\s]+' | Where-Object { $_ })) {
                    $k = [int]$p
                    if ($k -ge 1 -and $k -le $catalog.Count) { $ids += , $catalog[$k - 1] }
                }
            } else {
                winget search --name "$a" --accept-source-agreements | Out-Host
                $id = ([string](Read-Host '  Type the Id to install (from the Id column, Enter = cancel)')).Trim()
                if ($id) { $ids += , @($id, $id) }
            }
            foreach ($app in $ids) {
                Write-Host ("`n  Installing {0}..." -f $app[0]) -ForegroundColor Yellow
                winget install --id $app[1] -e --silent --accept-package-agreements --accept-source-agreements
                if ($LASTEXITCODE -eq 0) { Write-Host ('  {0}: installed.' -f $app[0]) -ForegroundColor Green; Write-Log ('Installed ' + $app[1]) }
                else { Write-Host ('  {0}: not installed (code {1}) - it may already be installed.' -f $app[0], $LASTEXITCODE) -ForegroundColor Yellow }
            }
        }
    }

    '22' = @{
        Name = 'BitLocker status & recovery key'
        Run  = {
            $vols = @(Get-BitLockerVolume -ErrorAction SilentlyContinue)
            if (-not $vols.Count) { Write-Host '  BitLocker tools not available here (e.g. Windows Home). Showing basic status:' -ForegroundColor Yellow; manage-bde -status | Out-Host; return }
            foreach ($v in $vols) {
                $c = if ($v.ProtectionStatus -eq 'On') { 'Green' } else { 'Yellow' }
                Write-Host ("`n  {0}  {1}, {2}% encrypted, protection {3}" -f $v.MountPoint, $v.VolumeStatus, $v.EncryptionPercentage, $v.ProtectionStatus) -ForegroundColor $c
                foreach ($k in @($v.KeyProtector | Where-Object { $_.KeyProtectorType -eq 'RecoveryPassword' })) {
                    Write-Host ('     Key ID       : {0}' -f $k.KeyProtectorId)
                    Write-Host ('     Recovery key : {0}' -f $k.RecoveryPassword) -ForegroundColor Green
                }
            }
            $os = $vols | Where-Object { $_.MountPoint -eq $env:SystemDrive } | Select-Object -First 1
            $rp = @($os.KeyProtector | Where-Object { $_.KeyProtectorType -eq 'RecoveryPassword' })
            if ($os -and $rp.Count -and (Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
                if (Confirm-Action ("`n  Back up the {0} recovery key to Active Directory?" -f $env:SystemDrive)) {
                    try { Backup-BitLockerKeyProtector -MountPoint $env:SystemDrive -KeyProtectorId $rp[0].KeyProtectorId -ErrorAction Stop | Out-Null; Write-Host '  Backed up to AD.' -ForegroundColor Green; Write-Log 'BitLocker key backed up to AD' }
                    catch { Write-Host ('  Backup failed: ' + $_.Exception.Message) -ForegroundColor Red }
                }
            }
        }
    }

    '23' = @{
        Name = 'Office / Outlook repair'
        Run  = {
            Write-Host '   1. Quick repair Office (offline, a few minutes)'
            Write-Host '   2. Online repair Office (reinstalls Office, needs internet, 30+ minutes)'
            Write-Host '   3. Open Outlook in safe mode (no add-ins)'
            Write-Host '   4. Open Mail settings (add a new Outlook profile)'
            $c = ([string](Read-Host '  Choice (Enter = cancel)')).Trim()
            if ($c -in @('1', '2')) {
                $exe = "$env:CommonProgramFiles\Microsoft Shared\ClickToRun\OfficeClickToRun.exe"
                if (-not (Test-Path $exe)) { Write-Host '  Microsoft 365 / Click-to-Run Office was not found on this PC.' -ForegroundColor Yellow; return }
                $cfg = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue
                $plat = if ($cfg.Platform) { $cfg.Platform } else { 'x64' }
                $cult = if ($cfg.ClientCulture) { $cfg.ClientCulture } else { 'en-us' }
                $type = if ($c -eq '1') { 'QuickRepair' } else { 'FullRepair' }
                Write-Host '  Office apps will be closed. Starting repair...' -ForegroundColor Yellow
                Start-Process $exe -ArgumentList "scenario=Repair platform=$plat culture=$cult forceappshutdown=True RepairType=$type DisplayLevel=True"
                Write-Log "Office $type started"
            } elseif ($c -eq '3') {
                Start-Process outlook.exe -ArgumentList '/safe' -ErrorAction SilentlyContinue
                Write-Host '  If Outlook works in safe mode, an add-in is the problem (File > Options > Add-ins).' -ForegroundColor DarkGray
            } elseif ($c -eq '4') {
                Get-Process outlook -ErrorAction SilentlyContinue | Stop-Process -Force
                Start-Process control.exe -ArgumentList 'mlcfg32.cpl'
                Write-Host '  In the Mail window: Show Profiles > Add, then set "Always use this profile" to the new one.' -ForegroundColor DarkGray
            }
        }
    }

    '24' = @{
        Name = 'Clear Teams / OneDrive cache (sign-in & sync problems)'
        Run  = {
            $u = Get-SignedInUser
            if (-not $u -or -not $u.Profile) { Write-Host '  Could not find the signed-in user.' -ForegroundColor Yellow; return }
            Write-Host ('  Signed-in user: {0}' -f $u.Name)
            if (Confirm-Action '  Close Teams and clear its cache?') {
                Get-Process ms-teams, Teams -ErrorAction SilentlyContinue | Stop-Process -Force
                Start-Sleep -Seconds 2
                $paths = (Join-Path $u.Profile 'AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams'),
                         (Join-Path $u.Profile 'AppData\Roaming\Microsoft\Teams')
                foreach ($p in $paths) { if (Test-Path $p) { Remove-Item "$p\*" -Recurse -Force -ErrorAction SilentlyContinue; Write-Host "  Cleared $p" -ForegroundColor Green } }
                Write-Host '  Done - open Teams again (first start is slower).' -ForegroundColor Green
                Write-Log 'Teams cache cleared'
            }
            if (Confirm-Action '  Reset OneDrive (re-syncs, files are kept)?') {
                $od = Join-Path $u.Profile 'AppData\Local\Microsoft\OneDrive\onedrive.exe'
                if (-not (Test-Path $od)) { $od = "$env:ProgramFiles\Microsoft OneDrive\onedrive.exe" }
                if (-not (Test-Path $od)) { Write-Host '  OneDrive not found.' -ForegroundColor Yellow }
                elseif ($u.IsMe) { Start-Process $od -ArgumentList '/reset'; Write-Host '  OneDrive is resetting - it restarts by itself in a few minutes.' -ForegroundColor Green; Write-Log 'OneDrive reset' }
                else { Write-Host ('  Ask the user to press Win+R and run:  "{0}" /reset' -f $od) -ForegroundColor Yellow }
            }
        }
    }

    '25' = @{
        Name = 'Map a network drive / add a network printer'
        Run  = {
            Write-Host '   1. Map a network drive (for the signed-in user)'
            Write-Host '   2. Add a shared printer (\\server\printer) for all users'
            Write-Host '   3. Add a printer by IP address'
            $c = ([string](Read-Host '  Choice (Enter = cancel)')).Trim()
            if ($c -eq '1') {
                $u = Get-SignedInUser
                if (-not $u) { Write-Host '  Could not find the signed-in user.' -ForegroundColor Yellow; return }
                $path = ([string](Read-Host '  Share path, e.g. \\fileserver\shared')).Trim()
                if ($path -notmatch '^\\\\[^\\]+\\.+') { Write-Host '  That is not a \\server\share path.' -ForegroundColor Yellow; return }
                $letter = ([string](Read-Host '  Drive letter, e.g. S')).Trim().TrimEnd(':').ToUpper()
                if ($letter -notmatch '^[D-Z]$') { Write-Host '  Use one letter from D to Z.' -ForegroundColor Yellow; return }
                if (-not (Test-Path $path -ErrorAction SilentlyContinue)) { Write-Host '  Warning: this PC cannot reach that share right now.' -ForegroundColor Yellow }
                $key = "Registry::HKEY_USERS\$($u.SID)\Network\$letter"
                if (-not (Test-Path "Registry::HKEY_USERS\$($u.SID)")) { Write-Host '  The user''s settings are not loaded - ask them to sign in first.' -ForegroundColor Yellow; return }
                New-Item -Path $key -Force | Out-Null
                Set-ItemProperty $key -Name RemotePath -Value $path
                Set-ItemProperty $key -Name UserName -Value ''
                Set-ItemProperty $key -Name ProviderName -Value 'Microsoft Windows Network'
                Set-ItemProperty $key -Name ProviderType -Value 0x20000 -Type DWord
                Set-ItemProperty $key -Name ConnectionType -Value 1 -Type DWord
                Set-ItemProperty $key -Name DeferFlags -Value 4 -Type DWord
                if ($u.IsMe) { cmd /c "net use ${letter}: `"$path`" /persistent:yes" 2>&1 | Out-Null }
                Write-Host ('  {0}: -> {1} saved for {2}. It appears after the user signs out and back in.' -f $letter, $path, $u.Name) -ForegroundColor Green
                Write-Log "Mapped ${letter}: to $path for $($u.Name)"
            } elseif ($c -eq '2') {
                $q = ([string](Read-Host '  Printer path, e.g. \\printserver\HP-Floor2')).Trim()
                if ($q -notmatch '^\\\\[^\\]+\\.+') { Write-Host '  That is not a \\server\printer path.' -ForegroundColor Yellow; return }
                cmd /c "rundll32 printui.dll,PrintUIEntry /ga /n`"$q`""
                Start-Sleep -Seconds 3
                Restart-Service Spooler -Force -ErrorAction SilentlyContinue
                Write-Host ('  {0} added for all users (shows at their next sign-in).' -f $q) -ForegroundColor Green
                Write-Log "Added shared printer $q"
            } elseif ($c -eq '3') {
                $ip = ([string](Read-Host '  Printer IP address')).Trim()
                if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { Write-Host '  That is not an IP address.' -ForegroundColor Yellow; return }
                if (-not (Test-Connection $ip -Count 1 -Quiet -ErrorAction SilentlyContinue)) { Write-Host '  Warning: the printer does not answer ping.' -ForegroundColor Yellow }
                $drivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue | Sort-Object Name)
                for ($i = 0; $i -lt $drivers.Count; $i++) { Write-Host ('   {0,2}. {1}' -f ($i + 1), $drivers[$i].Name) }
                Write-Host '  (Install the printer maker''s driver first if it is not listed.)' -ForegroundColor DarkGray
                $n = 0; $a = Read-Host '  Driver number'
                if (-not ([int]::TryParse($a, [ref]$n) -and $n -ge 1 -and $n -le $drivers.Count)) { Write-Host '  Cancelled.' -ForegroundColor Yellow; return }
                $name = ([string](Read-Host '  Name to show for this printer')).Trim()
                if (-not $name) { $name = "Printer $ip" }
                $port = "IP_$ip"
                if (-not (Get-PrinterPort -Name $port -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $port -PrinterHostAddress $ip }
                try { Add-Printer -Name $name -DriverName $drivers[$n - 1].Name -PortName $port -ErrorAction Stop; Write-Host "  Printer '$name' added." -ForegroundColor Green; Write-Log "Added IP printer $name ($ip)" }
                catch { Write-Host ('  Failed: ' + $_.Exception.Message) -ForegroundColor Red }
            }
        }
    }

    '26' = @{
        Name = 'New PC setup (guided: name/domain, apps, policy, report)'
        Run  = {
            $steps = @(
                @('5',  'Rename user, computer name and join domain'),
                @('21', 'Install common apps'),
                @('15', 'Group Policy update'),
                @('16', 'Remote Desktop on/off'),
                @('20', 'Save PC report for the records')
            )
            foreach ($s in $steps) {
                Write-Host ''
                if (Confirm-Action ("  Next: {0}. Run it?" -f $s[1])) {
                    Write-Log ('New PC setup: ' + $Tools[$s[0]].Name)
                    try { & $Tools[$s[0]].Run } catch { Write-Host ('  Error: ' + $_.Exception.Message) -ForegroundColor Red }
                }
            }
            Write-Host "`n  New PC setup finished. Restart the PC if any step asked for it." -ForegroundColor Green
        }
    }
}

do {
    Clear-Host
    Write-Host '==============================' -ForegroundColor Cyan
    Write-Host '           MAIN MENU          ' -ForegroundColor Cyan
    Write-Host '==============================' -ForegroundColor Cyan
    Write-Host ('  Menu version {0}' -f $MenuVersion) -ForegroundColor DarkGray
    foreach ($k in $Tools.Keys) {
        if ($k -eq '7') { Write-Host ' ---------- Everyday IT support ----------' -ForegroundColor DarkGray }
        Write-Host (" [{0,2}] {1}" -f $k, $Tools[$k].Name)
    }
    Write-Host ' [ Q] Quit'
    Write-Host
    $choice = ([string](Read-Host 'Select an option')).Trim().ToUpper()

    if ($choice -eq 'Q') { break }
    if ($Tools.Contains($choice)) {
        Write-Log ('Ran: ' + $Tools[$choice].Name)
        try { & $Tools[$choice].Run }
        catch { Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red }
        Wait-Menu
    } else {
        Write-Host 'Invalid choice.' -ForegroundColor Yellow
        Start-Sleep -Seconds 1
    }
} while ($true)
