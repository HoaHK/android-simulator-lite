# Android Simulator Lite - single-file Windows script.
# Installs (portable JRE 17 if needed + Android cmdline-tools + emulator/
# platform-tools + Android 12 AOSP image, no Google Services) and controls
# a lightweight VM. Everything lives in .runtime\ next to this script.
#
#   powershell -ep bypass -f simulator.ps1            install + start (default)
#   powershell -ep bypass -f simulator.ps1 start      start the VM
#   powershell -ep bypass -f simulator.ps1 stop|status|doctor|wipe|logcat
#   powershell -ep bypass -f simulator.ps1 install-apk <file.apk>
#   powershell -ep bypass -f simulator.ps1 uninstall-runtime [--yes]
# Install options: -NoStart -DryRun -Recreate -EnableVirtualization (admin)
param(
    [Parameter(Position = 0)]
    [ValidateSet("install", "start", "stop", "status", "doctor", "wipe", "install-apk", "logcat", "uninstall-runtime")]
    [string]$Command = "install",
    [switch]$Yes,
    [switch]$NoStart,
    [switch]$DryRun,
    [switch]$Recreate,
    [switch]$EnableVirtualization,
    [switch]$ResumeAfterRestart,
    [string]$InstallDir = "",
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)
$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# --- Embedded config (formerly config.env) ---
# Android 12 = API 31. IMAGE_TAG=default is plain AOSP, no Google Services/Play Store.
$Cfg = @{
    AVD_NAME            = "Lite_Android_12"
    API_LEVEL           = "31"
    IMAGE_TAG           = "default"
    RAM_MB              = "1536"
    HEAP_MB             = "256"
    CORES               = "2"
    DATA_GB             = "6"
    SDCARD_MB           = "512"
    DISPLAY_WIDTH       = "720"
    DISPLAY_HEIGHT      = "1280"
    DISPLAY_DENSITY     = "320"
    GPU_MODE            = "host"
    CMDLINE_TOOLS_BUILD = "15859902"
    JAVA_VERSION        = "17"
}
$AvdName  = $Cfg["AVD_NAME"]
$ApiLevel = $Cfg["API_LEVEL"]
$ImageTag = $Cfg["IMAGE_TAG"]
$Build    = $Cfg["CMDLINE_TOOLS_BUILD"]
$JavaVer  = $Cfg["JAVA_VERSION"]

$Abi = "x86_64"
$ImagePackage = "system-images;android-$ApiLevel;$ImageTag;$Abi"
$CmdlineUrl = "https://dl.google.com/android/repository/commandlinetools-win-$Build`_latest.zip"
# SHA-256 of commandlinetools-win-15859902_latest.zip (verified 2026-11-20)
$CmdlineSha256 = "90ae805d20434428bffcb699c290860f19bb5f66a67e6b330067e3de801fb04a"
$JreUrl = "https://api.adoptium.net/v3/binary/latest/$JavaVer/ga/windows/x64/jre/hotspot/normal/eclipse"

if ($InstallDir -ne "") { $Runtime = $InstallDir }
elseif ($env:SIM_RUNTIME) { $Runtime = $env:SIM_RUNTIME }
else { $Runtime = Join-Path $Root ".runtime" }
$Sdk     = Join-Path $Runtime "android-sdk"
$JreDir  = Join-Path $Runtime "jre"
$AvdHome = Join-Path $Runtime "avd"
$env:ANDROID_HOME     = $Sdk
$env:ANDROID_SDK_ROOT = $Sdk
$env:ANDROID_AVD_HOME = $AvdHome
$env:ANDROID_USER_HOME = Join-Path $Runtime ".android"
$Emulator = Join-Path $Sdk "emulator\emulator.exe"
$Adb      = Join-Path $Sdk "platform-tools\adb.exe"

function Say($msg) { Write-Host "`n==> $msg" }

function Expand-Zip($zip, $dest) {
    # Expand-Archive fails on some zips (directory entries); tar.exe ships with Windows 10+.
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    & tar.exe -xf $zip -C $dest
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $zip (tar exit $LASTEXITCODE)" }
}

function Download($url, $dest) {
    # BITS first: curl.exe downloads have crashed some terminals; BITS is built into Windows and resumes.
    $part = "$dest.part"
    $done = $false
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        Start-BitsTransfer -Source $url -Destination $part -ErrorAction Stop
        $done = $true
    } catch {
        Write-Host "BITS download failed ($($_.Exception.Message)); trying Invoke-WebRequest..."
    }
    if (-not $done) {
        $ProgressPreference = "SilentlyContinue"
        Invoke-WebRequest -Uri $url -OutFile $part -UseBasicParsing
    }
    if (-not (Test-Path $part)) { throw "Download failed: $url" }
    Move-Item -Force $part $dest
}

function Get-JavaMajor($javaExe) {
    try {
        $out = & $javaExe -version 2>&1 | Select-Object -First 1
        if ("$out" -match 'version "(\d+)') { return [int]$Matches[1] }
    } catch {}
    return 0
}

function Need-Install {
    if (-not (Test-Path $Emulator) -or -not (Test-Path (Join-Path $env:ANDROID_AVD_HOME "$AvdName.avd"))) {
        throw "Not installed yet. Run first: powershell -ep bypass -f simulator.ps1"
    }
}

function Start-Vm($wipe, $rest) {
    Need-Install
    $devices = & $Adb devices
    if ($devices -match "emulator-\d+\s+device") {
        Write-Host "The VM is already running."; $devices; return
    }
    $extra = @()
    if ($wipe) { $extra += "-wipe-data" }
    foreach ($arg in $rest) {
        switch ($arg) {
            "--headless" { $extra += "-no-window" }
            "--cold" { $extra += "-no-snapshot-load" }
            "--gpu-swiftshader" { $extra += @("-gpu", "swiftshader_indirect") }
            default { throw "Unknown argument: $arg (supported: --headless --cold --gpu-swiftshader)" }
        }
    }
    Write-Host "Starting $AvdName (Android 12, RAM $($Cfg['RAM_MB'])MB, $($Cfg['CORES']) cores)..."
    $emuArgs = @("-avd", $AvdName, "-accel", "on", "-gpu", $Cfg["GPU_MODE"],
              "-no-boot-anim", "-netdelay", "none", "-netspeed", "full") + $extra
    Start-Process -FilePath $Emulator -ArgumentList $emuArgs `
        -RedirectStandardOutput (Join-Path $Runtime "emulator.log") `
        -RedirectStandardError (Join-Path $Runtime "emulator.err.log")
    Write-Host "Waiting for boot (log: .runtime\emulator.log)..."
    & $Adb wait-for-device
    for ($i = 0; $i -lt 90; $i++) {
        $booted = (& $Adb shell getprop sys.boot_completed 2>$null) -replace "`r", ""
        if ("$booted".Trim() -eq "1") {
            Write-Host "Boot complete."; & $Adb devices; break
        }
        Start-Sleep -Seconds 2
        if ($i -eq 89) { throw "Not booted after 3 minutes; see .runtime\emulator.log" }
    }
}

function Install-Vm {
    if ($env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
        throw "Only Windows x64 (AMD64) is supported. This machine is $env:PROCESSOR_ARCHITECTURE - Android Emulator does not support Windows ARM yet."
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
        return
    }

    New-Item -ItemType Directory -Force -Path $Runtime, $Sdk, $AvdHome, (Join-Path $Runtime ".android"), (Join-Path $Runtime "downloads") | Out-Null
    New-Item -ItemType File -Force -Path (Join-Path $Runtime ".android-simulator-lite-runtime") | Out-Null

    # --- WHPX virtualization ---
    $whpxState = $null
    try { $whpxState = (Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform).State } catch {}
    if ($whpxState -ne "Enabled" -and -not $ResumeAfterRestart) {
        # Virtualization is off: enable WHPX, restart, and resume this script automatically after logon.
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $self = $MyInvocation.MyCommand.Path
        if (-not $isAdmin) {
            Say "Virtualization (WHPX) is off. Requesting administrator rights to enable it..."
            Start-Process powershell -Verb RunAs -ArgumentList "-NoExit","-ExecutionPolicy","Bypass","-File","`"$self`"","-EnableVirtualization"
            Write-Host "Approve the UAC prompt. This window can be closed."
            return
        }
        Say "Enabling Windows Hypervisor Platform (WHPX)"
        Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart | Out-Null
        $resumeCmd = "powershell -NoExit -ExecutionPolicy Bypass -File `"$self`" -ResumeAfterRestart"
        Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" -Name "AndroidSimulatorLite" -Value $resumeCmd
        Write-Host "WHPX enabled. The machine will restart in 15 seconds and this script will continue automatically after you log in."
        Write-Host "Press Ctrl+C now to cancel the restart (run simulator.ps1 again after restarting manually)."
        Start-Sleep -Seconds 15
        Restart-Computer -Force
        return
    }

    try {
        $freeGb = [math]::Round((Get-PSDrive ($Runtime.Substring(0,1))).Free / 1GB, 1)
        if ($freeGb -lt 8) { Write-Host "WARNING: only $freeGb GB free on this drive. Keep at least 10GB free." }
    } catch {}
    if ($Runtime -match '\s') {
        Write-Host "WARNING: the install path contains spaces ($Runtime). Android emulator/sdkmanager sometimes fail with spaced paths - clone the repo into a path without spaces, e.g. C:\dev\android-simulator-lite."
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

    # --- Licenses: accepted automatically (running the installer is the consent) ---
    Write-Host "`nDownloading the Android SDK/emulator/system image from Google; the Android SDK License is accepted automatically."
    Say "Downloading platform-tools, emulator, Android $ApiLevel $ImageTag/$Abi"
    (1..30 | ForEach-Object { "y" }) | & cmd.exe /c "`"$SdkManager`" --sdk_root=`"$Sdk`" --licenses" 2>$null | Out-Null
    & cmd.exe /c "`"$SdkManager`" --sdk_root=`"$Sdk`" platform-tools emulator $ImagePackage"
    if ($LASTEXITCODE -ne 0) { throw "sdkmanager package install failed (exit $LASTEXITCODE)." }

    # --- Create the VM ---
    $AvdDir = Join-Path $AvdHome "$AvdName.avd"
    if ((Test-Path $AvdDir) -and (-not $Recreate)) {
        Write-Host "VM $AvdName already exists, keeping its data (use -Recreate to rebuild it)."
    } else {
        Say "Creating VM $AvdName"
        "no" | & cmd.exe /c "`"$AvdManager`" create avd --force --name $AvdName --package $ImagePackage"
        if ($LASTEXITCODE -ne 0) { throw "avdmanager VM creation failed (exit $LASTEXITCODE)." }
    }

    # --- Apply the lightweight config to config.ini ---
    $ConfigFile = Join-Path $AvdDir "config.ini"
    $lines = @(Get-Content $ConfigFile)
    function Set-Config($key, $value) {
        $script:lines = @($script:lines | Where-Object { $_ -notmatch "^$([regex]::Escape($key))=" })
        $script:lines += "$key=$value"
    }
    $script:lines = $lines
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
    Set-Content -Path $ConfigFile -Value $script:lines -Encoding ascii

    & (Join-Path $Sdk "emulator\emulator.exe") -accel-check > $null 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Note: hardware acceleration is off on this machine, so the VM will run slower."
        Write-Host "To enable it: run Enable-Virtualization.bat as Administrator once (right-click > Run as administrator), restart, then install again. Also check VT-x/AMD-V in BIOS/UEFI."
    }

    Say "Install done. VM: $AvdName (Android 12/API $ApiLevel, $ImageTag, $Abi, RAM $($Cfg['RAM_MB'])MB)"
    Write-Host "Start VM:    powershell -ep bypass -f simulator.ps1 start"
    Write-Host "Stop VM:     powershell -ep bypass -f simulator.ps1 stop"
    Write-Host "Check:       powershell -ep bypass -f simulator.ps1 doctor"
    Write-Host "Install APK: powershell -ep bypass -f simulator.ps1 install-apk <file.apk>"

    if (-not $NoStart) {
        Start-Vm $false @()
    }
}

switch ($Command) {
    "install" { Install-Vm }
    { $_ -in "start", "wipe" } { Start-Vm ($Command -eq "wipe") $Rest }
    "stop" {
        Need-Install
        & $Adb emu kill
        if ($LASTEXITCODE -ne 0) { Write-Host "No running VM found." }
    }
    "status" {
        Need-Install
        & $Adb devices
        & $Emulator -list-avds
    }
    "doctor" {
        Write-Host "Runtime: $Runtime"
        Write-Host "SDK:     $Sdk"
        Write-Host "AVD:     $AvdName (API $($Cfg['API_LEVEL']), tag $($Cfg['IMAGE_TAG']))"
        $java = Join-Path $Runtime "jre\bin\java.exe"
        if (Test-Path $java) { & $java -version }
        if (Test-Path $Emulator) {
            & $Emulator -accel-check
            & $Emulator -list-avds
        } else { Write-Host "No emulator yet; run: powershell -ep bypass -f simulator.ps1" }
        if (Test-Path $Adb) { & $Adb devices }
    }
    "install-apk" {
        Need-Install
        if (-not $Rest -or $Rest.Count -lt 1) { throw "Usage: simulator.ps1 install-apk <file.apk>" }
        & $Adb wait-for-device
        & $Adb install -r $Rest[0]
    }
    "logcat" {
        Need-Install
        & $Adb logcat @Rest
    }
    "uninstall-runtime" {
        # Only delete a runtime directory this script created (it has a marker file)
        if (-not (Test-Path (Join-Path $Runtime ".android-simulator-lite-runtime"))) {
            throw "Refusing to delete: $Runtime does not look like this script's runtime."
        }
        if (-not ($Rest -contains "--yes")) {
            $answer = Read-Host "Delete all of $Runtime (SDK + VM + data)? [y/N]"
            if ($answer -notmatch '^(y|yes)$') { Write-Host "Cancelled."; break }
        }
        if (Test-Path $Adb) { & $Adb emu kill 2>$null | Out-Null }
        Remove-Item -Recurse -Force $Runtime
        Write-Host "Runtime deleted. The script repo is untouched; reinstall with: powershell -ep bypass -f simulator.ps1"
    }
}
