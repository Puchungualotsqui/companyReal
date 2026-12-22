$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
Set-Location -LiteralPath $scriptDir

function Show-Usage {
    Write-Host @'
Usage: ./build.ps1 <release|demo> <-windows|-linux> [options]

  release            Full game build
  demo               Steam demo build (singleplayer only, era 2 content cap)

  -windows           Build companiaReal.exe / companiaReal_demo.exe (host must be Windows)
  -linux             Build companiaReal / companiaReal_demo (host must be Linux)

Options (--):
  --multiplayer          Include multiplayer (default: on for release, off for demo)
  --no-multiplayer       Exclude multiplayer
  --steam                Include Steam integration (default: on)
  --no-steam             Exclude Steam integration
  --profiler             Enable compile-time profiling (default: off; release only)
  --fast_comp            Use -o:minimal instead of -o:aggressive for faster compilation
  --ip_address <addr>    Default server host or http(s):// URL for multiplayer builds
  --models <dir>         Release policy folder (default: models/release)
  --demo_policies <dir>  Demo embedded policy folder (default: models/demo)
  --help                 Show this guide
'@
}

function Fail([string]$message) {
    [Console]::Error.WriteLine("error: $message")
    exit 1
}

function Warn([string]$message) {
    [Console]::Error.WriteLine("warning: $message")
}

function Resolve-ServerUrls([string]$raw) {
    if ([string]::IsNullOrWhiteSpace($raw)) { Fail '--ip_address needs a value.' }
    $master = ''
    $relay = ''
    $advertise = ''
    if ($raw -match '^(https?)://') {
        $scheme = $Matches[1]
        $master = $raw.TrimEnd('/')
        $rest = $master.Substring($scheme.Length + 3)
        $slash = $rest.IndexOf('/')
        if ($slash -ge 0) {
            $authority = $rest.Substring(0, $slash)
        } else {
            $authority = $rest
        }
        if ([string]::IsNullOrEmpty($authority)) { Fail "invalid --ip_address '$raw'." }
        if ($scheme -eq 'https') {
            $relay = 'wss://' + $rest
        } else {
            $relay = 'ws://' + $rest
        }
        $colon = $authority.IndexOf(':')
        if ($colon -ge 0) {
            $advertise = $authority.Substring(0, $colon)
        } else {
            $advertise = $authority
        }
    } elseif ($raw -match '://') {
        Fail '--ip_address expects a bare host or an http(s):// URL.'
    } elseif ($raw -match '^[A-Za-z0-9._-]+$') {
        $master = "http://${raw}:8080"
        $relay = "ws://${raw}:7777"
        $advertise = $raw
    } else {
        Fail "invalid --ip_address '$raw'; use a hostname/IP or an http(s):// URL."
    }
    return @{ Master = $master; Relay = $relay; Advertise = $advertise }
}

$argList = @($args)
if ($argList.Count -eq 0) {
    Show-Usage
    exit 1
}

$mode = ''
$platform = ''
$multiplayerFlag = $null
$steamFlag = $null
$profiler = $false
$fastComp = $false
$ipAddress = ''
$modelsDir = ''
$demoPoliciesDir = ''

for ($i = 0; $i -lt $argList.Count; $i++) {
    $arg = [string]$argList[$i]
    $lower = $arg.ToLowerInvariant()
    if ($lower -eq '--help') {
        Show-Usage
        exit 0
    } elseif ($lower -eq 'release' -or $lower -eq 'demo') {
        if ($mode -ne '') { Fail "mode already set ($mode)." }
        $mode = $lower
    } elseif ($lower -eq '-windows' -or $lower -eq '-linux') {
        $plat = $lower.Substring(1)
        if ($platform -ne '' -and $platform -ne $plat) { Fail 'conflicting platform flags.' }
        $platform = $plat
    } elseif ($lower -eq '--multiplayer') {
        $multiplayerFlag = $true
    } elseif ($lower -eq '--no-multiplayer') {
        $multiplayerFlag = $false
    } elseif ($lower -eq '--steam') {
        $steamFlag = $true
    } elseif ($lower -eq '--no-steam') {
        $steamFlag = $false
    } elseif ($lower -eq '--profiler') {
        $profiler = $true
    } elseif ($lower -eq '--fast_comp') {
        $fastComp = $true
    } elseif ($lower -eq '--ip_address') {
        if ($i + 1 -ge $argList.Count) { Fail '--ip_address needs a value.' }
        $i += 1
        $ipAddress = [string]$argList[$i]
    } elseif ($lower.StartsWith('--ip_address=')) {
        $ipAddress = $arg.Substring(('--ip_address=').Length)
    } elseif ($lower -eq '--models') {
        if ($i + 1 -ge $argList.Count) { Fail '--models needs a value.' }
        $i += 1
        $modelsDir = [string]$argList[$i]
    } elseif ($lower.StartsWith('--models=')) {
        $modelsDir = $arg.Substring(('--models=').Length)
    } elseif ($lower -eq '--demo_policies') {
        if ($i + 1 -ge $argList.Count) { Fail '--demo_policies needs a value.' }
        $i += 1
        $demoPoliciesDir = [string]$argList[$i]
    } elseif ($lower.StartsWith('--demo_policies=')) {
        $demoPoliciesDir = $arg.Substring(('--demo_policies=').Length)
    } else {
        Fail "unknown argument '$arg' (run ./build.ps1 --help)."
    }
}

if ($mode -eq '') {
    Show-Usage
    Fail 'missing mode: pass release or demo.'
}
if ($platform -eq '') {
    Show-Usage
    Fail 'missing platform: pass -windows or -linux.'
}

$hostPlatform = ''
if ($env:OS -eq 'Windows_NT') {
    $hostPlatform = 'windows'
} elseif ($PSVersionTable.PSEdition -eq 'Core') {
    if ($IsWindows) {
        $hostPlatform = 'windows'
    } elseif ($IsLinux) {
        $hostPlatform = 'linux'
    }
}

if ($platform -ne $hostPlatform) {
    if ($platform -eq 'linux') {
        Fail '-linux builds must run with build.sh on Linux (Odin cannot cross-link from this host).'
    } elseif ($hostPlatform -eq 'linux') {
        Fail '-windows builds must run with build.ps1 on Windows (Odin cannot cross-link from Linux).'
    } else {
        Fail "this host cannot build for $platform; run the matching build script on $platform."
    }
}

$multiplayer = $false
$profiling = $profiler
$steam = $true
if ($steamFlag -eq $false) { $steam = $false }

if ($mode -eq 'demo') {
    if ($multiplayerFlag -eq $true) { Fail 'demo builds are always singleplayer; remove --multiplayer.' }
    if ($profiling) { Fail 'profiling is disabled in demo builds; remove --profiler.' }
    if ($ipAddress -ne '') {
        Warn 'ignoring --ip_address: demo builds are singleplayer.'
        $ipAddress = ''
    }
    if ($modelsDir -ne '') {
        Warn 'ignoring --models in demo builds; use --demo_policies.'
        $modelsDir = ''
    }
    $multiplayer = $false
    $profiling = $false
} else {
    if ($multiplayerFlag -eq $false) { $multiplayer = $false } else { $multiplayer = $true }
    if ($demoPoliciesDir -ne '') {
        Warn 'ignoring --demo_policies in release builds; use --models.'
        $demoPoliciesDir = ''
    }
    if (-not $multiplayer -and $ipAddress -ne '') {
        Warn 'ignoring --ip_address: multiplayer is disabled.'
        $ipAddress = ''
    }
}

$serverUrls = $null
if ($ipAddress -ne '') {
    $serverUrls = Resolve-ServerUrls $ipAddress
}

$baseName = 'companiaReal'
if ($mode -eq 'demo') { $baseName = 'companiaReal_demo' }
if ($platform -eq 'windows') {
    $output = "$baseName.exe"
    $target = 'windows_amd64'
    $steamLib = Join-Path $scriptDir 'odin-steamworks\steamworks\redistributable_bin\win64\steam_api64.dll'
    $steamDest = Join-Path $scriptDir 'steam_api64.dll'
} else {
    $output = $baseName
    $target = 'linux_amd64'
    $steamLib = Join-Path $scriptDir 'odin-steamworks/steamworks/redistributable_bin/linux64/libsteam_api.so'
    $steamDest = Join-Path $scriptDir 'libsteam_api.so'
}

if ($steam -and -not (Test-Path -LiteralPath $steamLib -PathType Leaf)) {
    Fail "Steam runtime library not found: $steamLib"
}

if ($platform -eq 'windows') {
    $devCmd = 'C:\BuildTools\devcmd.ps1'
    if (Test-Path -LiteralPath $devCmd -PathType Leaf) {
        Write-Host "Loading Windows build environment: $devCmd"
        . $devCmd
        Set-Location -LiteralPath $scriptDir
    }
}

if (-not (Get-Command odin -ErrorAction SilentlyContinue)) {
    Fail 'odin not found on PATH.'
}

$odinArgs = @('build', '.', "-out:$output", "-target:$target")
if ($mode -eq 'demo') {
    $odinArgs += '-define:DEMO=true'
} else {
    $odinArgs += '-define:DEMO=false'
}
if ($multiplayer) {
    $odinArgs += '-define:MULTIPLAYER=true'
} else {
    $odinArgs += '-define:MULTIPLAYER=false'
}
if ($steam) {
    $odinArgs += '-define:STEAM=true'
} else {
    $odinArgs += '-define:STEAM=false'
}
if ($profiling) {
    $odinArgs += '-define:PROFILING=true'
} else {
    $odinArgs += '-define:PROFILING=false'
}
if ($fastComp) {
    $odinArgs += '-o:minimal'
} else {
    $odinArgs += '-o:aggressive'
}
if ($null -ne $serverUrls) {
    $odinArgs += "-define:MASTER_URL=$($serverUrls.Master)"
    $odinArgs += "-define:RELAY_URL=$($serverUrls.Relay)"
    $odinArgs += "-define:ADVERTISE_ADDRESS=$($serverUrls.Advertise)"
}
if ($modelsDir -ne '') {
    $odinArgs += "-define:RL_POLICY_DIR=$modelsDir"
}
if ($demoPoliciesDir -ne '') {
    $odinArgs += "-define:DEMO_POLICY_DIR=$demoPoliciesDir"
}

Write-Host "Building $mode ($platform) -> $output"
& odin @odinArgs
if ($LASTEXITCODE -ne 0) {
    Fail "odin build failed with exit code $LASTEXITCODE."
}

if ($steam) {
    Copy-Item -LiteralPath $steamLib -Destination $steamDest -Force
    Write-Host "Copied $(Split-Path -Leaf $steamDest)"
}
Write-Host "Build complete: $output"
