[CmdletBinding()]
param(
    [string]$AdminPassword,
    [string]$RunId,
    [switch]$SkipVite
)

# P4.3 DEV LANE - interactive manual-test lane for the Owner.
#
# Starts a DISPOSABLE staging stack the Owner can click through in a
# browser: Host on 44321 + Vite on 5273, backed by two throwaway
# bm_slicea_staging_* databases on 127.0.0.1:15432.
#
# NOTHING on the Owner's dev instance is touched: the Host on 44311 and
# Vite on 5173 keep running, and the real database on 5432 is never
# reached. The two disposable databases are dropped when the lane ends.
#
# The admin password is supplied in process memory only. It is never printed,
# written to logs, or passed on a command line.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$hostProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.HttpApi.Host\NgocTrangHouseManagementSystem.HttpApi.Host.csproj'
$migratorProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator\NgocTrangHouseManagementSystem.DbMigrator.csproj'
$migratorDir = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator'
$bmEfProject = Join-Path $root 'modules\buildingmanagement\src\BuildingManagement.EntityFrameworkCore\BuildingManagement.EntityFrameworkCore.csproj'
$frontendDir = Join-Path $root 'frontend'
$container = 'bm-p21-pg-15432'
$pgPassword = 'postgres'
$hostPort = 44321
$vitePort = 5273

if (-not $RunId) { $RunId = [Guid]::NewGuid().ToString('N').Substring(0, 12) }
if ($RunId -notmatch '^[0-9a-f]{12}$') { throw 'RunId must be exactly 12 lowercase hexadecimal characters.' }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$logDir = Join-Path (Join-Path $env:USERPROFILE 'NgocTrang-Test-Logs') "p43-dev-lane-$stamp-$RunId"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

function Say([string]$Message) {
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line
    Add-Content -Path (Join-Path $logDir 'lane.log') -Value $line -Encoding utf8
}

function Invoke-Db {
    param([string]$Database, [string]$Sql)
    $out = $Sql | & docker exec -i $container psql -U postgres -d $Database -t -A
    if ($LASTEXITCODE -ne 0) { throw "psql failed on $Database" }
    return $out
}

$envNames = @(
    'ASPNETCORE_ENVIRONMENT','DOTNET_ENVIRONMENT','ASPNETCORE_URLS',
    'ConnectionStrings__Default','ConnectionStrings__BuildingManagement',
    'AuthServer__CertificatePassPhrase','AuthServer__Authority','App__SelfUrl',
    'NgocTrang__LocalBootstrap__AdminPassword','VITE_PROXY_TARGET',
    'BuildingManagement__SliceARosterStaging__Enabled',
    'BuildingManagement__SliceARosterStaging__Activation',
    'BuildingManagement__SliceAStaging__Enabled',
    'BuildingManagement__SliceAStaging__Activation',
    'BuildingManagement__OwnerRecovery__Enabled',
    'BuildingManagement__Bootstrap__RootUserIds__0'
)
$oldEnv = @{}
foreach ($name in $envNames) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

$hostProcess = $null
$viteProcess = $null
$identityDb = $null
$buildingDb = $null

# Never leave the lane running invisibly: Ctrl+C or closing the window
# tears the whole thing down and drops only the databases this run made.
try {
    # ---- 0. Safety: never share a port with the Owner's dev instance ----
    foreach ($port in @($hostPort) + $(if ($SkipVite) { @() } else { @($vitePort) })) {
        if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
            throw "Port $port already has a listener. Close it first; this lane uses $hostPort/$vitePort to stay clear of the owner's dev instance."
        }
    }
    if (-not (docker ps --format '{{.Names}}' | Select-String -SimpleMatch $container)) {
        throw "Container $container is not running. Start it with: docker start $container"
    }

    # ---- 1. Admin password for this disposable lane ----
    # The password is process-scoped. It is never printed or passed on a
    # command line; use the separate token/bootstrap step to retrieve access.
    if (-not $AdminPassword) {
        $AdminPassword = [Environment]::GetEnvironmentVariable('P43_MOBILE_ADMIN_PASSWORD', 'Process')
    }
    if (-not $AdminPassword) {
        $AdminPassword = 'DevLane-' + [Guid]::NewGuid().ToString('N').Substring(0, 10) + '-9x'
    }
    if ($AdminPassword.Length -lt 16) { throw 'The local admin password must be at least 16 characters.' }

    # ---- 2. Two disposable databases ----
    $identityDb = "bm_slicea_staging_identity_$RunId"
    $buildingDb = "bm_slicea_staging_building_$RunId"
    foreach ($db in $identityDb, $buildingDb) {
        $alreadyExistsOutput = & docker exec $container psql -U postgres -d postgres -t -A -c ("SELECT 1 FROM pg_database WHERE datname = '{0}'" -f $db)
        if ($LASTEXITCODE -ne 0) { throw "Could not inspect disposable database $db." }
        $alreadyExists = ([string]($alreadyExistsOutput -join '')).Trim()
        if ($alreadyExists -eq '1') { throw "Refusing to reuse existing disposable database $db." }
        & docker exec $container createdb -U postgres $db
        if ($LASTEXITCODE -ne 0) { throw "createdb $db failed" }
    }
    Say "Created disposable databases $identityDb / $buildingDb on 15432."

    [Environment]::SetEnvironmentVariable('ConnectionStrings__Default',
        "Host=127.0.0.1;Port=15432;Database=$identityDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('ConnectionStrings__BuildingManagement',
        "Host=127.0.0.1;Port=15432;Database=$buildingDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword', $AdminPassword, 'Process')

    # ---- 3. Identity schema + the seeded admin ----
    Say 'Building the migrator...'
    & dotnet build -c Release $migratorProject *> (Join-Path $logDir 'migrator-build.log')
    if ($LASTEXITCODE -ne 0) { throw "Migrator build failed. See $logDir\migrator-build.log" }

    Say 'Migrating the Identity database (30-60s)...'
    & dotnet run --no-build --no-launch-profile -c Release --project $migratorProject *> (Join-Path $logDir 'migrator.log')
    if ($LASTEXITCODE -ne 0) { throw "DbMigrator failed. See $logDir\migrator.log" }
    Say 'Identity database migrated and admin seeded.'

    # ---- 4. BuildingManagement schema (its OWN migration chain) ----
    # DbMigrator only migrates the Identity/Default context. The design-time
    # factory resolves the connection string from appsettings.json in the
    # CURRENT directory, so this must run from the DbMigrator folder.
    Say 'Migrating the BuildingManagement database...'
    Push-Location $migratorDir
    try {
        & dotnet ef database update --project $bmEfProject --startup-project $migratorProject `
            --context BuildingManagementDbContext *> (Join-Path $logDir 'bm-migration.log')
    } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw "BuildingManagement migration failed. See $logDir\bm-migration.log" }
    Say 'BuildingManagement database migrated.'

    # ---- 5. Grant the BM permissions to the seeded admin ----
    $adminId = (Invoke-Db -Database $identityDb `
        -Sql 'SELECT "Id"::text FROM "AbpUsers" WHERE "UserName" = ''admin'' LIMIT 1' | Out-String).Trim()
    if (-not $adminId -or $adminId -notmatch '^[0-9a-f-]{36}$') { throw 'Could not read the seeded admin id.' }

    foreach ($name in
        'BuildingManagement.Buildings.Read',
        'BuildingManagement.Buildings.Manage',
        'BuildingManagement.Buildings.BootstrapOwner',
        'BuildingManagement.Buildings.AssignOperators',
        'BuildingManagement.Buildings.RevokeOperators',
        'BuildingManagement.Floors.Read',
        'BuildingManagement.Floors.Manage',
        'BuildingManagement.Rooms.Read',
        'BuildingManagement.Rooms.Manage') {
        # AbpPermissionGrants."Id" has no database default.
        $null = Invoke-Db -Database $identityDb -Sql (
            "INSERT INTO ""AbpPermissionGrants"" (""Id"", ""Name"", ""ProviderName"", ""ProviderKey"", ""TenantId"") " +
            "VALUES (gen_random_uuid()::uuid, '$name', 'U', '$adminId', NULL)")
    }
    Say 'Granted the 9 BuildingManagement permissions to admin.'

    # ---- 6. Host in isolated staging with explicit activation ----
    $hostOut = Join-Path $logDir 'host-bin'
    Say 'Building the Host...'
    & dotnet build -c Release $hostProject -o $hostOut *> (Join-Path $logDir 'host-build.log')
    if ($LASTEXITCODE -ne 0) { throw "Host build failed. See $logDir\host-build.log" }

    $pfxPath = Join-Path $hostOut 'openiddict.pfx'
    $certPassPhrase = [Guid]::NewGuid().ToString('N')
    & dotnet dev-certs https -v -ep $pfxPath -p $certPassPhrase --trust *> $null
    if ($LASTEXITCODE -ne 0) { throw 'dotnet dev-certs failed.' }

    $url = "https://localhost:$hostPort"
    [Environment]::SetEnvironmentVariable('ASPNETCORE_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('DOTNET_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_URLS', $url, 'Process')
    [Environment]::SetEnvironmentVariable('AuthServer__Authority', $url, 'Process')
    [Environment]::SetEnvironmentVariable('App__SelfUrl', $url, 'Process')
    [Environment]::SetEnvironmentVariable('AuthServer__CertificatePassPhrase', $certPassPhrase, 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceARosterStaging__Enabled', 'true', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceARosterStaging__Activation', 'I_ACCEPT_ISOLATED_SLICE_A_ROSTER_READS', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceAStaging__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__OwnerRecovery__Enabled', 'false', 'Process')
    # A Guid[] binds from an INDEXED key; a scalar value binds to string and
    # Get<Guid[]>() returns null, which the host rejects at startup.
    [Environment]::SetEnvironmentVariable('BuildingManagement__Bootstrap__RootUserIds__0', $adminId, 'Process')

    Say 'Starting the staging Host...'
    $hostProcess = Start-Process -FilePath 'dotnet' `
        -ArgumentList @((Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll')) `
        -WorkingDirectory $hostOut -PassThru `
        -RedirectStandardOutput (Join-Path $logDir 'host.log') `
        -RedirectStandardError (Join-Path $logDir 'host-stderr.log')

    # Probe with normal certificate validation. This is deliberately strict so
    # a health pass is evidence that the host certificate is trusted locally.
    $ready = $false
    Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.UseProxy = $false
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(5)
    try {
        for ($i = 0; $i -lt 180; $i++) {
            if ($hostProcess.HasExited) { throw "Host exited early (code $($hostProcess.ExitCode)). See $logDir\host.log" }
            try {
                $resp = $client.GetAsync("$url/health-status").GetAwaiter().GetResult()
                if ([int]$resp.StatusCode -eq 200) { $ready = $true; break }
            } catch { }
            Start-Sleep -Seconds 1
        }
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }
    if (-not $ready) { throw "Host not healthy within 180s. See $logDir\host.log" }
    Say "Host healthy at $url"

    # ---- 7. Vite pointing at the staging Host ----
    if (-not $SkipVite) {
        [Environment]::SetEnvironmentVariable('VITE_PROXY_TARGET', $url, 'Process')
        $viteProcess = Start-Process -FilePath 'npm.cmd' `
            -ArgumentList @('run','dev','--','--port',"$vitePort",'--strictPort') `
            -WorkingDirectory $frontendDir -PassThru `
            -RedirectStandardOutput (Join-Path $logDir 'vite.log') `
            -RedirectStandardError (Join-Path $logDir 'vite-stderr.log')

        $viteReady = $false
        for ($i = 0; $i -lt 90; $i++) {
            if ($viteProcess.HasExited) { throw "Vite exited early. See $logDir\vite.log" }
            if (Get-NetTCPConnection -LocalPort $vitePort -State Listen -ErrorAction SilentlyContinue) { $viteReady = $true; break }
            Start-Sleep -Seconds 1
        }
        if (-not $viteReady) { throw "Vite not listening on $vitePort. See $logDir\vite.log" }
    }

    Write-Host ''
    Write-Host '============================================================' -ForegroundColor Green
    Write-Host '  DISPOSABLE ROSTER-ONLY LANE IS READY' -ForegroundColor Green
    Write-Host "      Host: https://localhost:$hostPort" -ForegroundColor Cyan
    if (-not $SkipVite) { Write-Host "      Vite: http://localhost:$vitePort" -ForegroundColor Cyan }
    Write-Host '  Admin password and tokens remain process-scoped; nothing is printed.' -ForegroundColor Yellow
    Write-Host '  Press Ctrl+C here when you are done.' -ForegroundColor Green
    Write-Host '============================================================' -ForegroundColor Green
    Write-Host ''

    # Stay attached so the lane outlives this script's startup, and so the
    # cleanup below always runs on Ctrl+C.
    while ($true) {
        if ($hostProcess.HasExited) { throw "The staging Host stopped (code $($hostProcess.ExitCode)). See $logDir\host.log" }
        if ($viteProcess -and $viteProcess.HasExited) { throw "Vite stopped. See $logDir\vite.log" }
        Start-Sleep -Seconds 2
    }
}
finally {
    Write-Host ''
    Say 'Shutting the lane down...'
    foreach ($proc in $viteProcess, $hostProcess) {
        if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    }
    foreach ($name in $envNames) {
        [Environment]::SetEnvironmentVariable($name, $oldEnv[$name], 'Process')
    }
    foreach ($db in $identityDb, $buildingDb) {
        if ($db) {
            $exists = (& docker exec $container psql -U postgres -d postgres -t -A -c ("SELECT 1 FROM pg_database WHERE datname = '{0}'" -f $db) 2>$null).Trim()
            if ($exists -eq '1') {
                & docker exec $container dropdb -U postgres $db 2>$null | Out-Null
                if ($LASTEXITCODE -ne 0) { Say "WARNING: could not drop disposable database $db" }
                else { Say "Dropped disposable database $db" }
            }
        }
    }
    Say 'Lane stopped. Your dev instance on 44311/5173 and the real database on 5432 were never touched.'
    Say "LOGS: $logDir"
}
