# Control the VM: start | stop | status | doctor | wipe | install-apk <file> | logcat | uninstall-runtime
param(
    [Parameter(Position = 0)]
    [ValidateSet("start", "stop", "status", "doctor", "wipe", "install-apk", "logcat", "uninstall-runtime")]
    [string]$Command = "start",
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

$Cfg = @{}
Get-Content (Join-Path $Root "config.env") | ForEach-Object {
    if ($_ -match '^\s*([A-Z_]+)=(.+)$') { $Cfg[$Matches[1]] = $Matches[2].Trim() }
}
$AvdName = $Cfg["AVD_NAME"]
$Runtime = if ($env:SIM_RUNTIME) { $env:SIM_RUNTIME } else { Join-Path $Root ".runtime" }
$Sdk = Join-Path $Runtime "android-sdk"
$env:ANDROID_HOME = $Sdk
$env:ANDROID_SDK_ROOT = $Sdk
$env:ANDROID_AVD_HOME = Join-Path $Runtime "avd"
$env:ANDROID_USER_HOME = Join-Path $Runtime ".android"
$Emulator = Join-Path $Sdk "emulator\emulator.exe"
$Adb = Join-Path $Sdk "platform-tools\adb.exe"

function Need-Install {
    if (-not (Test-Path $Emulator) -or -not (Test-Path (Join-Path $env:ANDROID_AVD_HOME "$AvdName.avd"))) {
        throw "Not installed yet. Run first: powershell -ExecutionPolicy Bypass -File .\install.ps1"
    }
}

switch ($Command) {
    { $_ -in "start", "wipe" } {
        Need-Install
        $devices = & $Adb devices
        if ($devices -match "emulator-\d+\s+device") {
            Write-Host "The VM is already running."; $devices; break
        }
        $extra = @()
        if ($Command -eq "wipe") { $extra += "-wipe-data" }
        foreach ($arg in $Rest) {
            switch ($arg) {
                "--headless" { $extra += "-no-window" }
                "--cold" { $extra += "-no-snapshot-load" }
                "--gpu-swiftshader" { $extra += @("-gpu", "swiftshader_indirect") }
                default { throw "Unknown argument: $arg (supported: --headless --cold --gpu-swiftshader)" }
            }
        }
        Write-Host "Starting $AvdName (Android 12, RAM $($Cfg['RAM_MB'])MB, $($Cfg['CORES']) cores)..."
        $args = @("-avd", $AvdName, "-accel", "on", "-gpu", $Cfg["GPU_MODE"],
                  "-no-boot-anim", "-netdelay", "none", "-netspeed", "full") + $extra
        Start-Process -FilePath $Emulator -ArgumentList $args `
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
        } else { Write-Host "No emulator yet; run install.ps1" }
        if (Test-Path $Adb) { & $Adb devices }
    }
    "install-apk" {
        Need-Install
        if (-not $Rest -or $Rest.Count -lt 1) { throw "Usage: .\sim.ps1 install-apk <file.apk>" }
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
        Write-Host "Runtime deleted. The script repo is untouched; reinstall with install.ps1"
    }
}
