# ===========================================================================
#  loader.ps1  -  public entry point
#  Run with:  irm jayminai.github.io/tools | iex
#
#  This file is public and contains NO secrets. The real menu lives in
#  payload.txt, AES-256 encrypted. Without the password it cannot be read.
# ===========================================================================

$ErrorActionPreference = 'Stop'

# ---- EDIT THESE TWO LINES -------------------------------------------------
$LoaderUrl  = 'https://jayminai.github.io/tools/'
$PayloadUrl = 'https://raw.githubusercontent.com/Jayminai/tools/main/payload.txt'
# ---------------------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# ---- Re-launch as Administrator if needed ---------------------------------
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Requesting administrator rights...' -ForegroundColor Yellow
    $cmd = "irm '$LoaderUrl' | iex"
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -Command `"$cmd`""
    return
}

function Get-Slice([byte[]]$Data, [int]$Start, [int]$Length) {
    $out = New-Object byte[] $Length
    [Array]::Copy($Data, $Start, $out, 0, $Length)
    return ,$out
}

function Unprotect-Payload([string]$Base64, [string]$Password) {
    # Layout: salt(16) | iv(16) | ciphertext | hmac(32)
    $all  = [Convert]::FromBase64String($Base64.Trim())
    $salt = Get-Slice $all 0 16
    $iv   = Get-Slice $all 16 16
    $ct   = Get-Slice $all 32 ($all.Length - 64)
    $mac  = Get-Slice $all ($all.Length - 32) 32

    $kdf = New-Object Security.Cryptography.Rfc2898DeriveBytes($Password, $salt, 200000, [Security.Cryptography.HashAlgorithmName]::SHA256)
    $keys   = $kdf.GetBytes(64)
    $encKey = Get-Slice $keys 0 32
    $macKey = Get-Slice $keys 32 32

    $hmac  = New-Object Security.Cryptography.HMACSHA256 -ArgumentList (,$macKey)
    $check = $hmac.ComputeHash((Get-Slice $all 0 ($all.Length - 32)))
    $diff = 0
    for ($i = 0; $i -lt 32; $i++) { $diff = $diff -bor ($check[$i] -bxor $mac[$i]) }
    if ($diff -ne 0) { return $null }   # wrong password (or tampered file)

    $aes = [Security.Cryptography.Aes]::Create()
    $aes.Key = $encKey; $aes.IV = $iv
    $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'
    $plain = $aes.CreateDecryptor().TransformFinalBlock($ct, 0, $ct.Length)
    if ($plain.Length -gt 2 -and $plain[0] -eq 0x1f -and $plain[1] -eq 0x8b) {   # gzip-compressed menu
        $in  = New-Object IO.MemoryStream(,$plain)
        $gz  = New-Object IO.Compression.GZipStream($in, [IO.Compression.CompressionMode]::Decompress)
        $out = New-Object IO.MemoryStream
        $gz.CopyTo($out); $gz.Dispose()
        $plain = $out.ToArray()
    }
    return [Text.Encoding]::UTF8.GetString($plain)
}

Clear-Host
Write-Host '==============================' -ForegroundColor Cyan
Write-Host '     Private Script Launcher  ' -ForegroundColor Cyan
Write-Host '==============================' -ForegroundColor Cyan

try {
    $payload = Invoke-RestMethod "$($PayloadUrl)?t=$(Get-Random)" -UseBasicParsing
} catch {
    Write-Host "Could not download payload: $($_.Exception.Message)" -ForegroundColor Red
    return
}

$menu = $null
for ($try = 1; $try -le 3 -and -not $menu; $try++) {
    $secure = Read-Host 'Password' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

    $menu = Unprotect-Payload $payload $pw
    Remove-Variable pw -ErrorAction SilentlyContinue
    if (-not $menu) { Write-Host "Wrong password ($try/3)" -ForegroundColor Red }
}

if (-not $menu) { Write-Host 'Access denied.' -ForegroundColor Red; return }

& ([scriptblock]::Create($menu))
