[CmdletBinding()]
param()

# P4.1 FRONTEND AUTH E2E — disposable local lane only.
# Real Host (Staging) + real OpenIddict password grant + real Vite dev proxy,
# against two throwaway databases on the EXISTING container bm-p21-pg-15432
# (127.0.0.1:15432). Never touches 15433 or 5432, never runs a production
# migration, never enables payOS, never performs a bank operation.
# The admin password is generated in-process, never echoed, never persisted.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$hostDir = Join-Path $root 'src\NgocTrangHouseManagementSystem.HttpApi.Host'
$frontendDir = Join-Path $root 'frontend'
$container = 'bm-p21-pg-15432'
$pgPassword = 'postgres' # this container's own disposable credential

$envNames = @(
    'ASPNETCORE_ENVIRONMENT','DOTNET_ENVIRONMENT','ASPNETCORE_URLS',
    'ConnectionStrings__Default','ConnectionStrings__BuildingManagement',
    'AuthServer__CertificatePassPhrase','NgocTrang__LocalBootstrap__AdminPassword',
    'VITE_PROXY_TARGET'
)
$oldEnv = @{}
foreach ($name in $envNames) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

$hostProcess = $null
$viteProcess = $null
try {
    $sha = (& git -C $root rev-parse HEAD | Out-String).Trim()
    if ([string]::IsNullOrWhiteSpace($sha)) { throw 'Cannot resolve HEAD.' }
    $branch = (& git -C $root branch --show-current | Out-String).Trim()
    Write-Host "=== P4.1 FRONTEND AUTH E2E / branch=$branch / sha=$sha ==="

    # --- 1. Reset the two disposable databases --------------------------------
    foreach ($db in @('bm_p41_identity_test','bm_p41_legacy_test')) {
        & docker exec $container dropdb -U postgres --if-exists $db | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "dropdb $db failed." }
        & docker exec $container createdb -U postgres $db | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "createdb $db failed." }
    }
    Write-Host 'PASS: disposable databases bm_p41_identity_test / bm_p41_legacy_test recreated.'

    # --- 2. Migrate + seed admin (password lives in process memory only) ------
    $adminPassword = 'P41E2E-' + [Guid]::NewGuid().ToString('N') + '-A'
    [Environment]::SetEnvironmentVariable('ConnectionStrings__Default',
        "Host=127.0.0.1;Port=15432;Database=bm_p41_identity_test;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('ConnectionStrings__BuildingManagement',
        "Host=127.0.0.1;Port=15432;Database=bm_p41_legacy_test;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword', $adminPassword, 'Process')
    & dotnet run --no-build --no-launch-profile -c Release `
        --project (Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator\NgocTrangHouseManagementSystem.DbMigrator.csproj') *> $null
    if ($LASTEXITCODE -ne 0) { throw 'DbMigrator failed.' }
    Write-Host 'PASS: DbMigrator completed on the disposable identity DB (password never echoed).'

    # --- 3. Mint the OpenIddict signing certificate for the Staging host ------
    $pfxPath = Join-Path $hostDir 'openiddict.pfx'
    if (Test-Path -LiteralPath $pfxPath) { Remove-Item -LiteralPath $pfxPath -Force }
    $certPassPhrase = [Guid]::NewGuid().ToString('N')
    & dotnet dev-certs https -v -ep $pfxPath -p $certPassPhrase --trust *> $null
    if ($LASTEXITCODE -ne 0) { throw 'dotnet dev-certs failed.' }
    Write-Host 'PASS: ephemeral OpenIddict signing certificate minted.'

    # --- 4. Start the real Host in Staging -------------------------------------
    [Environment]::SetEnvironmentVariable('ASPNETCORE_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('DOTNET_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_URLS', 'https://localhost:44311', 'Process')
    [Environment]::SetEnvironmentVariable('AuthServer__CertificatePassPhrase', $certPassPhrase, 'Process')

    $portBusy = Get-NetTCPConnection -LocalPort 44311 -State Listen -ErrorAction SilentlyContinue
    if ($portBusy) { throw 'Port 44311 already has a listener; stop the other Host first.' }

    $hostLog = Join-Path $env:TEMP 'p41-e2e-host.log'
    $hostProcess = Start-Process -FilePath 'dotnet' `
        -ArgumentList @('run','--no-build','--no-launch-profile','-c','Release') `
        -WorkingDirectory $hostDir -PassThru `
        -RedirectStandardOutput $hostLog -RedirectStandardError (Join-Path $env:TEMP 'p41-e2e-host-stderr.log')

    function Test-HostHealthy() {
        $script:certCallback = { $true }
        $script:originalCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:certCallback
        try {
            $request = [System.Net.HttpWebRequest]::Create('https://localhost:44311/health-status')
            $request.Method = 'GET'
            $request.Proxy = $null
            $request.Timeout = 5000
            try {
                $response = $request.GetResponse()
                try { return ([int]$response.StatusCode -eq 200) } finally { $response.Dispose() }
            } catch { return $false }
        } finally {
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:originalCallback
        }
    }
    $ready = $false
    for ($i = 0; $i -lt 120; $i++) {
        if ($hostProcess.HasExited) { throw "Host exited early with code $($hostProcess.ExitCode). See $hostLog" }
        if (Test-HostHealthy) { $ready = $true; break }
        Start-Sleep -Milliseconds 1000
    }
    if (-not $ready) { throw "Host not healthy within 120s. See $hostLog" }
    Write-Host 'PASS: real Host healthy on https://localhost:44311/health-status.'

    # --- 5. Start Vite dev server (proxy to the Host) --------------------------
    [Environment]::SetEnvironmentVariable('VITE_PROXY_TARGET', 'https://localhost:44311', 'Process')
    $viteLog = Join-Path $env:TEMP 'p41-e2e-vite.log'
    $viteProcess = Start-Process -FilePath 'npm.cmd' `
        -ArgumentList @('run','dev','--','--port','5173','--strictPort') `
        -WorkingDirectory $frontendDir -PassThru `
        -RedirectStandardOutput $viteLog -RedirectStandardError (Join-Path $env:TEMP 'p41-e2e-vite-stderr.log')
    $viteReady = $false
    for ($i = 0; $i -lt 60; $i++) {
        if ($viteProcess.HasExited) { throw "Vite exited early. See $viteLog" }
        $viteReady = Get-NetTCPConnection -LocalPort 5173 -State Listen -ErrorAction SilentlyContinue
        if ($viteReady) { break }
        Start-Sleep -Milliseconds 1000
    }
    if (-not $viteReady) { throw "Vite not listening on 5173 within 60s. See $viteLog" }
    Write-Host 'PASS: Vite dev server listening on http://localhost:5173 (proxy -> https://localhost:44311).'

    # --- 6. E2E matrix through the proxy (the exact browser path) --------------
    # HttpWebRequest with Proxy = $null: the proven pattern from the JWT matrix
    # script (PS 5.1 HttpClient misroutes localhost through the system proxy).
    function Invoke-PostForm([string]$url, [string]$form) {
        $script:certCallback = { $true }
        $script:originalCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:certCallback
        try {
            $request = [System.Net.HttpWebRequest]::Create($url)
            $request.Method = 'POST'
            $request.Proxy = $null
            $request.Timeout = 30000
            $request.ContentType = 'application/x-www-form-urlencoded'
            $bytes = [Text.Encoding]::UTF8.GetBytes($form)
            $request.ContentLength = $bytes.Length
            $stream = $request.GetRequestStream()
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            try {
                $response = $request.GetResponse()
                try {
                    $body = (New-Object IO.StreamReader($response.GetResponseStream())).ReadToEnd()
                    return @{ Status = [int]$response.StatusCode; Body = $body }
                } finally { $response.Dispose() }
            } catch [System.Net.WebException] {
                $response = $_.Exception.Response
                if ($response) {
                    $body = (New-Object IO.StreamReader($response.GetResponseStream())).ReadToEnd()
                    $status = [int]$response.StatusCode
                    $response.Dispose()
                    return @{ Status = $status; Body = $body }
                }
                throw
            }
        } finally {
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:originalCallback
        }
    }

    function Invoke-GetJson([string]$url, [string]$bearer) {
        $script:certCallback = { $true }
        $script:originalCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:certCallback
        try {
            $request = [System.Net.HttpWebRequest]::Create($url)
            $request.Method = 'GET'
            $request.Proxy = $null
            $request.Timeout = 30000
            $request.Headers.Add('Authorization', "Bearer $bearer")
            try {
                $response = $request.GetResponse()
                try {
                    $body = (New-Object IO.StreamReader($response.GetResponseStream())).ReadToEnd()
                    return @{ Status = [int]$response.StatusCode; Body = $body }
                } finally { $response.Dispose() }
            } catch [System.Net.WebException] {
                $response = $_.Exception.Response
                if ($response) {
                    $body = (New-Object IO.StreamReader($response.GetResponseStream())).ReadToEnd()
                    $status = [int]$response.StatusCode
                    $response.Dispose()
                    return @{ Status = $status; Body = $body }
                }
                throw
            }
        } finally {
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $script:originalCallback
        }
    }

    $grantForm = 'grant_type=password&client_id=NgocTrangHouseManagementSystem_App' +
        "&username=admin&password=$([Uri]::EscapeDataString($adminPassword))" +
        '&scope=openid+profile+email+roles+NgocTrangHouseManagementSystem'

    # 6a. Direct token grant from the Host (baseline, no proxy) ----------------
    $direct = Invoke-PostForm 'https://localhost:44311/connect/token' $grantForm
    if ($direct.Status -ne 200 -or $direct.Body -notmatch '"access_token"') {
        throw "DIRECT TOKEN FAILED: HTTP $($direct.Status) body=$($direct.Body.Substring(0, [Math]::Min(300, $direct.Body.Length)))"
    }
    Write-Host 'PASS: direct password grant returned an access token (token not echoed).'

    # 6b. Same grant THROUGH THE VITE PROXY (browser-equivalent, CORS-free) ----
    $proxied = Invoke-PostForm 'http://localhost:5173/connect/token' $grantForm
    if ($proxied.Status -ne 200 -or $proxied.Body -notmatch '"access_token"') {
        throw "PROXIED TOKEN FAILED: HTTP $($proxied.Status) body=$($proxied.Body.Substring(0, [Math]::Min(300, $proxied.Body.Length)))"
    }
    Write-Host 'PASS: password grant through the Vite proxy returned an access token.'

    # Extract token for the follow-up calls (kept in memory only).
    $token = ($proxied.Body | ConvertFrom-Json).access_token

    # 6c. application-configuration THROUGH THE PROXY with the Bearer token ----
    $config = Invoke-GetJson 'http://localhost:5173/api/abp/application-configuration' $token
    if ($config.Status -ne 200 -or $config.Body -notmatch '"currentUser"') {
        throw "APPLICATION-CONFIGURATION FAILED: HTTP $($config.Status)"
    }
    Write-Host 'PASS: /api/abp/application-configuration through the proxy returned currentUser.'

    # 6d. Negative: wrong password through the proxy -> invalid_grant ---------
    $badForm = 'grant_type=password&client_id=NgocTrangHouseManagementSystem_App' +
        '&username=admin&password=definitely-wrong' +
        '&scope=openid+profile+email+roles+NgocTrangHouseManagementSystem'
    $bad = Invoke-PostForm 'http://localhost:5173/connect/token' $badForm
    if ($bad.Status -ne 400) {
        throw "NEGATIVE WRONG-PASSWORD FAILED: expected 400, got $($bad.Status)"
    }
    Write-Host 'PASS: wrong password through the proxy is rejected with 400 invalid_grant.'

    Write-Host '=== P4.1 FRONTEND AUTH E2E: ALL STEPS PASSED ===' -ForegroundColor Green
    Write-Host "COMMIT=$sha"
    Write-Host "HOST_LOG=$hostLog"
    Write-Host 'Production and live application DB: NOT TOUCHED by this script.'
}
finally {
    if ($viteProcess -and -not $viteProcess.HasExited) {
        Stop-Process -Id $viteProcess.Id -Force -ErrorAction SilentlyContinue
        # npm.cmd spawns node as a child; ensure the listener is gone too.
        Get-NetTCPConnection -LocalPort 5173 -State Listen -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
    }
    if ($hostProcess -and -not $hostProcess.HasExited) {
        Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue
        Get-NetTCPConnection -LocalPort 44311 -State Listen -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
    }
    foreach ($name in $envNames) {
        [Environment]::SetEnvironmentVariable($name, $oldEnv[$name], 'Process')
    }
}
