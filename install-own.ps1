# Install the own-VM (level 2, Genymotion-style) on Windows:
#   embedded QEMU + Android 12L FOSS image + the simctl manager.
#   No Android Studio/SDK/sdkmanager, nothing downloaded from Google.
#
# One command: powershell -ExecutionPolicy Bypass -File .\install-own.ps1
# Uninstall:   powershell -ExecutionPolicy Bypass -File .\install-own.ps1 -Uninstall
# The script checks and enables WHPX itself (asking for admin via UAC if
# needed), downloads Python/QEMU/image, creates the VM and boots it for
# the first time. The only manual step is the one restart Windows
# requires after enabling WHPX; the script asks before doing it.
param(
    [switch]$NoStart,
    [switch]$DryRun,
    [switch]$EnableVirtualization,   # kept for compatibility; auto-enable is the default
    [switch]$NoEnableVirtualization, # do not auto-enable WHPX; accept slow TCG
    [switch]$Uninstall,              # remove the VM, image, QEMU and Python runtime
    [switch]$Yes,                    # skip the uninstall confirmation prompt
    [switch]$DisableVirtualization,  # with -Uninstall: also turn WHPX back off
    [switch]$WhpxHelper              # internal: elevated helper that only enables WHPX
)

if ($WhpxHelper) {
    try {
        Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart | Out-Null
        exit 0
    } catch {
        Write-Host "Failed to enable WHPX: $($_.Exception.Message)"
        exit 1
    }
}
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Runtime = Join-Path $Root ".runtime-own"

if ($Uninstall) {
    # Everything the installer created lives in .runtime-own (VM disks,
    # image, QEMU, embeddable Python). Nothing was installed system-wide,
    # so uninstall = stop running VMs + delete that one folder.
    if (-not (Test-Path $Runtime)) {
        Write-Host "Nothing to uninstall: $Runtime does not exist."
        exit 0
    }
    if (-not (Test-Path (Join-Path $Runtime ".android-simulator-lite-own-runtime"))) {
        throw "Refusing to delete $Runtime : it has no Android Simulator Lite marker file."
    }
    if (-not $Yes) {
        $answer = Read-Host "Delete all VMs, the Android image, QEMU and Python in $Runtime ? [y/N]"
        if ($answer -notmatch '^(y|yes)$') { Write-Host "Cancelled."; exit 0 }
    }
    Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($Runtime) } |
        ForEach-Object { Write-Host "Stopping VM process $($_.Id)"; Stop-Process -Id $_.Id -Force }
    Start-Sleep -Milliseconds 500
    Remove-Item -Recurse -Force $Runtime
    Write-Host "Uninstalled. The repo folder itself was kept; delete it manually if you want it gone too."
    if ($DisableVirtualization) {
        Write-Host "Disabling Windows Hypervisor Platform (WHPX)..."
        try {
            Disable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -NoRestart | Out-Null
            Write-Host "WHPX disabled. Restart Windows to finish."
        } catch {
            Write-Host "Could not disable WHPX (run as Administrator to retry): $($_.Exception.Message)"
        }
    } else {
        Write-Host "WHPX was left enabled (other apps may use it). Add -DisableVirtualization to turn it off."
    }
    exit 0
}
$Manifest = Get-Content (Join-Path $Root "manifest.json") -Raw | ConvertFrom-Json

function Say($msg) { Write-Host "`n==> $msg" }

function Expand-Zip($zip, $dest) {
    # Expand-Archive fails on some zips (directory entries); tar.exe ships with Windows 10+.
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    & tar.exe -xf $zip -C $dest
    if ($LASTEXITCODE -ne 0) { throw "Failed to extract $zip (tar exit $LASTEXITCODE)" }
}

if ($env:PROCESSOR_ARCHITECTURE -ne "AMD64") {
    throw "P1 only supports Windows x64 (x86_64 guest). This machine is $env:PROCESSOR_ARCHITECTURE."
}

if ($DryRun) {
    Write-Host "[DRY-RUN] 0. WHPX: checked and auto-enabled if needed (UAC prompt), restart asked at the end"
    Write-Host "[DRY-RUN] 1. Python: use the installed one if present, else download embeddable $($Manifest.python_windows.version)"
    $portable = $Manifest.qemu.windows.portable
    if ($portable -and $portable.url) {
        Write-Host "[DRY-RUN] 2. Self-built portable QEMU $($portable.version): $($portable.url)"
        Write-Host "[DRY-RUN]    extract into $Runtime\qemu, verify SHA-256"
    } else {
        Write-Host "[DRY-RUN] 2. QEMU $($Manifest.qemu.windows.version) (NSIS fallback; own portable package not hosted yet): $($Manifest.qemu.windows.url)"
        Write-Host "[DRY-RUN]    silent-install into $Runtime\qemu, verify SHA-256"
        Write-Host "[DRY-RUN]    or place $($portable.file) in $Runtime\downloads to use the portable package right away"
    }
    Write-Host "[DRY-RUN] 3. Image $($Manifest.image.id) Android $($Manifest.image.android): $($Manifest.image.url)"
    Write-Host "[DRY-RUN] 4. Create VM $($Manifest.profile.name): RAM $($Manifest.profile.ram_mb)MB, $($Manifest.profile.cores) cores, disk $($Manifest.profile.disk_gb)GB qcow2, accel WHPX"
    Write-Host "[DRY-RUN] 5. First boot from the ISO to install Android onto the disk"
    Write-Host "[DRY-RUN] Nothing will be downloaded or written."
    exit 0
}

New-Item -ItemType Directory -Force -Path $Runtime, (Join-Path $Runtime "downloads") | Out-Null
New-Item -ItemType File -Force -Path (Join-Path $Runtime ".android-simulator-lite-own-runtime") | Out-Null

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

# --- WHPX virtualization ---
Say "Checking virtualization (Windows Hypervisor Platform)"
$whpxState = $null
try { $whpxState = (Get-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform).State } catch {}
# Get-WindowsOptionalFeature needs admin; HypervisorPresent is readable without it
$hypervisorPresent = $false
try { $hypervisorPresent = [bool](Get-CimInstance Win32_ComputerSystem).HypervisorPresent } catch {}
if ($whpxState) { Write-Host "Windows Hypervisor Platform: $whpxState" }
if ($hypervisorPresent) { Write-Host "A hypervisor is already running on this machine (HypervisorPresent=True)." }
$script:RestartNeeded = $false
if ($whpxState -ne "Enabled" -and -not $hypervisorPresent) {
    if ($NoEnableVirtualization) {
        Write-Host "WARNING: WHPX is off and auto-enable was declined. QEMU will run under TCG, very slowly."
    } else {
        # Enable WHPX right here in the script: directly if already admin,
        # otherwise self-elevate via UAC (one Yes click).
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $enabled = $false
        if ($isAdmin) {
            try {
                Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All -NoRestart | Out-Null
                $enabled = $true
            } catch {
                Write-Host "WARNING: failed to enable WHPX: $($_.Exception.Message)"
            }
        } else {
            Write-Host "WHPX is not enabled. Requesting Administrator rights (UAC) to enable it..."
            try {
                $helper = Start-Process powershell -Verb RunAs -Wait -PassThru -ArgumentList @(
                    "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-WhpxHelper")
                $enabled = ($helper.ExitCode -eq 0)
            } catch {
                Write-Host "WARNING: could not get admin rights (UAC declined?). QEMU will run under TCG, very slowly."
            }
        }
        if ($enabled) {
            $script:RestartNeeded = $true
            Write-Host "WHPX enabled. The script will keep downloading/installing and ask about the one restart at the end."
            Write-Host "If it is still slow after the restart, check VT-x/AMD-V (SVM) in BIOS/UEFI."
        }
    }
}

# --- Python for simctl ---
$Python = $null
foreach ($cand in @("py", "python", "python3")) {
    $cmd = Get-Command $cand -ErrorAction SilentlyContinue
    if ($cmd) {
        try {
            $ver = & $cmd.Source --version 2>&1
            if ("$ver" -match 'Python 3\.(\d+)' -and [int]$Matches[1] -ge 9) {
                $Python = $cmd.Source; break
            }
        } catch {}
    }
}
if (-not $Python) {
    $pyDir = Join-Path $Runtime "python"
    $pyExe = Join-Path $pyDir "python.exe"
    if (-not (Test-Path $pyExe)) {
        Say "Downloading embeddable Python (no Python 3.9+ on this machine)"
        $zip = Join-Path $Runtime ("downloads\" + $Manifest.python_windows.file)
        Download $Manifest.python_windows.url $zip
        Expand-Zip $zip $pyDir
    }
    $Python = $pyExe
}
Write-Host "Python: $Python"

# --- Embedded QEMU ---
# P2: prefer the self-built portable zip on the project channel (manifest
# qemu.windows.portable.url); until it is hosted, fall back to the community NSIS.
# A zip placed in .runtime-own\downloads is used right away too.
$QemuExe = Join-Path $Runtime "qemu\qemu-system-x86_64.exe"
if (-not (Test-Path $QemuExe)) {
    $portable = $Manifest.qemu.windows.portable
    $portableZip = $null
    if ($portable) { $portableZip = Join-Path $Runtime ("downloads\" + $portable.file) }
    if ($portable -and ($portable.url -or (Test-Path $portableZip))) {
        if (-not (Test-Path $portableZip)) {
            Say "Downloading self-built portable QEMU $($portable.version) from the project channel"
            Download $portable.url $portableZip
        } else {
            Say "Using the portable QEMU package already present: $portableZip"
        }
        if ($portable.sha256) {
            $hash = (Get-FileHash $portableZip -Algorithm SHA256).Hash.ToLower()
            if ($hash -ne $portable.sha256) {
                throw "Portable QEMU SHA-256 mismatch: $hash"
            }
            Write-Host "SHA-256 QEMU portable OK."
        }
        Expand-Zip $portableZip (Join-Path $Runtime "qemu")
        if (-not (Test-Path $QemuExe)) {
            throw "Portable QEMU extracted but $QemuExe was not found."
        }
    } elseif (Get-Command qemu-system-x86_64.exe -ErrorAction SilentlyContinue) {
        $sysQemu = Get-Command qemu-system-x86_64.exe
        Write-Host "Using the QEMU already installed: $($sysQemu.Source)"
    } else {
        Say "Downloading QEMU $($Manifest.qemu.windows.version)"
        $setup = Join-Path $Runtime ("downloads\" + $Manifest.qemu.windows.file)
        Download $Manifest.qemu.windows.url $setup
        $hash = (Get-FileHash $setup -Algorithm SHA256).Hash.ToLower()
        if ($hash -ne $Manifest.qemu.windows.sha256) {
            throw "QEMU SHA-256 mismatch: $hash"
        }
        Write-Host "QEMU SHA-256 OK. Silent-installing into .runtime-own\qemu..."
        $qemuDir = Join-Path $Runtime "qemu"
        # NSIS: /S is silent; /D=<dir> must be the last argument and unquoted
        $proc = Start-Process -FilePath $setup -ArgumentList "/S", "/D=$qemuDir" -Wait -PassThru
        if (-not (Test-Path $QemuExe)) {
            throw "QEMU installer finished but $QemuExe was not found (exit $($proc.ExitCode)). Install QEMU manually and rerun."
        }
    }
}

# --- zstd for the preinstalled .qcow2.zst image ---
if ($Manifest.image.kind -eq "qcow2" -and -not (Test-Path (Join-Path $Runtime "zstd.exe"))) {
    Say "Downloading zstd $($Manifest.tools.zstd_windows.version) to decompress the image"
    New-Item -ItemType Directory -Force (Join-Path $Runtime "downloads") | Out-Null
    $zstdZip = Join-Path $Runtime "downloads\$($Manifest.tools.zstd_windows.file)"
    Invoke-WebRequest -Uri $Manifest.tools.zstd_windows.url -OutFile $zstdZip
    $hash = (Get-FileHash $zstdZip -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $Manifest.tools.zstd_windows.sha256) { throw "zstd SHA-256 mismatch: $hash" }
    $zstdTmp = Join-Path $Runtime "downloads\zstd-extract"
    Expand-Zip $zstdZip $zstdTmp
    $zstdExe = Get-ChildItem -Path $zstdTmp -Filter zstd.exe -Recurse | Select-Object -First 1
    if (-not $zstdExe) { throw "zstd.exe not found in $($Manifest.tools.zstd_windows.file)" }
    Copy-Item $zstdExe.FullName (Join-Path $Runtime "zstd.exe") -Force
}

# --- Image + VM creation (handled by simctl) ---
Say "Downloading the Android image and creating the VM"
& $Python (Join-Path $Root "engine\simctl.py") install
if ($LASTEXITCODE -ne 0) { throw "simctl install failed (exit $LASTEXITCODE)." }
& $Python (Join-Path $Root "engine\simctl.py") doctor

Say "Base setup done. VM: $($Manifest.profile.name)"
if ($Manifest.image.kind -eq "qcow2") {
    Write-Host "Preinstalled image - start it directly:  python engine\simctl.py start $($Manifest.profile.name)"
} else {
    Write-Host "First boot to install Android:  python engine\simctl.py start $($Manifest.profile.name) --install"
    Write-Host "After installing inside QEMU, shut the VM down, then:  python engine\simctl.py start $($Manifest.profile.name) --mark-installed"
}
Write-Host "Manage: simctl list | start | stop | status | snapshot | clone | delete | install-apk"

if ($script:RestartNeeded) {
    Write-Host "`nWHPX was just enabled; one restart is required before the VM runs at full speed."
    $ans = Read-Host "Restart now? After it comes back up, rerun install-own.ps1 (already-downloaded parts are skipped) [y/N]"
    if ($ans -match '^(y|yes)$') {
        Restart-Computer
    } else {
        Write-Host "Not restarting. Once you do restart, rerun: powershell -ExecutionPolicy Bypass -File .\install-own.ps1"
    }
} elseif (-not $NoStart) {
    & $Python (Join-Path $Root "engine\simctl.py") start $Manifest.profile.name --install
}
