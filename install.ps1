# Install Android Simulator Lite (Windows):
#   portable JRE 17 (if no Java 17+ yet) + Android cmdline-tools
#   + emulator/platform-tools + Android 12 AOSP system image (no Google Services)
#   + a lightweight VM. Everything lives in .runtime\ next to the script (portable).
#
# Run:   powershell -ExecutionPolicy Bypass -File .\install.ps1
#        powershell -ExecutionPolicy Bypass -File .\install.ps1 -Yes -EnableVirtualization
param(
    [switch]$Yes,
    [switch]$NoStart,
    [switch]$DryRun,
    [switch]$Recreate,
    [switch]$EnableVirtualization,
    [string]$InstallDir = ""
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# Read config.env (key=value)
$Cfg = @{}
Get-Content (Join-Path $Root "config.env") | ForEach-Object {
    if ($_ -match '^\s*([A-Z_]+)=(.+)$') { $Cfg[$Matches[1]] = $Matches[2].Trim() }
}
$AvdName   = $Cfg["AVD_NAME"]
$ApiLevel  = $Cfg["API_LEVEL"]
$ImageTag  = $Cfg["IMAGE_TAG"]
$Build     = $Cfg["CMDLINE_TOOLS_BUILD"]
$JavaVer   = $Cfg["JAVA_VERSION"]

if ($env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    throw "Only Windows x64 (AMD64) is supported. This machine is $env:PROCESSOR_ARCHITECTURE - Android Emulator does not support Windows ARM yet."
}
$Abi = "x86_64"
$ImagePackage = "system-images;android-$ApiLevel;$ImageTag;$Abi"
$CmdlineUrl = "https://dl.google.com/android/repository/commandlinetools-win-$Build`_latest.zip"
# SHA-256 of commandlinetools-win-15859902_latest.zip (verified 2026-11-20)
$CmdlineSha256 = "90ae805d20434428bffcb699c290860f19bb5f66a67e6b330067e3de801fb04a"
$JreUrl = "https://api.adoptium.net/v3/binary/latest/$JavaVer/ga/windows/x64/jre/hotspot/normal/eclipse"

if ($InstallDir -eq "") { $Runtime = Join-Path $Root ".runtime" } else { $Runtime = $InstallDir }
$Sdk = Join-Path $Runtime "android-sdk"
$JreDir = Join-Path $Runtime "jre"
$AvdHome = Join-Path $Runtime "avd"

function Say($msg) { Write-Host "`n==> $msg" }

function Expand-Zip($zip, $dest) {
    # Expand-Archive fails on some zips (directory entries); tar.exe ships with Windows 10+.
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    & tar.exe -xf $zip -C $dest
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $zip (tar exit $LASTEXITCODE)" }
}

if ($DryRun) {
    Write-Host "[DRY-RUN] Platform: Windows x64 -> system image $ImagePackage"
    Write-Host "[DRY-RUN] Install directory (portable): $Runtime"
    Write-Host "[DRY-RUN] 1. Portable JRE $JavaVer from Adoptium (if no Java $JavaVer+ yet): $JreUrl"
    Write-Host "[DRY-RUN] 2. Android cmdline-tools build $Build`: $CmdlineUrl"
    Write-Host "[DRY-RUN] 3. sdkmanager installs: platform-tools, emulator, $ImagePackage"
    Write-Host "[DRY-RUN] 4. Create VM $AvdName`: RAM $($Cfg['RAM_MB'])MB, $($Cfg['CORES']) cores, data $($Cfg['DATA_GB'])GB, $($Cfg['DISPLAY_WIDTH'])x$($Cfg['DISPLAY_HEIGHT'])@$($Cfg['DISPLAY_DENSITY'])dpi, GPU $($Cfg['GPU_MODE'])"
    Write-Host "[DRY-RUN] 5. Check WHPX virtualization with emulator -accel-check"
    Write-Host "[DRY-RUN] Nothing will be downloaded or written."
    exit 0
}

New-Item -ItemType Directory -Force -Path $Runtime, $Sdk, $AvdHome, (Join-Path $Runtime ".android"), (Join-Path $Runtime "downloads") | Out-Null
New-Item -ItemType File -Force -Path (Join-Path $Runtime ".android-simulator-lite-runtime") | Out-Null
$env:ANDROID_HOME = $Sdk
$env:ANDROID_SDK_ROOT = $Sdk
$env:ANDROID_AVD_HOME = $AvdHome
$env:ANDROID_USER_HOME = Join-Path $Runtime ".android"

# --- WHPX virtualization ---
Say "Checking virtualization (Windows Hypervisor Platform)"
$hypervisor = $false
try { $hypervisor = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent } catch {}
Write-Host "HypervisorPresent: $hypervisor"
$whpxState = $null
try { $whpxState = (Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform).State } catch {}
if ($whpxState) { Write-Host "Windows Hypervisor Platform: $whpxState" }
if ($whpxState -ne "Enabled") {
    if ($EnableVirtualization) {
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if (-not $isAdmin) {
            Write-Host "WARNING: -EnableVirtualization needs PowerShell running as Administrator."
        } else {
            Say "Enabling Windows Hypervisor Platform (a restart is required afterwards)"
            Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart | Out-Null
            Write-Host "WHPX enabled. RESTART the machine, then rerun install.ps1."
            Write-Host "The script keeps installing the SDK/VM, but the VM only runs smoothly after the restart."
        }
    } else {
        Write-Host "WARNING: WHPX is not enabled (or its state could not be read)."
        Write-Host "  Open PowerShell as Administrator and run:"
        Write-Host "    Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All"
        Write-Host "  then restart. Remember to enable VT-x/AMD-V (SVM) in BIOS/UEFI."
        Write-Host "  Or rerun this script as Administrator with -EnableVirtualization."
    }
}

try {
    $freeGb = [math]::Round((Get-PSDrive ($Runtime.Substring(0,1))).Free / 1GB, 1)
    if ($freeGb -lt 8) { Write-Host "WARNING: only $freeGb GB free on this drive. Keep at least 10GB free." }
} catch {}
if ($Runtime -match '\s') {
    Write-Host "WARNING: the install path contains spaces ($Runtime). Android emulator/sdkmanager sometimes fail with spaced paths - clone the repo into a path without spaces, e.g. C:\dev\android-simulator-lite."
}

function Download($url, $dest) {
    $part = "$dest.part"
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        & curl.exe -fL --retry 3 --progress-bar -o $part $url
        if ($LASTEXITCODE -ne 0) { throw "Download failed: $url" }
    } else {
        Invoke-WebRequest -Uri $url -OutFile $part
    }
    Move-Item -Force $part $dest
}

function Get-JavaMajor($javaExe) {
    try {
        $out = & $javaExe -version 2>&1 | Select-Object -First 1
        if ("$out" -match 'version "(\d+)') { return [int]$Matches[1] }
    } catch {}
    return 0
}

# --- Java 17+: use the installed one if present, else download a portable JRE ---
$JavaBin = $null
$portableJava = Join-Path $JreDir "bin\java.exe"
if (Test-Path $portableJava) {
    $JavaBin = $portableJava; $env:JAVA_HOME = $JreDir
} elseif ((Get-Command java.exe -ErrorAction SilentlyContinue) -and (Get-JavaMajor "java.exe") -ge [int]$JavaVer) {
    $JavaBin = (Get-Command java.exe).Source
    Write-Host "Using the Java already installed: $JavaBin"
} else {
    Say "Downloading portable JRE $JavaVer (Adoptium Temurin)"
    $jreZip = Join-Path $Runtime "downloads\jre.zip"
    Download $JreUrl $jreZip
    $extract = Join-Path $Runtime "downloads\jre-extract"
    if (Test-Path $extract) { Remove-Item -Recurse -Force $extract }
    Expand-Zip $jreZip $extract
    $inner = Get-ChildItem $extract -Directory | Select-Object -First 1
    if (Test-Path $JreDir) { Remove-Item -Recurse -Force $JreDir }
    Move-Item $inner.FullName $JreDir
    $env:JAVA_HOME = $JreDir
    $JavaBin = $portableJava
}
$env:Path = (Split-Path $JavaBin) + ";" + $env:Path
& $JavaBin -version

# --- Android cmdline-tools ---
$SdkManager = Join-Path $Sdk "cmdline-tools\latest\bin\sdkmanager.bat"
$AvdManager = Join-Path $Sdk "cmdline-tools\latest\bin\avdmanager.bat"
if (-not (Test-Path $SdkManager)) {
    Say "Downloading Android cmdline-tools (build $Build)"
    $zip = Join-Path $Runtime "downloads\cmdline-tools.zip"
    Download $CmdlineUrl $zip
    if ($Build -eq "15859902") {
        $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne $CmdlineSha256) { throw "cmdline-tools SHA-256 mismatch: $hash" }
        Write-Host "SHA-256 cmdline-tools OK."
    }
    $extract = Join-Path $Runtime "downloads\cmdline-extract"
    if (Test-Path $extract) { Remove-Item -Recurse -Force $extract }
    Expand-Zip $zip $extract
    New-Item -ItemType Directory -Force -Path (Join-Path $Sdk "cmdline-tools") | Out-Null
    $latest = Join-Path $Sdk "cmdline-tools\latest"
    if (Test-Path $latest) { Remove-Item -Recurse -Force $latest }
    Move-Item (Join-Path $extract "cmdline-tools") $latest
}

# --- Licenses: only accept with the user's consent ---
if (-not $Yes) {
    Write-Host "`nThis script will download the Android SDK/emulator/system image from Google."
    $answer = Read-Host "You must accept the Android SDK License to continue. Accept? [y/N]"
    if ($answer -notmatch '^(y|yes)$') { Write-Host "Stopped. Rerun and accept the license to install."; exit 1 }
}
Say "Accepting licenses and installing packages (platform-tools, emulator, Android $ApiLevel $ImageTag/$Abi)"
(1..30 | ForEach-Object { "y" }) | & $SdkManager --sdk_root="$Sdk" --licenses | Out-Null
& $SdkManager --sdk_root="$Sdk" "platform-tools" "emulator" $ImagePackage
if ($LASTEXITCODE -ne 0) { throw "sdkmanager package install failed (exit $LASTEXITCODE)." }

# --- Create the VM ---
$AvdDir = Join-Path $AvdHome "$AvdName.avd"
if ((Test-Path $AvdDir) -and (-not $Recreate)) {
    Write-Host "VM $AvdName already exists, keeping its data (use -Recreate to rebuild it)."
} else {
    Say "Creating VM $AvdName"
    "no" | & $AvdManager create avd --force --name $AvdName --package $ImagePackage
    if ($LASTEXITCODE -ne 0) { throw "avdmanager VM creation failed (exit $LASTEXITCODE)." }
}

# --- Apply the lightweight config to config.ini ---
$ConfigFile = Join-Path $AvdDir "config.ini"
$lines = Get-Content $ConfigFile
function Set-Config($key, $value) {
    $script:lines = @($script:lines | Where-Object { $_ -notmatch "^$([regex]::Escape($key))=" })
    $script:lines += "$key=$value"
}
Set-Config "PlayStore.enabled" "no"
Set-Config "hw.ramSize" $Cfg["RAM_MB"]
Set-Config "vm.heapSize" $Cfg["HEAP_MB"]
Set-Config "hw.cpu.ncore" $Cfg["CORES"]
Set-Config "disk.dataPartition.size" ($Cfg["DATA_GB"] + "G")
Set-Config "sdcard.size" ($Cfg["SDCARD_MB"] + "M")
Set-Config "hw.lcd.width" $Cfg["DISPLAY_WIDTH"]
Set-Config "hw.lcd.height" $Cfg["DISPLAY_HEIGHT"]
Set-Config "hw.lcd.density" $Cfg["DISPLAY_DENSITY"]
Set-Config "hw.gpu.enabled" "yes"
Set-Config "hw.gpu.mode" $Cfg["GPU_MODE"]
Set-Config "hw.keyboard" "yes"
Set-Config "hw.audioInput" "no"
Set-Config "hw.camera.back" "none"
Set-Config "hw.camera.front" "none"
Set-Config "hw.accelerometer" "no"
Set-Config "hw.gps" "no"
Set-Config "fastboot.forceFastBoot" "yes"
Set-Content -Path $ConfigFile -Value $lines -Encoding ascii

Say "Checking virtualization acceleration"
& (Join-Path $Sdk "emulator\emulator.exe") -accel-check
if ($LASTEXITCODE -ne 0) {
    Write-Host "WARNING: accel-check failed. Check VT-x/AMD-V in BIOS + WHPX, then restart."
}

Say "Install done. VM: $AvdName (Android 12/API $ApiLevel, $ImageTag, $Abi, RAM $($Cfg['RAM_MB'])MB)"
Write-Host "Start VM:    powershell -ExecutionPolicy Bypass -File .\sim.ps1 start"
Write-Host "Stop VM:     powershell -ExecutionPolicy Bypass -File .\sim.ps1 stop"
Write-Host "Check:       powershell -ExecutionPolicy Bypass -File .\sim.ps1 doctor"
Write-Host "Install APK: powershell -ExecutionPolicy Bypass -File .\sim.ps1 install-apk <file.apk>"

if (-not $NoStart) {
    & (Join-Path $Root "sim.ps1") start
}
