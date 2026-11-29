[CmdletBinding()]
param(
    [string]$FlutterRoot = $env:FLUTTER_ROOT,
    [string]$AndroidSdkRoot = $(if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } else { $env:ANDROID_HOME })
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

function Resolve-ToolPath([string[]]$Candidates, [string]$CommandName, [string]$ToolName) {
    $command = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    foreach ($candidate in $Candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $resolved = Resolve-Path -LiteralPath $candidate -ErrorAction SilentlyContinue
        if ($resolved) { return $resolved.Path }
    }
    throw "Unable to locate required $ToolName. Set the corresponding SDK environment variable or add $CommandName to PATH."
}

$adbCandidates = @(
    if ($AndroidSdkRoot) { Join-Path $AndroidSdkRoot 'platform-tools\adb.exe' }
    if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe' }
)
$adb = Resolve-ToolPath $adbCandidates 'adb' 'Android SDK adb'
$flutterCandidates = @(
    if ($FlutterRoot) { Join-Path $FlutterRoot 'bin\flutter.bat' }
    if ($env:USERPROFILE) {
        Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Filter 'flutter*' -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName 'bin\flutter.bat' }
    }
)
$flutter = Resolve-ToolPath $flutterCandidates 'flutter' 'Flutter SDK'
$runId = ([Guid]::NewGuid().ToString('N')).Substring(0,12)
# Generated only in this process; never printed, logged, or passed as an argument.
# Lowercase letters and digits are intentionally used because Android keyevents
# reproduce these characters exactly. The disposable host does not require symbols.
$password = 'u' + ([Guid]::NewGuid().ToString('N')) + '9'
$env:P62_MOBILE_UI_PASSWORD = $password
$control = Join-Path $env:USERPROFILE "NgocTrang-Test-Logs\p62-mobile-ui-control-$runId.txt"
$runnerOut = Join-Path $env:USERPROFILE "NgocTrang-Test-Logs\p62-mobile-ui-runner-$runId.out.log"
$runnerErr = Join-Path $env:USERPROFILE "NgocTrang-Test-Logs\p62-mobile-ui-runner-$runId.err.log"
$runner = Join-Path $root 'etc\scripts\verify-p62-tenant-native-read.ps1'
$uiXmlPath = Join-Path $env:TEMP "p62-ui-$runId.xml"
$runnerProc = $null
$deviceSerial = $null
$adbReverseConfigured = $false
function Invoke-Adb([string[]]$Arguments) {
    if ([string]::IsNullOrWhiteSpace($deviceSerial)) { throw 'ADB device serial was not established.' }
    $fullArguments = @('-s', $deviceSerial) + $Arguments
    & $adb @fullArguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "ADB command failed for device ${deviceSerial}: $($Arguments -join ' ')" }
}
function Get-UiXml {
    Invoke-Adb @('shell','uiautomator','dump','/sdcard/p62-ui.xml')
    Invoke-Adb @('pull','/sdcard/p62-ui.xml',$uiXmlPath)
    if (-not (Test-Path -LiteralPath $uiXmlPath)) { throw 'Unable to retrieve UI XML from emulator.' }
    return [System.IO.File]::ReadAllText($uiXmlPath, [System.Text.Encoding]::UTF8)
}
function Assert-SingleEmulator {
    $lines = @(& $adb devices -l)
    if ($LASTEXITCODE -ne 0) { throw 'Unable to query connected Android devices.' }
    $online = @(
        foreach ($line in $lines) {
            if ($line -match '^(\S+)\s+device\s') { $matches[1] }
        }
    )
    if ($online.Count -ne 1) {
        throw "P62 gate requires exactly one authorized online emulator; found $($online.Count)."
    }
    $script:deviceSerial = [string]$online[0]
    if ($script:deviceSerial -notmatch '^emulator-') {
        throw "P62 gate requires an emulator device, found serial $script:deviceSerial."
    }
}
function Tap-UiClass([string]$Xml, [string]$ClassName, [int]$Index, [bool]$WideOnly = $false) {
    $document = [xml]$Xml
    $matches = @()
    foreach ($node in $document.SelectNodes("//*")) {
        if ($node.GetAttribute("class") -ne $ClassName) { continue }
        if ($node.GetAttribute("clickable") -ne "true") { continue }
        $bounds = [regex]::Matches($node.GetAttribute("bounds"), "\d+") | ForEach-Object Value
        if ($bounds.Count -ne 4) { continue }
        if ($WideOnly -and ([int]$bounds[2] - [int]$bounds[0]) -lt 500) { continue }
        $matches += ,$bounds
    }
    if ($Index -ge $matches.Count) { throw "UI class node not found: $ClassName index=$Index" }
    $bounds = $matches[$Index]
    $x = [int](([int]$bounds[0] + [int]$bounds[2]) / 2)
    $y = [int](([int]$bounds[1] + [int]$bounds[3]) / 2)
    Invoke-Adb @("shell","input","tap",$x,$y)
    Start-Sleep -Milliseconds 750
}
function Tap-Text([string]$Xml, [string]$Text) {
    $document = [xml]$Xml
    foreach ($node in $document.SelectNodes("//*")) {
        foreach ($attribute in @("text", "content-desc")) {
            $attributeValue = $node.GetAttribute($attribute)
            if ($attributeValue -and $attributeValue.Contains($Text)) {
                $bounds = [regex]::Matches($node.GetAttribute("bounds"), "\d+") | ForEach-Object Value
                if ($bounds.Count -eq 4) {
                    $x = [int](([int]$bounds[0] + [int]$bounds[2]) / 2)
                    $y = [int](([int]$bounds[1] + [int]$bounds[3]) / 2)
                    Invoke-Adb @("shell","input","tap",$x,$y)
                    return
                }
            }
        }
    }
    throw "UI text node not found: $Text"
}
function Tap-PasswordInput([string]$Xml) {
    $document = [xml]$Xml
    foreach ($node in $document.SelectNodes("//*")) {
        if ($node.GetAttribute("class") -ne "android.widget.EditText" -or
            $node.GetAttribute("password") -ne "true") {
            continue
        }
        $bounds = [regex]::Matches($node.GetAttribute("bounds"), "\d+") | ForEach-Object Value
        if ($bounds.Count -ne 4) { continue }
        $x = [int](([int]$bounds[0] + [int]$bounds[2]) / 2)
        $y = [int](([int]$bounds[1] + [int]$bounds[3]) / 2)
        Invoke-Adb @("shell","input","tap",$x,$y)
        return
    }
    throw 'Password input node not found in UI XML.'
}
function Send-Ascii([string]$Text) {
    foreach ($ch in $Text.ToCharArray()) {
        if ($ch -cmatch '[a-z]') {
            Invoke-Adb @('shell','input','keyevent',(29 + [int][char]$ch - [int][char]'a'))
        } elseif ($ch -cmatch '[0-9]') {
            Invoke-Adb @('shell','input','keyevent',(7 + [int][char]$ch - [int][char]'0'))
        } elseif ($ch -eq '-') {
            Invoke-Adb @('shell','input','keyevent',69)
        } else {
            throw "Unsupported deterministic UI input character: $ch"
        }
        Start-Sleep -Milliseconds 35
    }
}
try {
    Assert-SingleEmulator
    $runnerProc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-File',$runner,'-RunId',$runId,'-HostPort','44322','-MobileUi','-MobileUiControlPath',$control) -PassThru -RedirectStandardOutput $runnerOut -RedirectStandardError $runnerErr
    $ready = $false
    $deadline = (Get-Date).AddMinutes(8)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-Process -Id $runnerProc.Id -ErrorAction SilentlyContinue)) { throw 'P62 runner exited before fixture readiness.' }
        if (Test-Path $runnerOut) {
            $tail = Get-Content $runnerOut -Tail 10
            $joined = $tail -join "`n"
            if ($joined -match 'Mobile UI fixture ready') { $ready = $true; break }
            if ($joined -match 'FAIL') { throw 'P62 runner failed before fixture readiness.' }
        }
        Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw 'Timed out waiting for P62 fixture.' }
    Invoke-Adb @('reverse','tcp:44322','tcp:44322')
    $adbReverseConfigured = $true
    Push-Location (Join-Path $root 'mobile\ngoctrangbuilding_app')
    try {
        & $flutter build apk --debug --dart-define=NGOC_TRANG_API_BASE_URL=https://localhost:44322 --dart-define=NGOC_TRANG_DISPOSABLE_TLS=true --no-pub
        if ($LASTEXITCODE -ne 0) { throw 'Flutter debug APK build failed.' }
    } finally { Pop-Location }
    $apk = Join-Path $root 'mobile\ngoctrangbuilding_app\build\app\outputs\flutter-apk\app-debug.apk'
    Invoke-Adb @('install','-r',$apk)
    Invoke-Adb @('shell','pm','clear','com.example.ngoctrangbuilding_app')
    Invoke-Adb @('shell','am','force-stop','com.example.ngoctrangbuilding_app')
    Invoke-Adb @('shell','am','start','-n','com.example.ngoctrangbuilding_app/.MainActivity')
    Start-Sleep -Seconds 5
    $xml = Get-UiXml
    Tap-UiClass $xml "android.widget.EditText" 0 $true
    Send-Ascii "tenant-a-$runId"
    $xml = Get-UiXml
    Tap-PasswordInput $xml
    Send-Ascii $password
    Start-Sleep -Seconds 1
    $xml = Get-UiXml
    Tap-UiClass $xml "android.widget.Button" 0 $true
    Start-Sleep -Seconds 3
    $chooserReady = $false
    for ($attempt = 0; $attempt -lt 6; $attempt++) {
        $xml = Get-UiXml
        if ($xml -match 'Synthetic Account One') {
            $chooserReady = $true
            break
        }
        Start-Sleep -Seconds 2
    }
    if (-not $chooserReady) { throw 'Tenant account chooser did not render after backend login.' }
    Tap-Text $xml 'Synthetic Account One'
    Start-Sleep -Seconds 4
    $xml = Get-UiXml
    if ($xml -notmatch 'P62-RA1-' -or $xml -match 'Ngoc Trang Building') { throw 'Tenant overview did not render after account selection.' }
    $evidence = Join-Path $env:USERPROFILE "NgocTrang-Test-Logs\p62-mobile-ui-$runId.png"
    $remote = '/sdcard/p62-mobile-ui.png'
    Invoke-Adb @('shell','screencap','-p',$remote)
    Invoke-Adb @('pull',$remote,$evidence)
    if (-not (Test-Path -LiteralPath $evidence)) { throw 'UI screenshot evidence was not created.' }
    Set-Content -LiteralPath $control -Value 'PASS' -Encoding utf8
    if (-not $runnerProc.HasExited) {
        if (-not $runnerProc.WaitForExit(660000)) {
            throw 'P62 native runner did not finish after the UI gate acknowledged PASS.'
        }
    }
    # Read the exit code only after a blocking wait. A refreshed Process object
    # can expose an empty ExitCode briefly on Windows PowerShell even though the
    # redirected runner logs already show that the child has finished.
    $runnerProc.WaitForExit()
    $runnerExitCode = [int]$runnerProc.ExitCode
    if ($runnerExitCode -ne 0) {
        throw "P62 native runner failed after the UI gate acknowledged PASS (exit code $runnerExitCode); see $runnerErr."
    }
    Write-Output "P62 Mobile UI gate PASS. RunId=$runId Screenshot=$evidence RunnerLog=$runnerOut"
} catch {
    Set-Content -LiteralPath $control -Value 'FAIL' -Encoding utf8
    throw
} finally {
    $password = $null
    Remove-Item Env:P62_MOBILE_UI_PASSWORD -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $uiXmlPath -Force -ErrorAction SilentlyContinue
    if ($adbReverseConfigured -and -not [string]::IsNullOrWhiteSpace($deviceSerial)) {
        try {
            & $adb -s $deviceSerial reverse --remove tcp:44322 | Out-Null
        } catch { }
    }
    if ($runnerProc) {
        try {
            $runnerProc.Refresh()
            if (-not $runnerProc.HasExited) {
                $runnerProc.WaitForExit(660000)
            }
        } catch { }
    }
}
