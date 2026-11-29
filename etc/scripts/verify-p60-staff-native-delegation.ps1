[CmdletBinding()]
param()

# One-run native OpenIddict delegation proof on isolated PostgreSQL only.
# This helper owns its run-scoped DBs and server process; it never touches
# 15433/5432, any pre-existing database, or any unrelated listener.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Net.Http

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$container = 'bm-p21-pg-15432'
$pgPassword = 'postgres'
$hostPort = 44321
$runId = [Guid]::NewGuid().ToString('N').Substring(0, 12)
$identityDb = "bm_slicea_staging_identity_$runId"
$buildingDb = "bm_slicea_staging_building_$runId"
$logDir = Join-Path (Join-Path $env:USERPROFILE 'NgocTrang-Test-Logs') "p60-native-delegation-$runId"
$null = New-Item -ItemType Directory -Path $logDir
$adminPassword = 'NativeLane-' + [Guid]::NewGuid().ToString('N') + '-9x'
$staffPassword = 'StaffLane-' + [Guid]::NewGuid().ToString('N') + '-9x'
$certPassPhrase = [Guid]::NewGuid().ToString('N')
$pfx = $null
$hostProcess = $null
$http = $null
$handler = $null
$expectedCertificate = $null
$oldCertCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
$createdIdentity = $false
$createdBuilding = $false
$environmentNames = @(
    'ASPNETCORE_ENVIRONMENT','DOTNET_ENVIRONMENT','ASPNETCORE_URLS',
    'ConnectionStrings__Default','ConnectionStrings__BuildingManagement',
    'AuthServer__Authority','AuthServer__CertificatePassPhrase','App__SelfUrl',
    'Kestrel__Certificates__Default__Path','Kestrel__Certificates__Default__Password',
    'NgocTrang__LocalBootstrap__AdminPassword',
    'BuildingManagement__SliceAStaging__Enabled',
    'BuildingManagement__SliceAStaging__Activation',
    'BuildingManagement__Bootstrap__RootUserIds__0',
    'BuildingManagement__SliceARosterStaging__Enabled',
    'BuildingManagement__SliceARosterStaging__Activation')
$oldEnvironment = @{}
foreach ($name in $environmentNames) {
    $oldEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

function Assert-FreePort([int]$port) {
    if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
        throw "Safety stop: TCP port $port already has a listener; leaving it untouched."
    }
}
function Invoke-Db([string]$database, [string]$sql) {
    $output = $sql | & docker exec -i $container psql -U postgres -d $database -v ON_ERROR_STOP=1 -t -A
    if ($LASTEXITCODE -ne 0) { throw "PostgreSQL operation failed on owned run database $database." }
    return (($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
}
function Invoke-Http([string]$method, [string]$path, [string]$token, $body = $null, [switch]$Form) {
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($method), "https://localhost:$hostPort$path")
    try {
        $request.Headers.Accept.ParseAdd('application/json')
        if ($token) { $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token) }
        if ($null -ne $body) {
            if ($Form) {
                $pairs = [System.Collections.Generic.List[System.Collections.Generic.KeyValuePair[string,string]]]::new()
                foreach ($key in $body.Keys) { $pairs.Add([System.Collections.Generic.KeyValuePair[string,string]]::new([string]$key,[string]$body[$key])) }
                $request.Content = [System.Net.Http.FormUrlEncodedContent]::new($pairs)
            } else {
                $json = ConvertTo-Json -InputObject $body -Depth 8 -Compress
                $request.Content = [System.Net.Http.StringContent]::new($json,[Text.Encoding]::UTF8,'application/json')
            }
        }
        $response = $http.SendAsync($request).GetAwaiter().GetResult()
        try {
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $parsed = $null
            if (-not [string]::IsNullOrWhiteSpace($text)) { try { $parsed = ConvertFrom-Json -InputObject $text } catch { } }
            $data = if ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['data']) { $parsed.data } else { $parsed }
            return [pscustomobject]@{ Status=[int]$response.StatusCode; Text=$text; Data=$data }
        } finally { $response.Dispose() }
    } finally { $request.Dispose() }
}
function Get-Token([string]$username,[string]$password) {
    $reply = Invoke-Http 'POST' '/connect/token' $null @{
        grant_type='password'; client_id='NgocTrangHouseManagementSystem_App';
        username=$username; password=$password;
        scope='openid profile email roles NgocTrangHouseManagementSystem'
    } -Form
    if ($reply.Status -ne 200 -or -not $reply.Data.access_token) { throw "Password grant failed for a disposable actor (HTTP $($reply.Status)); response omitted." }
    return [string]$reply.Data.access_token
}
function RequireStatus($reply,[int]$expected,[string]$label) {
    if ($reply.Status -ne $expected) { throw "$label expected HTTP $expected, received HTTP $($reply.Status). Response body intentionally omitted." }
}

try {
    Assert-FreePort $hostPort
    if (-not ((docker ps --filter "name=^/$container$" --format '{{.Names}}') -contains $container)) {
        throw "Required disposable PostgreSQL container $container is not running."
    }

    foreach ($db in @($identityDb,$buildingDb)) {
        $exists = ((& docker exec $container psql -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 -c "SELECT 1 FROM pg_database WHERE datname = '$db'") | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $exists -eq '1') { throw "Refusing a pre-existing or unverifiable run database: $db" }
    }
    $adminDatabaseCheck = ((& docker exec $container psql -U postgres -d ngoctrang_integration_test -t -A -v ON_ERROR_STOP=1 -c 'SELECT current_database()') | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $adminDatabaseCheck -cne 'ngoctrang_integration_test') {
        throw 'Safety stop: approved disposable database source is unavailable.'
    }
    & docker exec $container createdb -U postgres -T template0 $identityDb
    if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated Identity database.' }
    $createdIdentity = $true
    & docker exec $container createdb -U postgres -T template0 $buildingDb
    if ($LASTEXITCODE -ne 0) { throw 'Could not create isolated Building database.' }
    $createdBuilding = $true

    [Environment]::SetEnvironmentVariable('ConnectionStrings__Default',"Host=127.0.0.1;Port=15432;Database=$identityDb;Username=postgres;Password=$pgPassword",'Process')
    [Environment]::SetEnvironmentVariable('ConnectionStrings__BuildingManagement',"Host=127.0.0.1;Port=15432;Database=$buildingDb;Username=postgres;Password=$pgPassword",'Process')
    [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword',$adminPassword,'Process')

    $migrator = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator\NgocTrangHouseManagementSystem.DbMigrator.csproj'
    $hostProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.HttpApi.Host\NgocTrangHouseManagementSystem.HttpApi.Host.csproj'
    $bmEf = Join-Path $root 'modules\buildingmanagement\src\BuildingManagement.EntityFrameworkCore\BuildingManagement.EntityFrameworkCore.csproj'
    & dotnet build -c Release $migrator *> (Join-Path $logDir 'migrator-build.log')
    if ($LASTEXITCODE -ne 0) { throw "DbMigrator build failed; see local run log directory." }
    & dotnet run --no-build --no-launch-profile -c Release --project $migrator *> (Join-Path $logDir 'migrator.log')
    if ($LASTEXITCODE -ne 0) { throw "Identity migration failed; see local run log directory." }
    Push-Location (Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator')
    try { & dotnet ef database update --project $bmEf --startup-project $migrator --context BuildingManagementDbContext *> (Join-Path $logDir 'building-migration.log') }
    finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw 'BuildingManagement migration failed; see local run log directory.' }

    $adminId = Invoke-Db $identityDb 'SELECT "Id"::text FROM "AbpUsers" WHERE "UserName" = ''admin'' LIMIT 1'
    if ($adminId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Seeded disposable admin could not be resolved.' }
    $permissionNames = @(
        'BuildingManagement.Buildings.Read','BuildingManagement.Buildings.BootstrapOwner',
        'BuildingManagement.Buildings.AssignOperators','BuildingManagement.Buildings.RevokeOperators')
    foreach ($permission in $permissionNames) {
        $quoted = $permission.Replace("'","''")
        $null = Invoke-Db $identityDb @'
INSERT INTO "AbpPermissionGrants" ("Id","Name","ProviderName","ProviderKey","TenantId")
VALUES (gen_random_uuid(), '__PERMISSION__', 'U', '__ADMIN_ID__', NULL);
'@.Replace('__PERMISSION__', $quoted).Replace('__ADMIN_ID__', $adminId)
    }

    $hostOut = Join-Path $logDir 'host-bin'
    & dotnet build -c Release $hostProject -o $hostOut *> (Join-Path $logDir 'host-build.log')
    if ($LASTEXITCODE -ne 0) { throw 'Host build failed; see local run log directory.' }
    $pfx = Join-Path $hostOut 'openiddict.pfx'
    & dotnet dev-certs https -v -ep $pfx -p $certPassPhrase --trust *> $null
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the disposable signing certificate.' }
    $expectedCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $pfx, $certPassPhrase,
        [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    if ([string]::IsNullOrWhiteSpace($expectedCertificate.Thumbprint) -or
        $expectedCertificate.NotBefore -gt [DateTime]::UtcNow -or
        $expectedCertificate.NotAfter -lt [DateTime]::UtcNow) {
        throw 'Disposable HTTPS certificate was not suitable for localhost pinning.'
    }
    $url = "https://localhost:$hostPort"
    foreach ($setting in @{
        ASPNETCORE_ENVIRONMENT='Staging'; DOTNET_ENVIRONMENT='Staging'; ASPNETCORE_URLS=$url;
        AuthServer__Authority=$url; App__SelfUrl=$url; AuthServer__CertificatePassPhrase=$certPassPhrase;
        Kestrel__Certificates__Default__Path=$pfx;
        Kestrel__Certificates__Default__Password=$certPassPhrase;
        BuildingManagement__SliceAStaging__Enabled='true';
        BuildingManagement__SliceAStaging__Activation='I_ACCEPT_ISOLATED_SLICE_A_STAGING_WRITES';
        BuildingManagement__Bootstrap__RootUserIds__0=$adminId;
        BuildingManagement__SliceARosterStaging__Enabled='false'
    }.GetEnumerator()) { [Environment]::SetEnvironmentVariable($setting.Key,$setting.Value,'Process') }

    $hostDll = Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll'
    $hostProcess = Start-Process -FilePath 'dotnet' -ArgumentList @($hostDll) -WorkingDirectory $hostOut -PassThru -RedirectStandardOutput (Join-Path $logDir 'host.log') -RedirectStandardError (Join-Path $logDir 'host-stderr.log')
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseCookies = $false; $handler.AllowAutoRedirect = $false; $handler.UseProxy = $false
    $handler.ServerCertificateCustomValidationCallback = {
        param($request, $certificate, $chain, $sslPolicyErrors)
        if ($null -eq $request -or $request.RequestUri.Host -cne 'localhost' -or
            $null -eq $certificate -or $null -eq $expectedCertificate) {
            return $false
        }
        $presented = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate)
        try {
            # The disposable host certificate is self-signed, so the pin is the
            # trust anchor. Host, validity window and exact certificate identity
            # are still checked; no arbitrary certificate is accepted.
            if ($presented.Thumbprint -cne $expectedCertificate.Thumbprint -or
                $presented.NotBefore -gt [DateTime]::UtcNow -or
                $presented.NotAfter -lt [DateTime]::UtcNow) {
                return $false
            }
            $dnsName = $presented.GetNameInfo(
                [System.Security.Cryptography.X509Certificates.X509NameType]::DnsName,
                $false)
            return $dnsName -ceq 'localhost'
        } finally {
            $presented.Dispose()
        }
    }
    $http = [System.Net.Http.HttpClient]::new($handler); $http.Timeout = [TimeSpan]::FromSeconds(20)
    $ready = $false
    for ($i=0; $i -lt 180; $i++) {
        if ($hostProcess.HasExited) { throw 'Staging Host exited before readiness; see local run log directory.' }
        try { if ((Invoke-Http 'GET' '/health-status' $null).Status -eq 200) { $ready=$true; break } } catch { }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Staging Host did not become healthy; see local run log directory.' }

    $rootToken = Get-Token 'admin' $adminPassword
    $createdActor = Invoke-Http 'POST' '/api/identity/users' $rootToken @{
        userName="staff-$runId"; name='Disposable'; surname='Staff'; email="staff-$runId@example.invalid";
        phoneNumber=''; password=$staffPassword; isActive=$true; lockoutEnabled=$true; roleNames=@()
    }
    RequireStatus $createdActor 201 'Create active Staff test identity'
    $staffId = [string]$createdActor.Data.id
    if ($staffId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Identity API did not return the new actor ID.' }
    $staffToken = Get-Token "staff-$runId" $staffPassword
    $inactivePassword = 'InactiveLane-' + [Guid]::NewGuid().ToString('N') + '-9x'
    $inactiveActor = Invoke-Http 'POST' '/api/identity/users' $rootToken @{
        userName="inactive-$runId"; name='Disposable'; surname='Inactive'; email="inactive-$runId@example.invalid";
        phoneNumber=''; password=$inactivePassword; isActive=$false; lockoutEnabled=$true; roleNames=@()
    }
    RequireStatus $inactiveActor 201 'Create inactive Staff target identity'
    $inactiveId = [string]$inactiveActor.Data.id
    if ($inactiveId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Identity API did not return the inactive target ID.' }
    $ownerPassword = 'OwnerLane-' + [Guid]::NewGuid().ToString('N') + '-9x'
    $ownerActor = Invoke-Http 'POST' '/api/identity/users' $rootToken @{
        userName="owner-target-$runId"; name='Disposable'; surname='Owner'; email="owner-target-$runId@example.invalid";
        phoneNumber=''; password=$ownerPassword; isActive=$true; lockoutEnabled=$true; roleNames=@()
    }
    RequireStatus $ownerActor 201 'Create persisted Owner target identity'
    $ownerId = [string]$ownerActor.Data.id
    if ($ownerId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Identity API did not return the Owner target ID.' }

    $createdBuilding = Invoke-Http 'POST' '/api/building-management/building' $rootToken @{
        name="Native grant test $runId"; address='Disposable localhost test'; description='Run-scoped native bearer proof'
    }
    if ($createdBuilding.Status -notin @(200,201)) { throw "Root building bootstrap failed (HTTP $($createdBuilding.Status)); body omitted." }
    $buildingId = [string]$createdBuilding.Data.id
    if ($buildingId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Building bootstrap returned no valid ID.' }

    # The recipient has only Buildings.Read; membership and permission must
    # both be present for the scoped read to succeed.
    $staffPermissionSql = @'
INSERT INTO "AbpPermissionGrants" ("Id","Name","ProviderName","ProviderKey","TenantId")
VALUES (gen_random_uuid(), 'BuildingManagement.Buildings.Read', 'U', '__STAFF_ID__', NULL);
'@.Replace('__STAFF_ID__', $staffId)
    $null = Invoke-Db $identityDb $staffPermissionSql
    $inactiveGrant = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
        buildingId=$buildingId; operatorUserId=$inactiveId; expiresAtUtc=[DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    if ($inactiveGrant.Status -notin @(302,403)) {
        throw "Inactive Staff target should be denied (expected 302/403, received $($inactiveGrant.Status)); body omitted."
    }
    $ownerRoleId = [Guid]::NewGuid()
    $ownerRoleSql = @'
INSERT INTO "AbpRoles"
("Id","TenantId","Name","NormalizedName","IsDefault","IsStatic","IsPublic","EntityVersion","CreationTime","ExtraProperties","ConcurrencyStamp")
VALUES ('__OWNER_ROLE_ID__', NULL, 'Owner', 'OWNER', FALSE, FALSE, TRUE, 0, CURRENT_TIMESTAMP, '{}', '__OWNER_ROLE_STAMP__');
INSERT INTO "AbpUserRoles" ("UserId","RoleId","TenantId")
VALUES ('__OWNER_ID__', '__OWNER_ROLE_ID__', NULL);
'@.Replace('__OWNER_ROLE_ID__', $ownerRoleId).Replace('__OWNER_ID__', $ownerId).Replace('__OWNER_ROLE_STAMP__', [Guid]::NewGuid().ToString('N'))
    $null = Invoke-Db $identityDb $ownerRoleSql
    $ownerGrant = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
        buildingId=$buildingId; operatorUserId=$ownerId; expiresAtUtc=[DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    if ($ownerGrant.Status -notin @(302,403)) {
        throw "Persisted Owner target should be denied (expected 302/403, received $($ownerGrant.Status)); body omitted."
    }
    $invalidExpiries = @(
        ([DateTime]::UtcNow.AddMinutes(-1)).ToString('o'),
        ([DateTime]::UtcNow.AddDays(365).AddTicks(1)).ToString('o'))
    foreach ($invalidExpiry in $invalidExpiries) {
        $invalidGrant = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
            buildingId=$buildingId; operatorUserId=$staffId; expiresAtUtc=$invalidExpiry
        }
        RequireStatus $invalidGrant 400 'Reject invalid Staff expiry at native HTTP boundary'
    }
    $shortExpiry = [DateTime]::UtcNow.AddSeconds(5).ToString('o')
    $shortGrant = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
        buildingId=$buildingId; operatorUserId=$staffId; expiresAtUtc=$shortExpiry
    }
    RequireStatus $shortGrant 200 'Assign short-lived Staff membership'
    $shortGrantId = [string]$shortGrant.Data.grantId
    $shortReadBeforeExpiry = Invoke-Http 'GET' "/api/building-management/building/$buildingId" $staffToken
    RequireStatus $shortReadBeforeExpiry 200 'Staff scoped read before expiry'
    Start-Sleep -Seconds 6
    $shortReadAfterExpiry = Invoke-Http 'GET' "/api/building-management/building/$buildingId" $staffToken
    if ($shortReadAfterExpiry.Status -notin @(302,401,403,404)) {
        throw "Expired Staff membership retained scope (HTTP $($shortReadAfterExpiry.Status))."
    }
    $shortRevoke = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants/revoke' $rootToken @{
        buildingId=$buildingId; operatorUserId=$staffId; expectedRevision=1
    }
    RequireStatus $shortRevoke 204 'Revoke expired Staff membership for regrant'
    if ($shortGrantId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Short-lived grant ID was not valid.' }
    $grant = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
        buildingId=$buildingId; operatorUserId=$staffId; expiresAtUtc=[DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    RequireStatus $grant 200 'Assign Staff membership with native root token'
    $grantId = [string]$grant.Data.grantId
    if ($grantId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Assign response did not return a valid grant ID.' }

    # Keep a valid bearer token but disable its persisted Identity account;
    # the commit lease must reject the issuer from database state, not claims.
    $deactivateIssuerSql = @'
UPDATE "AbpUsers" SET "IsActive" = FALSE WHERE "Id" = '__ADMIN_ID__';
'@.Replace('__ADMIN_ID__', $adminId)
    $null = Invoke-Db $identityDb $deactivateIssuerSql
    $inactiveIssuerAttempt = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $rootToken @{
        buildingId=$buildingId; operatorUserId=$staffId; expiresAtUtc=[DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    if ($inactiveIssuerAttempt.Status -notin @(302,401,403)) {
        throw "Inactive persisted issuer should be denied (expected 302/401/403, received $($inactiveIssuerAttempt.Status)); body omitted."
    }
    $reactivateIssuerSql = @'
UPDATE "AbpUsers" SET "IsActive" = TRUE WHERE "Id" = '__ADMIN_ID__';
'@.Replace('__ADMIN_ID__', $adminId)
    $null = Invoke-Db $identityDb $reactivateIssuerSql

    $staffBuildingRead = Invoke-Http 'GET' "/api/building-management/building/$buildingId" $staffToken
    RequireStatus $staffBuildingRead 200 'Staff scoped building read after grant'
    $staffReadDeniedCrossId = Invoke-Http 'GET' "/api/building-management/building/$([Guid]::NewGuid().ToString('D'))" $staffToken
    if ($staffReadDeniedCrossId.Status -notin @(302,401,403,404)) { throw "Unrelated building read should be denied (expected redirect/401/403/404, received $($staffReadDeniedCrossId.Status))." }

    $revoke = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants/revoke' $rootToken @{
        buildingId=$buildingId; operatorUserId=$staffId; expectedRevision=1
    }
    RequireStatus $revoke 204 'Revoke Staff membership with native root token'
    $staffReadAfterRevoke = Invoke-Http 'GET' "/api/building-management/building/$buildingId" $staffToken
    if ($staffReadAfterRevoke.Status -notin @(302,401,403,404)) { throw "Staff token retained scoped access after revoke (HTTP $($staffReadAfterRevoke.Status))." }

    $missingPermission = Invoke-Http 'POST' '/api/slice-a-staging/operator-grants' $staffToken @{
        buildingId=$buildingId; operatorUserId=$adminId; expiresAtUtc=[DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    if ($missingPermission.Status -notin @(302,403)) { throw "Delegation without AssignOperators permission should be denied (expected 302/403, received $($missingPermission.Status)); body omitted." }

    $dbEvidenceSql = @'
SELECT CASE WHEN EXISTS (
    SELECT 1 FROM "BuildingManagementOperatorBuildingGrants"
    WHERE "Id"='__GRANT_ID__' AND "RevokedAtUtc" IS NOT NULL
      AND "RevisionNumber"=2
) THEN 'revoked-revision-2' ELSE 'unexpected' END;
'@.Replace('__GRANT_ID__', $grantId)
    $dbEvidence = Invoke-Db $buildingDb $dbEvidenceSql
    if ($dbEvidence -cne 'revoked-revision-2') { throw 'Durable revoke row was not found at revision 2.' }

    Write-Host 'NATIVE_STAFF_DELEGATION_PASS: distinct OpenIddict bearer tokens; Staff assign, scoped read, cross-building deny, revoke, immediate scope loss, missing-permission deny, and durable revision 2 verified.' -ForegroundColor Green
    Write-Host "Run ID: $runId (databases will be removed in finally)."
    Write-Host "Local logs: $logDir (no passwords or bearer tokens are written)."
}
finally {
    $rootToken = $null; $staffToken = $null
    $adminPassword = $null; $staffPassword = $null
    $inactivePassword = $null; $ownerPassword = $null
    if ($http) { $http.Dispose() }; if ($handler) { $handler.Dispose() }
    if ($expectedCertificate) { $expectedCertificate.Dispose() }
    if ($hostProcess -and -not $hostProcess.HasExited) { Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue }
    foreach ($name in $environmentNames) { [Environment]::SetEnvironmentVariable($name,$oldEnvironment[$name],'Process') }
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $oldCertCallback
    if ($pfx -and (Test-Path -LiteralPath $pfx)) { Remove-Item -LiteralPath $pfx -Force -ErrorAction SilentlyContinue }
    if ($createdBuilding) { & docker exec $container dropdb -U postgres --if-exists $buildingDb 2>$null | Out-Null }
    if ($createdIdentity) { & docker exec $container dropdb -U postgres --if-exists $identityDb 2>$null | Out-Null }
}
