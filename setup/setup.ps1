# Installs or removes Only Up! Multiplayer. Started by Install.bat and Uninstall.bat.
param([switch]$Remove, [string]$Game, [switch]$Yes)
$ErrorActionPreference = 'Stop'
$MOD       = 'OnlyUpMultiplayer'
$UTOC_SIZE = 4940979
$UTOC_HASH = '9A420073C19387FC299FB42C4C024426E987071CFD8D91D407CE493CDC8F40F3'
$LOADER    = 'https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip'
$LOADER_HASH = '251AD0D1381A241750E036F5918CBF2B5D7EC58EBC608CB2DD09D459D0C81E45'
$INI       = "$env:LOCALAPPDATA\OnlyUP\Saved\Config\Windows\Engine.ini"
$INI_LINES = '[OnlineSubsystemSteam]', 'bAllowP2PPacketRelay=true', 'P2PConnectionTimeout=90', '', '[/Script/OnlineSubsystemSteam.SteamNetDriver]', 'InitialConnectTimeout=90.0', 'ConnectionTimeout=90.0'

function Stop-Setup($text) { Write-Host ''; Write-Host $text -ForegroundColor Yellow; exit 1 }
function Confirm-Step($question) { if ($Yes) { return $true }; return (Read-Host "$question [y/n]") -match '^\s*y' }

# ------------------------------------------------------------ finding the game
function Find-Game {
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if (-not $steam) { Stop-Setup 'Steam was not found on this PC.' }
    $libraries = @($steam)
    $list = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $list) {
        $libraries += [regex]::Matches([IO.File]::ReadAllText($list), '"path"\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value.Replace('\\', '\') }
    }
    foreach ($l in $libraries) {
        $note = Join-Path $l 'steamapps\appmanifest_2381590.acf'
        if (-not (Test-Path -LiteralPath $note)) { continue }
        $folder = 'Only Up!'
        if ([IO.File]::ReadAllText($note) -match '"installdir"\s+"([^"]+)"') { $folder = $Matches[1] }
        $path = Join-Path $l "steamapps\common\$folder"
        if (Test-Path -LiteralPath "$path\OnlyUP\Binaries\Win64\OnlyUP-Win64-Shipping.exe") { return [IO.Path]::GetFullPath($path) }
    }
    Stop-Setup 'Only Up! was not found. Install it from your Steam library first. See "READ ME.txt".'
}

# -------------------------------------------------- Steam connection settings
# The game removes these lines from its settings file, so the file is made read-only.
function Get-IniText {
    if (-not (Test-Path -LiteralPath $INI)) { return '' }
    Set-ItemProperty -LiteralPath $INI -Name IsReadOnly -Value $false
    return [IO.File]::ReadAllText($INI)
}
function Add-IniLines {
    $text = Get-IniText
    if (-not $text.Contains('bAllowP2PPacketRelay=true')) {
        New-Item -ItemType Directory -Force (Split-Path $INI) | Out-Null
        [IO.File]::AppendAllText($INI, "`r`n" + ($INI_LINES -join "`r`n") + "`r`n")
    }
    Set-ItemProperty -LiteralPath $INI -Name IsReadOnly -Value $true
}
function Remove-IniLines {
    if (-not (Test-Path -LiteralPath $INI)) { return }
    $text = Get-IniText
    $block = ($INI_LINES | ForEach-Object { [regex]::Escape($_) }) -join '\r?\n'
    [IO.File]::WriteAllText($INI, [regex]::Replace($text, '(\r?\n)?' + $block + '(\r?\n)?', ''))
}

# ---------------------------------------------------------------------- start
Write-Host ''
if (-not $Game) { $Game = Find-Game }
$win64 = "$Game\OnlyUP\Binaries\Win64"; $mods = "$win64\ue4ss\Mods"; $here = "$mods\$MOD"
Write-Host "Game folder: $Game"
if (Get-Process -Name 'OnlyUP*' -ErrorAction SilentlyContinue) { Stop-Setup 'Only Up! is open. Close it and run this again.' }

if ($Remove) {
    if (-not (Confirm-Step 'Remove Only Up! Multiplayer, its settings and your saved climbs?')) { Stop-Setup 'Cancelled. Nothing was changed.' }
    foreach ($name in $MOD, 'NetTest') { if (Test-Path -LiteralPath "$mods\$name") { Remove-Item -LiteralPath "$mods\$name" -Recurse -Force -Confirm:$false } }
    Remove-IniLines
    Write-Host 'Only Up! Multiplayer is removed.'
    if (Test-Path -LiteralPath "$win64\dwmapi.dll") {
        Write-Host ''
        Write-Host 'UE4SS, the free mod loader it used, is still there. Keep it if you use other mods.'
        if (Confirm-Step 'Remove UE4SS and everything in its folder too?') {
            Remove-Item -LiteralPath "$win64\dwmapi.dll" -Force -Confirm:$false
            if (Test-Path -LiteralPath "$win64\ue4ss") { Remove-Item -LiteralPath "$win64\ue4ss" -Recurse -Force -Confirm:$false }
            Write-Host 'UE4SS is removed. The game is as it was.'
        }
    }
    exit 0
}

$new = "$PSScriptRoot\$MOD"
if (-not (Test-Path -LiteralPath "$new\Scripts\main.lua")) { Stop-Setup 'Some files are missing. Unzip the whole download first, then run Install.bat again.' }

Write-Host 'Checking your game version...'
$utoc = "$Game\OnlyUP\Content\Paks\OnlyUP-Windows.utoc"
if (-not (Test-Path -LiteralPath $utoc) -or (Get-Item -LiteralPath $utoc).Length -ne $UTOC_SIZE -or (Get-FileHash -LiteralPath $utoc -Algorithm SHA256).Hash -ne $UTOC_HASH) {
    Stop-Setup @'
This is not the July 4, 2023 version of the game, so nothing was installed.
Everyone needs that version. To get it:

  1. Press Windows+R, type  steam://open/console  and press Enter.
  2. In Steam's Console tab, paste this line and press Enter:
       download_depot 2381590 2381591 5048365738277437287
  3. Wait for "Depot download complete" (about 5 GB, no progress is shown).
     The message names the folder it was saved in.
  4. In your library, right-click Only Up! > Manage > Browse local files.
     Delete what is in there, then copy in everything from the folder in step 3.
  5. Run Install.bat again.
'@
}

if (-not (Test-Path -LiteralPath "$win64\ue4ss\UE4SS.dll")) {
    Write-Host ''
    Write-Host 'This needs UE4SS v4.0.0, a free open-source mod loader (8.4 MB), from:'
    Write-Host "  $LOADER"
    if (-not (Confirm-Step 'Download and install it?')) { Stop-Setup 'Cancelled. Nothing was changed.' }
    $zip = "$env:TEMP\UE4SS_v4.0.0.zip"
    curl.exe -L --fail -o $zip $LOADER
    if ($LASTEXITCODE -ne 0) { Stop-Setup 'The download failed. Check your internet connection and try again.' }
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $LOADER_HASH) { Remove-Item -LiteralPath $zip; Stop-Setup 'The downloaded file is not the expected one, so nothing was installed.' }
    tar.exe -xf $zip -C $win64
    Remove-Item -LiteralPath $zip
    if (-not (Test-Path -LiteralPath "$win64\ue4ss\UE4SS.dll")) { Stop-Setup 'UE4SS could not be unpacked. Your antivirus may have blocked it.' }
}
# The earlier test version's remove tool could switch the loader off this way.
if (-not (Test-Path -LiteralPath "$win64\dwmapi.dll") -and (Test-Path -LiteralPath "$win64\dwmapi.dll.off")) { Rename-Item -LiteralPath "$win64\dwmapi.dll.off" 'dwmapi.dll' }

# An update that arrived by itself can be newer than this download. It is kept.
$number = [int]([IO.File]::ReadAllText("$new\current.txt"))
$have = 0
if (Test-Path -LiteralPath "$here\current.txt") { $have = [int]([IO.File]::ReadAllText("$here\current.txt")) }
New-Item -ItemType Directory -Force "$here\Scripts", "$here\versions" | Out-Null
if (Test-Path -LiteralPath "$here\versions\$number") { Remove-Item -LiteralPath "$here\versions\$number" -Recurse -Force -Confirm:$false }
Copy-Item -LiteralPath "$new\versions\$number" "$here\versions\$number" -Recurse
Copy-Item -LiteralPath "$new\Scripts\main.lua" "$here\Scripts\main.lua" -Force
Copy-Item -LiteralPath "$new\source.txt" "$here\source.txt" -Force
if ($have -le $number) { Copy-Item -LiteralPath "$new\current.txt" "$here\current.txt" -Force }
if (Test-Path -LiteralPath "$here\bad.txt") { Remove-Item -LiteralPath "$here\bad.txt" }
Copy-Item -LiteralPath "$new\enabled.txt" "$here\enabled.txt" -Force

# Moves over from the test versions (up to 15). Both must not run at the same time.
$before = "$mods\NetTest"
if (Test-Path -LiteralPath $before) {
    foreach ($f in 'settings.txt', 'recent.txt') { if ((Test-Path -LiteralPath "$before\$f") -and -not (Test-Path -LiteralPath "$here\$f")) { Copy-Item -LiteralPath "$before\$f" "$here\$f" } }
    Remove-Item -LiteralPath $before -Recurse -Force -Confirm:$false
    Write-Host 'Replaced the earlier test version. Your settings were kept.'
}
foreach ($f in 'Install Multiplayer Test.bat', 'Multiplayer Test.bat', 'FRIEND STEPS.txt') { if (Test-Path -LiteralPath "$Game\$f") { Remove-Item -LiteralPath "$Game\$f" } }
if (Test-Path -LiteralPath "$Game\NetTest_Setup\NetTest\Scripts\main.lua") { Remove-Item -LiteralPath "$Game\NetTest_Setup" -Recurse -Force -Confirm:$false }

Add-IniLines
Write-Host ''
Write-Host 'Installed. Start Only Up! from your Steam library and choose MULTIPLAYER.' -ForegroundColor Green
Write-Host 'From now on it updates itself when the game starts. You can delete this download.'
exit 0
