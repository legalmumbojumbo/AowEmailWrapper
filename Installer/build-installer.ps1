# Publishes the wrapper (framework-dependent, 64-bit) and builds the Inno Setup installer.
# Requires the .NET 8 SDK and Inno Setup 6 (https://jrsoftware.org/isinfo.php).
# Output: publish\AowEmailWrapper-<version>-setup.exe
#
# -Sign also Authenticode-signs the files this solution builds, before they are packed, and then
# the installer. It runs only on the maintainer's computer, with Azure Trusted Signing through
# SignTool; the sign-in is the Azure CLI's and is never stored here. It needs:
#   AOW_SIGN_DLIB      path of Azure.CodeSigning.Dlib.dll
#   AOW_SIGN_METADATA  path of the signing metadata.json (endpoint, account, certificate profile)
#   AOW_SIGNTOOL       optional path of signtool.exe (default: the newest x64 one in the Windows SDK)

param([switch]$Sign)

$ErrorActionPreference = "Stop"

# The files built from this repository's own projects. Everything else in the publish folder comes
# from NuGet and is left as its author shipped it.
$ownFiles = @(
    "AowEmailWrapper.exe",
    "AowEmailWrapper.dll",
    "EricDaugherty.CSES.dll",
    "FlimFlan.IconEncoder.dll",
    "Mozilla.Autoconfig.dll",
    "zlib.net.dll"
)

function Find-SignTool {
    if ($env:AOW_SIGNTOOL) { return $env:AOW_SIGNTOOL }
    $kits = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
    $found = Get-ChildItem $kits -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d+(\.\d+)+$' } |
        Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName "x64\signtool.exe" } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $found) { throw "signtool.exe not found. Install the Windows SDK or set AOW_SIGNTOOL." }
    return $found
}

function Invoke-Sign([string[]]$files) {
    foreach ($file in $files) {
        if (-not (Test-Path $file)) { throw "Nothing to sign at $file" }
    }
    # The timestamp is what keeps a signature valid after its short-lived certificate expires
    & $script:signTool sign /fd SHA256 /tr http://timestamp.acs.microsoft.com /td SHA256 `
        /dlib $env:AOW_SIGN_DLIB /dmdf $env:AOW_SIGN_METADATA @files
    if ($LASTEXITCODE -ne 0) { throw "signtool failed with exit code $LASTEXITCODE" }
    foreach ($file in $files) {
        $signature = Get-AuthenticodeSignature $file
        if ($signature.Status -ne "Valid" -or -not $signature.TimeStamperCertificate) {
            throw "$file is not validly signed and timestamped ($($signature.Status))"
        }
        Write-Host ("Signed {0} as {1}" -f (Split-Path $file -Leaf), $signature.SignerCertificate.Subject)
    }
}

if ($Sign) {
    foreach ($name in "AOW_SIGN_DLIB", "AOW_SIGN_METADATA") {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not $value -or -not (Test-Path $value)) { throw "Set $name to an existing file to sign" }
    }
    $signTool = Find-SignTool
    # Without the Azure CLI on PATH the signing library waits for a browser sign-in and seems to hang
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        $azure = "$env:ProgramFiles\Microsoft SDKs\Azure\CLI2\wbin"
        if (-not (Test-Path (Join-Path $azure "az.cmd"))) { throw "The Azure CLI (az) is not installed" }
        $env:PATH = "$env:PATH;$azure"
    }
    az account show --output none 2>$null
    if ($LASTEXITCODE -ne 0) { throw "The Azure CLI is not signed in. Run az login, then try again." }
}

$root = Split-Path $PSScriptRoot -Parent
$project = Join-Path $root "Projects\AowEmailWrapper\AowEmailWrapper.csproj"
$publishDir = Join-Path $root "publish\win-x64"

# Version comes from the project file so the installer and the About page agree
$version = ([xml](Get-Content $project)).Project.PropertyGroup.Version | Where-Object { $_ } | Select-Object -First 1
if (-not $version) { throw "No <Version> found in $project" }

Write-Host "Publishing version $version to $publishDir"
if (Test-Path $publishDir) { Remove-Item $publishDir -Recurse -Force }
dotnet publish $project -c Release -r win-x64 --self-contained false -o $publishDir -nologo -v:q
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed" }

if ($Sign) {
    $toSign = $ownFiles | ForEach-Object { Join-Path $publishDir $_ }
    # One file first, so a sign-in problem costs one attempt and not six
    Invoke-Sign @($toSign[0])
    Invoke-Sign @($toSign | Select-Object -Skip 1)
}

$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw "Inno Setup 6 not found. Install it from https://jrsoftware.org/isinfo.php (or: winget install JRSoftware.InnoSetup)" }

Write-Host "Building installer with $iscc"
& $iscc "/DMyAppVersion=$version" (Join-Path $PSScriptRoot "AowEmailWrapper.iss")
if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }

$installer = Join-Path $root "publish\AowEmailWrapper-$version-setup.exe"
if ($Sign) { Invoke-Sign @($installer) }

Get-ChildItem $installer | ForEach-Object {
    Write-Host ("Installer: {0} ({1:N1} MB)" -f $_.FullName, ($_.Length / 1MB))
}
