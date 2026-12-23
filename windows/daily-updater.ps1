# SPDX-License-Identifier: AGPL-3.0-or-later
# Daily Updater for Windows: three times a day (8 AM, 12 PM, 8 PM), installs the newest Windows versions
# of the programs on the GitHub accounts in your settings, and puts the newest
# Android apps on your phone when it is plugged in.
#
# Set it up: double-click install-windows.cmd (no administrator needed).
#   daily-updater.ps1              normal run (the daily task does this)
#   daily-updater.ps1 -Check       only look: say what would be updated
#   daily-updater.ps1 -NoPhone     skip the phone this time
#   daily-updater.ps1 -PhoneOnly   only update the phone
#   daily-updater.ps1 -Watch       phone watcher (runs in the background)
#   daily-updater.ps1 -Install     set up the daily task and the phone watcher
#   daily-updater.ps1 -Remove      take the tasks away (programs stay)
# It never uninstalls a program, from the computer or the phone.
param([switch]$Check, [switch]$NoPhone, [switch]$PhoneOnly, [switch]$Watch, [switch]$Install, [switch]$Remove)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$IsWin = [Environment]::OSVersion.Platform -eq 'Win32NT'
# This is the Windows version. (DAILY_UPDATER_TEST lets it run elsewhere for testing.)
if (-not $IsWin -and -not $env:DAILY_UPDATER_TEST) {
    if ($IsMacOS) { Write-Host 'Daily Updater does not support Mac.' }
    else { Write-Host 'This is the Windows version. On Linux, use get-daily-updater.sh from the GitHub page.' }
    exit 1
}
$Raw = 'https://raw.githubusercontent.com/jhdrummer3/daily-updater/main'
# The times the daily task runs. A self-update puts new times in place by itself.
$RunTimes = @('08:00', '12:00', '20:00')
$App = if ($env:DAILY_UPDATER_HOME) { $env:DAILY_UPDATER_HOME } else { Join-Path $env:LOCALAPPDATA 'DailyUpdater' }
$ConfDir = if ($env:DAILY_UPDATER_CONFDIR) { $env:DAILY_UPDATER_CONFDIR } else { Join-Path $env:APPDATA 'DailyUpdater' }
$Conf = Join-Path $ConfDir 'programs.conf'
$State = Join-Path $App 'state'
$Log = Join-Path $App 'log.txt'
$Programs = if ($env:DAILY_UPDATER_PROGRAMS) { $env:DAILY_UPDATER_PROGRAMS } else { Join-Path $env:LOCALAPPDATA 'Programs' }
New-Item -ItemType Directory -Force -Path $App, $State, $ConfDir | Out-Null

$Updated = New-Object System.Collections.ArrayList
$Problems = New-Object System.Collections.ArrayList
$Notes = New-Object System.Collections.ArrayList

function Say($Text) {
    Write-Host $Text
    Add-Content -Path $Log -Value ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text)
}
function Problem($Text) { Say "Problem: $Text"; [void]$Problems.Add($Text) }

function Notify($Title, $Text) {
    if ($Check -or -not $IsWin) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $n = New-Object System.Windows.Forms.NotifyIcon
        $n.Icon = [System.Drawing.SystemIcons]::Information
        $n.Visible = $true
        $n.ShowBalloonTip(10000, $Title, $(if ($Text) { $Text } else { ' ' }), 'Info')
        Start-Sleep -Seconds 8
        $n.Dispose()
    } catch { }
}

# ---------- set up and take away ----------
$Me = Join-Path $App 'daily-updater.ps1'
function Get-TaskAction($Extra) {
    New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Me`" $Extra"
}
if ($Remove) {
    foreach ($t in 'Daily Updater', 'Daily Updater phone watcher') {
        Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
    }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*daily-updater.ps1*-Watch*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Say 'Daily Updater is turned off. Your programs stay installed.'
    exit 0
}
if ($Install) {
    if ($PSCommandPath -and ((Resolve-Path $PSCommandPath).Path -ne $Me)) { Copy-Item -Force $PSCommandPath $Me }
    if (-not (Test-Path $Conf)) {
        $Example = if ($PSCommandPath) { Join-Path (Split-Path $PSCommandPath) 'programs.conf' } else { '' }
        if ($Example -and (Test-Path $Example)) { Copy-Item $Example $Conf }
        else { Invoke-WebRequest -UseBasicParsing -Uri "$Raw/programs.conf" -OutFile $Conf }
        Say "Your settings are in $Conf. Open it in Notepad to change them."
    }
    $Daily = $RunTimes | ForEach-Object { New-ScheduledTaskTrigger -Daily -At $_ }
    $Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    Register-ScheduledTask -TaskName 'Daily Updater' -Action (Get-TaskAction '') -Trigger $Daily -Settings $Settings -Description 'Installs the newest versions of your programs and phone apps three times a day: 8 AM, 12 PM and 8 PM.' -Force | Out-Null
    $Logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $WSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName 'Daily Updater phone watcher' -Action (Get-TaskAction '-Watch') -Trigger $Logon -Settings $WSettings -Description 'Updates the apps on your phone when you plug it in.' -Force | Out-Null
    Start-ScheduledTask -TaskName 'Daily Updater phone watcher'
    Say 'Daily Updater is set up. It runs every day at 8 in the morning, 12 noon and 8 in the evening, or soon after the computer starts if it was off then.'
    Say 'When you plug in your phone with USB debugging on, its apps update right away.'
    Say "Your last report is in $(Join-Path $App 'last-run.txt')."
    exit 0
}

# ---------- read the settings ----------
if (-not (Test-Path $Conf)) {
    $Here = if ($PSCommandPath) { Join-Path (Split-Path $PSCommandPath) 'programs.conf' } else { '' }
    if ($Here -and (Test-Path $Here)) { $Conf = $Here } else { Write-Host "No settings found. Run install-windows.cmd first."; exit 1 }
}
$WinOwners = @(); $WinRepos = @(); $AndroidOwners = @(); $Never = @(); $PhoneUsb = ''; $PhoneWifi = ''
foreach ($line in Get-Content $Conf) {
    $parts = @($line.Trim() -split '\s+' | Where-Object { $_ })
    if ($parts.Count -eq 0 -or $parts[0].StartsWith('#')) { continue }
    $rest = @($parts | Select-Object -Skip 1)
    switch ($parts[0]) {
        'windows-owners' { $WinOwners = $rest }
        'windows-repo' { $WinRepos += $rest }
        'android-owners' { $AndroidOwners = $rest }
        'never' { $Never = $rest | ForEach-Object { $_.ToLower() } }
        'phone-usb' { if ($rest.Count) { $PhoneUsb = $rest[0] } }
        'phone-wifi' { if ($rest.Count) { $PhoneWifi = $rest[0] } }
    }
}
# Your settings file is a copy made on the first day, so it misses names added
# to the never list later. These always count too (keep them the same as the
# never line in programs.conf).
$Never = @($Never) + @('open-road-trucker', 'road-ready', 'lifepulse-atlas', 'com.carolweeks.lifepulse', 'pet-pals', 'com.carolweeks.petpals')
function Test-Never($Name) { $Never -contains (($Name -split '/')[-1]).ToLower() }

# ---------- adb, for the phone ----------
function Find-Adb {
    $c = Get-Command adb -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $spots = @((Join-Path $App 'platform-tools\adb.exe'))
    if ($env:LOCALAPPDATA) { $spots += Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe' }
    foreach ($p in $spots) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    if (-not $IsWin) { return $null }
    try {
        Say "Downloading Google's adb tool for the phone, about 7 MB. This happens once."
        $z = Join-Path $App 'platform-tools.zip'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile $z
        Expand-Archive -Force -Path $z -DestinationPath $App
        Remove-Item -Force $z
        return (Join-Path $App 'platform-tools\adb.exe')
    } catch { return $null }
}
function Get-Phones($Adb) {
    @(& $Adb devices 2>$null | Select-Object -Skip 1 | ForEach-Object {
        $f = $_ -split '\s+'
        if ($f.Count -ge 2 -and $f[1] -eq 'device') { $f[0] }
    })
}

# ---------- phone watcher ----------
if ($Watch) {
    $Adb = $null
    while (-not $Adb) {
        if ($AndroidOwners.Count -eq 0) { Write-Host 'The phone part is off in the settings.'; exit 0 }
        $Adb = Find-Adb
        if (-not $Adb) { Start-Sleep -Seconds 3600 }
    }
    & $Adb start-server 2>$null | Out-Null
    $Before = @(Get-Phones $Adb | Where-Object { $_ -notmatch ':' })
    $Every = if ($env:PHONE_WATCH_SECONDS) { [int]$env:PHONE_WATCH_SECONDS } else { 5 }
    Write-Host "Phone watcher started. Phones connected now: $(if ($Before.Count) { $Before -join ', ' } else { 'none' })."
    while ($true) {
        Start-Sleep -Seconds $Every
        $Now = @(Get-Phones $Adb | Where-Object { $_ -notmatch ':' })
        foreach ($s in $Now) {
            if ($Before -contains $s) { continue }
            if ($PhoneUsb -and $s -ne $PhoneUsb) { Write-Host "Phone $s was plugged in, but it is not the phone in the settings."; continue }
            Write-Host "Phone $s was plugged in. Updating its apps."
            $ps = if ($IsWin) { 'powershell.exe' } else { 'pwsh' }
            & $ps -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -PhoneOnly
            $Now = @(Get-Phones $Adb | Where-Object { $_ -notmatch ':' })
        }
        $Before = $Now
    }
}

# ---------- only one run at a time ----------
$Mutex = New-Object System.Threading.Mutex($false, 'DailyUpdaterRun')
$Wait = if ($PhoneOnly) { [TimeSpan]::FromHours(3) } else { [TimeSpan]::Zero }
try { $Got = $Mutex.WaitOne($Wait) } catch [System.Threading.AbandonedMutexException] { $Got = $true }
if (-not $Got) { Write-Host 'Daily Updater is already running. Try again when it is finished.'; exit 0 }

# What machine this is, worked out fresh on every run.
$Arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } elseif ($env:PROCESSOR_ARCHITECTURE) { $env:PROCESSOR_ARCHITECTURE } else { [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() }
$Machine = try { $os = Get-CimInstance Win32_OperatingSystem; "$($os.Caption) $($os.Version), $Arch processor" } catch { "$([Environment]::OSVersion.VersionString), $Arch processor" }
Say "Daily Updater started$(if ($Check) { ', check only' })."
Say "This computer: $Machine."

# ---------- Daily Updater keeps itself up to date ----------
# It updates itself first, on every run (also phone-only runs). When there is
# a new version, it starts that version right away for this same run.
if (-not $Check -and -not $env:DAILY_UPDATER_RESTARTED -and $IsWin -and (Test-Path $Me)) {
    $New = Join-Path $App 'daily-updater.new.ps1'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "$Raw/windows/daily-updater.ps1" -OutFile $New
        $toks = $null; $errs = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($New, [ref]$toks, [ref]$errs)
        if (-not $errs -and (Get-FileHash $New).Hash -ne (Get-FileHash $Me).Hash) {
            Move-Item -Force $New $Me
            Say 'Daily Updater updated itself. Starting the new version.'
            $Pass = @()
            if ($NoPhone) { $Pass += '-NoPhone' }
            if ($PhoneOnly) { $Pass += '-PhoneOnly' }
            $env:DAILY_UPDATER_RESTARTED = '1'
            $Mutex.ReleaseMutex()
            & powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $Me @Pass
            exit $LASTEXITCODE
        }
    } catch { Say "Could not check for a new Daily Updater: $($_.Exception.Message)" }
    Remove-Item -Force $New -ErrorAction SilentlyContinue
}
if ($env:DAILY_UPDATER_RESTARTED -and -not $Check) {
    [void]$Updated.Add('Daily Updater itself')
    # Put this version's run times in place. Changing the task does not stop
    # a run that is going on now.
    try {
        $Task = Get-ScheduledTask -TaskName 'Daily Updater' -ErrorAction Stop
        $Have = @($Task.Triggers | ForEach-Object { ([datetime]$_.StartBoundary).ToString('HH:mm') } | Sort-Object)
        if (($Have -join ',') -ne (($RunTimes | Sort-Object) -join ',')) {
            $Daily = $RunTimes | ForEach-Object { New-ScheduledTaskTrigger -Daily -At $_ }
            Set-ScheduledTask -TaskName 'Daily Updater' -Trigger $Daily | Out-Null
            Say "Daily Updater now runs every day at $($RunTimes -join ', ')."
        }
    } catch { Problem "could not change the run times of the Daily Updater task: $($_.Exception.Message)" }
}

# ---------- GitHub ----------
$Headers = @{ 'User-Agent' = 'daily-updater'; 'Accept' = 'application/vnd.github+json' }
$Cache = Join-Path $State 'releases.json'
$Known = @{}
if (Test-Path $Cache) {
    try { (Get-Content -Raw $Cache | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $Known[$_.Name] = $_.Value } } catch { }
}
$Limited = $false
function Get-GitHub($Path) {
    if ($script:Limited) { return $null }
    try { return Invoke-RestMethod -Headers $Headers -Uri "https://api.github.com/$Path" }
    catch {
        $code = 0
        try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 403 -or $code -eq 429) {
            $script:Limited = $true
        }
        return $null
    }
}

# Every repo on the accounts. Forks are skipped: they are copies of someone
# else's repo. The GitHub API is asked first; if it says to slow down (it
# allows 60 questions an hour without a login), the website is read instead.
function Get-Web($Url) {
    try { return Invoke-WebRequest -UseBasicParsing -Headers @{ 'User-Agent' = 'daily-updater' } -Uri $Url } catch { return $null }
}
$Owners = @($WinOwners + $AndroidOwners + ($WinRepos | ForEach-Object { ($_ -split '/')[0] }) | Select-Object -Unique)
$Repos = New-Object System.Collections.ArrayList
foreach ($o in $Owners) {
    $before = $Repos.Count
    for ($page = 1; $page -lt 10; $page++) {
        $list = Get-GitHub "users/$o/repos?per_page=100&page=$page"
        if (-not $list) { break }
        foreach ($r in $list) { if (-not $r.fork -and -not (Test-Never $r.full_name)) { [void]$Repos.Add([pscustomobject]@{ full_name = $r.full_name; owner = $o }) } }
        if (@($list).Count -lt 100) { break }
    }
    if ($Repos.Count -eq $before) {
        # The website lists 30 repos a page; type=source leaves out forks.
        for ($page = 1; $page -lt 20; $page++) {
            $w = Get-Web "https://github.com/${o}?tab=repositories&type=source&page=$page"
            if (-not $w) { break }
            $names = @([regex]::Matches($w.Content, "href=""/$o/([A-Za-z0-9._-]+)""[^>]*itemprop=""name codeRepository""") | ForEach-Object { $_.Groups[1].Value })
            if ($names.Count -eq 0) { break }
            foreach ($n in $names) { if (-not (Test-Never $n)) { [void]$Repos.Add([pscustomobject]@{ full_name = "$o/$n"; owner = $o }) } }
            if ($names.Count -lt 30) { break }
        }
    }
}
if ($Repos.Count -eq 0) { Problem 'could not get the list of repos from GitHub.' }

# The newest release of each repo, read from the website: "releases/latest"
# leads to the newest tag, and its file list is fetched only when the tag is
# new since the last run.
function Get-Release($r) {
    $k = $r.full_name
    $old = $Known[$k]
    $w = Get-Web "https://github.com/$k/releases/latest"
    if (-not $w) { if ($old) { return $old }; return [pscustomobject]@{ tag = ''; assets = @() } }
    $final = ''
    try { $final = $w.BaseResponse.ResponseUri.AbsoluteUri } catch { }
    if (-not $final) { try { $final = $w.BaseResponse.RequestMessage.RequestUri.AbsoluteUri } catch { } }
    if ($final -notmatch '/releases/tag/([^/?#]+)') {
        $info = [pscustomobject]@{ tag = ''; assets = @() }
    } else {
        $tag = [uri]::UnescapeDataString($Matches[1])
        if ($old -and $old.tag -eq $tag) { return $old }
        $list = Get-Web "https://github.com/$k/releases/expanded_assets/$tag"
        if (-not $list) { if ($old) { return $old }; return [pscustomobject]@{ tag = ''; assets = @() } }
        $assets = @([regex]::Matches($list.Content, 'href="(/[^"]+/releases/download/[^"]+)"') | ForEach-Object {
            $u = $_.Groups[1].Value
            [pscustomobject]@{ name = [uri]::UnescapeDataString(($u -split '/')[-1]); url = "https://github.com$u" }
        } | Sort-Object url -Unique)
        $info = [pscustomobject]@{ tag = $tag; assets = $assets }
    }
    $Known[$k] = $info
    return $info
}
# The same program on two accounts: the same file name, version left out.
function Get-AppKey($Name) {
    ($Name.ToLower() -replace '-v?[0-9][0-9.]*(?=[-.])', '' -replace '-debug(?=\.apk$)', '' -replace '-(setup\.exe|windows\.zip|win64\.zip|win\.zip)$', '' -replace '\.apk$', '')
}
# Is version $A newer than version $B? (v1.5.1 is newer than v1.5.0)
function Test-Newer($A, $B) {
    $x = @([regex]::Matches("$A", '\d+') | ForEach-Object { [long]$_.Value }) + @(0, 0, 0, 0, 0, 0)
    $y = @([regex]::Matches("$B", '\d+') | ForEach-Object { [long]$_.Value }) + @(0, 0, 0, 0, 0, 0)
    for ($i = 0; $i -lt 6; $i++) { if ($x[$i] -ne $y[$i]) { return $x[$i] -gt $y[$i] } }
    return $false
}
function Read-Done($File) { $p = Join-Path $State $File; if (Test-Path $p) { @(Get-Content $p) } else { @() } }
function Add-Done($File, $Line) { if (-not $Check) { Add-Content -Path (Join-Path $State $File) -Value $Line } }

# ---------- Windows programs ----------
function Install-Windows($Repo, $Tag, $Asset, $Tmp) {
    $file = Join-Path $Tmp $Asset.name
    Say "Downloading $($Asset.name) from $Repo."
    Invoke-WebRequest -UseBasicParsing -Uri $Asset.url -OutFile $file
    if ($Asset.name -match '\.exe$') {
        $p = Start-Process -FilePath $file -ArgumentList '/S' -PassThru
        if (-not $p.WaitForExit(1800000)) { try { $p.Kill() } catch { }; throw 'the installer did not finish within 30 minutes' }
        if ($p.ExitCode -ne 0) { throw "the installer stopped with code $($p.ExitCode)" }
    } else {
        $name = ($Repo -split '/')[-1]
        $dest = Join-Path $Programs $name
        $unz = Join-Path $Tmp "$name-unzipped"
        Expand-Archive -Force -Path $file -DestinationPath $unz
        # A zip with one folder inside: use that folder.
        $inner = @(Get-ChildItem $unz)
        if ($inner.Count -eq 1 -and $inner[0].PSIsContainer) { $unz = $inner[0].FullName }
        if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
        New-Item -ItemType Directory -Force -Path $Programs | Out-Null
        Move-Item $unz $dest
        $skip = '^(unins|crashpad|notification_helper|elevate|unitycrashhandler|vc_redist|dxsetup)'
        $exes = @(Get-ChildItem $dest -Filter *.exe | Where-Object { $_.Name.ToLower() -notmatch $skip })
        $want = (Get-AppKey $Asset.name) -replace '[^a-z0-9]', ''
        $exe = $exes | Where-Object { ($_.BaseName.ToLower() -replace '[^a-z0-9]', '') -eq $want } | Select-Object -First 1
        if (-not $exe) { $exe = $exes | Sort-Object Length -Descending | Select-Object -First 1 }
        if ($exe -and $IsWin) {
            $title = (Get-Culture).TextInfo.ToTitleCase(($name -replace '-', ' '))
            $sh = New-Object -ComObject WScript.Shell
            $lnk = $sh.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) "$title.lnk"))
            $lnk.TargetPath = $exe.FullName
            $lnk.WorkingDirectory = $dest
            $lnk.Save()
        }
    }
}

if (-not $PhoneOnly -and ($WinOwners.Count -or $WinRepos.Count)) {
    Say 'Looking for new Windows versions.'
    $Done = Read-Done 'windows-installed.txt'
    $Seen = @{}
    $Todo = New-Object System.Collections.ArrayList
    $Order = @($WinOwners + ($WinRepos | ForEach-Object { ($_ -split '/')[0] }) | Select-Object -Unique)
    # Only Windows files: a Windows installer or a Windows zip, never Linux,
    # Mac or Android files. The same program on two accounts: the newest
    # release wins (the first account when they are equal).
    $Best = [ordered]@{}
    foreach ($o in $Order) {
        foreach ($r in ($Repos | Where-Object { $_.owner -eq $o })) {
            if (-not ($WinOwners -contains $o) -and -not ($WinRepos -contains $r.full_name)) { continue }
            if ($r.full_name -match '/daily-updater$') { continue }  # it keeps itself up to date
            $rel = Get-Release $r
            if (-not $rel.tag) { continue }
            $win = @($rel.assets | Where-Object { $_.name -notmatch '(?i)(linux|mac|darwin|osx|android|source|\.apk$)' })
            # Programs built for ARM processors do not run on ordinary (x64) Windows.
            if ($Arch -notmatch 'ARM') { $win = @($win | Where-Object { $_.name -notmatch '(?i)(arm64|aarch64)' }) }
            $a = @($win | Where-Object { $_.name -match '(?i)setup.*\.exe$' }) + @($win | Where-Object { $_.name -match '(?i)(windows|win64|win32|-win)[^/]*\.zip$' })
            if ($a.Count -eq 0) { continue }
            $k = Get-AppKey $a[0].name
            $c = @($r.full_name, $rel.tag, $a[0])
            if (-not $Best.Contains($k) -or (Test-Newer $rel.tag $Best[$k][1])) { $Best[$k] = $c }
        }
    }
    foreach ($c in $Best.Values) {
        if ($Done -contains "$($c[0]) $($c[1])") { continue }
        [void]$Todo.Add($c)
    }
    if ($Todo.Count -eq 0) { Say 'Every Windows program is up to date.' }
    $Tmp = Join-Path ([IO.Path]::GetTempPath()) ('daily-updater-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $Tmp | Out-Null
    foreach ($t in $Todo) {
        $repo, $tag, $asset = $t
        if ($Check) { Say "$repo would be installed: $($asset.name) $tag."; continue }
        try {
            Install-Windows $repo $tag $asset $Tmp
            Add-Done 'windows-installed.txt' "$repo $tag"
            [void]$Updated.Add("$(($repo -split '/')[-1]) $tag")
            Say "$repo $tag installed."
        } catch { Problem "$repo $tag did not install: $($_.Exception.Message)" }
    }
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $Tmp
}

# ---------- the phone ----------
$Serial = ''
$PhoneTodo = New-Object System.Collections.ArrayList
if (-not $NoPhone -and $AndroidOwners.Count) {
    Say 'Looking for new Android releases.'
    $Done = Read-Done 'android-installed.txt'
    $Releases = New-Object System.Collections.ArrayList
    foreach ($o in $AndroidOwners) {
        foreach ($r in ($Repos | Where-Object { $_.owner -eq $o })) {
            $rel = Get-Release $r
            $apk = @($rel.assets | Where-Object { $_.name -match '(?i)\.apk$' }) | Select-Object -First 1
            if ($rel.tag -and $apk) { [void]$Releases.Add(@($r.full_name, $rel.tag, $apk)) }
        }
    }
    # The same app on two accounts: the newest release is tried first.
    $Releases = @($Releases | Sort-Object -Property @{ Expression = { Get-AppKey $_[2].name } }, @{ Expression = { $t = @([regex]::Matches($_[1], '\d+') | ForEach-Object { '{0:D8}' -f [long]$_.Value }); ($t + @('00000000') * 6)[0..5] -join '.' }; Descending = $true })
    $Have = @{}
    foreach ($x in $Releases) { if ($Done -contains "$($x[0]) $($x[1])") { $Have[(Get-AppKey $x[2].name)] = $true } }
    foreach ($x in $Releases) { if (-not $Have[(Get-AppKey $x[2].name)]) { [void]$PhoneTodo.Add($x) } }
    $Apps = @($PhoneTodo | ForEach-Object { Get-AppKey $_[2].name } | Select-Object -Unique).Count
    if ($PhoneTodo.Count -eq 0) { Say 'The phone already has every newest release.' }
    elseif ($Check) { foreach ($x in $PhoneTodo) { Say "Phone would get $($x[2].name) $($x[1]) from $($x[0])." } }
    else {
        $Adb = Find-Adb
        if ($Adb) {
            $list = Get-Phones $Adb
            if ($PhoneUsb -and $list -contains $PhoneUsb) { $Serial = $PhoneUsb }
            elseif (-not $PhoneUsb) { $Serial = @($list | Where-Object { $_ -notmatch ':' }) | Select-Object -First 1 }
            if (-not $Serial -and $PhoneWifi) {
                & $Adb connect $PhoneWifi 2>$null | Out-Null
                if ((Get-Phones $Adb) -contains $PhoneWifi) { $Serial = $PhoneWifi }
            }
        }
        if (-not $Serial) {
            [void]$Notes.Add("The phone was not connected, so $Apps apps wait. Plug it in with USB debugging on.")
            Say 'The phone is not connected.'
        } else {
            Say "Phone found ($Serial). Checking $Apps apps."
            Notify "Updating $Apps apps on your phone" 'Please keep the phone connected until Daily Updater says it is done.'
            $Tmp = Join-Path ([IO.Path]::GetTempPath()) ('daily-updater-' + [Guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $Tmp | Out-Null
            $GotApp = @{}
            foreach ($x in $PhoneTodo) {
                $repo, $tag, $apk = $x
                $k = Get-AppKey $apk.name
                if ($GotApp[$k]) { Add-Done 'android-installed.txt' "$repo $tag"; continue }
                $f = Join-Path $Tmp $apk.name
                try { Invoke-WebRequest -UseBasicParsing -Uri $apk.url -OutFile $f }
                catch { Problem "could not download $($apk.name) from $repo."; continue }
                $res = (& $Adb -s $Serial install -r $f 2>&1 | Select-Object -Last 1) -as [string]
                if ($res -like 'Success*') {
                    $GotApp[$k] = $true
                    Add-Done 'android-installed.txt' "$repo $tag"
                    [void]$Updated.Add("phone: $($apk.name) $tag")
                    Say "Phone: installed $($apk.name) $tag from $repo."
                } elseif ($res -match 'UPDATE_INCOMPATIBLE|signatures') {
                    Add-Done 'android-installed.txt' "$repo $tag"
                    [void]$Notes.Add("Phone: $($apk.name) from $repo is signed differently from the copy on the phone, so it was skipped.")
                } elseif ($res -match 'VERSION_DOWNGRADE') {
                    Add-Done 'android-installed.txt' "$repo $tag"
                    [void]$Notes.Add("Phone: the phone already has a newer $($apk.name), so it was left alone.")
                } else { Problem "phone did not install $($apk.name) from ${repo}: $res" }
                Remove-Item -Force -ErrorAction SilentlyContinue $f
            }
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $Tmp
        }
    }
}

# Remember what GitHub said, for the next run.
if (-not $Check) { [pscustomobject]$Known | ConvertTo-Json -Depth 5 | Set-Content -Path $Cache -Encoding UTF8 }

# ---------- the report ----------
$Summary = Join-Path $App 'last-run.txt'
$out = New-Object System.Collections.ArrayList
[void]$out.Add("Daily Updater, $(Get-Date -Format 'dddd MMMM d, yyyy \a\t h:mm tt').")
[void]$out.Add("This computer: $Machine.")
if ($Check) { [void]$out.Add('Check only. Nothing was changed.') }
if ($Updated.Count) { [void]$out.Add('Updated:'); $Updated | ForEach-Object { [void]$out.Add("- $_") } }
else { [void]$out.Add('Nothing new was installed.') }
if ($Problems.Count) { [void]$out.Add('Problems:'); $Problems | ForEach-Object { [void]$out.Add("- $_") } }
if ($Notes.Count) { [void]$out.Add('Notes:'); $Notes | ForEach-Object { [void]$out.Add("- $_") } }
[void]$out.Add("Full log: $Log")
$out | Set-Content -Path $Summary -Encoding UTF8
$out | ForEach-Object { Write-Host $_ }
Add-Content -Path $Log -Value $out

function Get-NotifyList($Items) {
    $list = @($Items | Select-Object -First 12)
    if ($Items.Count -gt 12) { $list += "and $($Items.Count - 12) more." }
    return ($list -join "`n")
}
if ($Updated.Count -or $Problems.Count) {
    $msg = "$($Updated.Count) updated"
    if ($Problems.Count) { $msg += ", $($Problems.Count) problems" }
    if ($PhoneOnly) { $msg = "phone done, $msg" }
    $body = ''
    if ($Updated.Count) { $body += "Updated:`n$(Get-NotifyList $Updated)`n" }
    if ($Problems.Count) { $body += "Problems:`n$(Get-NotifyList $Problems)`n" }
    $body += "Details are in $Summary"
    Notify "Daily Updater: $msg" $body
} elseif ($PhoneOnly) {
    if ($Serial -or $PhoneTodo.Count -eq 0) { Notify 'Daily Updater: your phone has every newest app' '' }
    else { Notify 'Daily Updater: could not reach the phone' 'Check that USB debugging is allowed on the phone.' }
} else {
    Notify 'Daily Updater: no new updates' 'Everything is already up to date. Next check at 8 AM, 12 PM or 8 PM.'
}
$Mutex.ReleaseMutex()
if ($Problems.Count) { exit 1 }
