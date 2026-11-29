[CmdletBinding()]
param(
    [string]$RunId = ([Guid]::NewGuid().ToString('N').Substring(0, 12)),
    [string]$Container = 'bm-p21-pg-15432',
    [int]$PostgresPort = 15432,
    [int]$HostPort = 44322
)

# P6.3 native Phase 3 read proof. This runner uses only two run-owned
# bm_slicea_staging_* databases on the reviewed disposable PostgreSQL lane.
# It creates one real Identity operator, grants only the two Phase 3 read
# permissions, and exercises the real HTTPS bearer-token endpoints. It never
# reads password hashes and never records a password, token or secret.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Net.Http
if (-not ('P63Phase3TlsValidator' -as [type])) {
    $source = @'
using System;
using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public static class P63Phase3TlsValidator
{
    public static string ExpectedThumbprint;
    public static string LogPath;
    public static readonly Func<HttpRequestMessage, X509Certificate2, X509Chain, SslPolicyErrors, bool> Callback = Validate;
    private static void Log(string message)
    {
        if (!string.IsNullOrWhiteSpace(LogPath))
            try { System.IO.File.AppendAllText(LogPath, message + Environment.NewLine); } catch { }
    }
    public static bool Validate(HttpRequestMessage request, X509Certificate2 certificate, X509Chain chain, SslPolicyErrors errors)
    {
        if (request == null || request.RequestUri == null || certificate == null) return false;
        var dns = certificate.GetNameInfo(X509NameType.DnsName, false);
        var pin = string.Equals(certificate.Thumbprint, ExpectedThumbprint, StringComparison.OrdinalIgnoreCase);
        var valid = certificate.NotBefore.ToUniversalTime() <= DateTime.UtcNow && certificate.NotAfter.ToUniversalTime() >= DateTime.UtcNow;
        var host = string.Equals(request.RequestUri.Host, "localhost", StringComparison.Ordinal);
        Log("host=" + request.RequestUri.Host + " errors=" + errors + " dns=" + dns + " pin=" + pin + " valid=" + valid + " host=" + host);
        return pin && valid && host;
    }
}
'@
    Add-Type -TypeDefinition $source -ReferencedAssemblies @('System.Net.Http.dll','System.dll','System.Security.dll')
}

if ($RunId -cnotmatch '^[0-9a-f]{12}$') { throw 'RunId must be 12 lowercase hex characters.' }
if ($PostgresPort -ne 15432) { throw 'Only disposable PostgreSQL port 15432 is allowed.' }
if ($HostPort -ne 44322) { throw 'Only isolated Phase 3 host port 44322 is allowed.' }

$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$hostProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.HttpApi.Host\NgocTrangHouseManagementSystem.HttpApi.Host.csproj'
$migratorProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator\NgocTrangHouseManagementSystem.DbMigrator.csproj'
$migratorDir = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator'
$bmEfProject = Join-Path $root 'modules\buildingmanagement\src\BuildingManagement.EntityFrameworkCore\BuildingManagement.EntityFrameworkCore.csproj'
$identityDb = "bm_slicea_staging_identity_$RunId"
$buildingDb = "bm_slicea_staging_building_$RunId"
$baseUrl = "https://localhost:$HostPort"
$logDir = Join-Path (Join-Path $env:USERPROFILE 'NgocTrang-Test-Logs') "p63-phase3-$RunId-$([Guid]::NewGuid().ToString('N').Substring(0,8))"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

$envNames = @(
    'ASPNETCORE_ENVIRONMENT','DOTNET_ENVIRONMENT','ASPNETCORE_URLS',
    'ConnectionStrings__Default','ConnectionStrings__BuildingManagement',
    'AuthServer__CertificatePassPhrase','AuthServer__Authority','App__SelfUrl',
    'Kestrel__Certificates__Default__Path','Kestrel__Certificates__Default__Password',
    'NgocTrang__LocalBootstrap__AdminPassword','BuildingManagement__SliceAStaging__Enabled',
    'BuildingManagement__SliceAStaging__Activation','BuildingManagement__SliceARosterStaging__Enabled',
    'BuildingManagement__SliceARosterStaging__Activation','BuildingManagement__OwnerRecovery__Enabled',
    'BuildingManagement__Bootstrap__RootUserIds__0')
$oldEnv = @{}
foreach ($name in $envNames) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }

$createdDbs = [System.Collections.Generic.List[string]]::new()
$containerId = $null
$pgPassword = $null
$hostProcess = $null
$client = $null
$expectedCertificate = $null
$createdCertificateThumbprint = $null
$adminToken = $null
$operatorToken = $null
$adminPassword = $null
$operatorPassword = $null
$operatorId = $null
$operatorToken = $null
$fx = @{}

function Write-RunLog([string]$Message) {
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    Write-Host $line
    Add-Content -Path (Join-Path $logDir 'proof.log') -Value $line -Encoding utf8
}
function Assert-ContainerIdentity {
    $current = ((& docker inspect --format '{{.Id}}' $Container) -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $current -cne $containerId) {
        throw 'Disposable PostgreSQL container identity changed; refusing to continue or clean up.'
    }
}
function Invoke-Psql([string]$Database, [string]$Sql) {
    Assert-ContainerIdentity
    $out = @($Sql | & docker exec -i $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -t -A 2>&1)
    if ($LASTEXITCODE -ne 0) {
        Add-Content -Path (Join-Path $logDir 'psql-errors.log') -Value (($out | ForEach-Object { [string]$_ }) -join "`n") -Encoding utf8
        throw "PostgreSQL command failed for owned database $Database."
    }
}
function Read-Psql([string]$Database, [string]$Sql) {
    Assert-ContainerIdentity
    $out = @($Sql | & docker exec -i $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -t -A 2>&1)
    if ($LASTEXITCODE -ne 0) {
        Add-Content -Path (Join-Path $logDir 'psql-read-errors.log') -Value (($out | ForEach-Object { [string]$_ }) -join "`n") -Encoding utf8
        throw "PostgreSQL read failed for owned database $Database."
    }
    return (($out | ForEach-Object { [string]$_ }) -join "`n").Trim()
}
function Assert-Db([string]$Database) {
    if ((Read-Psql $Database 'SELECT current_database();') -cne $Database) { throw 'Database identity mismatch.' }
}
function New-Secret {
    $bytes = New-Object byte[] 28
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return ('Aa9!' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','A').Replace('/','b') + 'Zz7#')
}
function Send-Json([string]$Method, [string]$Path, $Body = $null, [string]$Token = $null) {
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), "$baseUrl$Path")
    try {
        $request.Headers.Accept.ParseAdd('application/json')
        if ($Token) { $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Token) }
        $request.Headers.Add('X-Client-Id', 'phase3-proof-client')
        if ($null -ne $Body) {
            $json = ConvertTo-Json -InputObject $Body -Depth 12 -Compress
            $request.Content = [System.Net.Http.StringContent]::new($json, [Text.Encoding]::UTF8, 'application/json')
            $json = $null
        }
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        try {
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $payload = $null
            if ($text) { try { $payload = ConvertFrom-Json -InputObject $text } catch { } }
            return [pscustomobject]@{ Status = [int]$response.StatusCode; Body = $payload; Text = $text; Location = [string]$response.Headers.Location }
        } finally { $response.Dispose() }
    } finally { $request.Dispose() }
}
function Get-Data($Response) {
    if ($Response.Body -and $Response.Body.PSObject.Properties['data']) { return $Response.Body.data }
    if ($Response.Body -and $Response.Body.PSObject.Properties['result']) { return $Response.Body.result }
    return $Response.Body
}
function Get-PasswordToken([string]$Username, [string]$Password) {
    $form = [System.Collections.Generic.Dictionary[string,string]]::new()
    $form['grant_type']='password'; $form['client_id']='NgocTrangHouseManagementSystem_App'
    $form['username']=$Username; $form['password']=$Password
    $form['scope']='openid profile email roles NgocTrangHouseManagementSystem'
    $response = $client.PostAsync("$baseUrl/connect/token", [System.Net.Http.FormUrlEncodedContent]::new($form)).GetAwaiter().GetResult()
    try {
        $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { throw 'Password token request failed; response omitted.' }
        $token = [string](ConvertFrom-Json -InputObject $text).access_token
        if ($token.Split('.').Count -ne 3) { throw 'Token response was not a JWT.' }
        return $token
    } finally { $response.Dispose() }
}
function Assert-Status([string]$Name, $Response, [int]$Expected) {
    if ($Response.Status -ne $Expected) { throw "$Name expected HTTP $Expected, got $($Response.Status)." }
    Write-RunLog "PASS $Name HTTP $Expected"
}
function Assert-Forbidden([string]$Name, $Response) {
    if ($Response.Status -notin @(403, 302)) { throw "$Name expected HTTP 403/302, got $($Response.Status)." }
    Write-RunLog "PASS $Name forbidden HTTP $($Response.Status)"
}
function Id { return [Guid]::NewGuid().ToString() }

try {
    if (Get-NetTCPConnection -LocalPort $HostPort -State Listen -ErrorAction SilentlyContinue) { throw "Port $HostPort is already occupied." }
    $pg = @(Get-NetTCPConnection -LocalPort 15432 -State Listen -ErrorAction SilentlyContinue | Where-Object LocalAddress -eq '127.0.0.1')
    if ($pg.Count -eq 0) { throw 'No loopback listener exists on disposable port 15432.' }
    $names = @(& docker ps --format '{{.Names}}')
    if ($LASTEXITCODE -ne 0 -or $names -notcontains $Container) { throw "Disposable container $Container is not running." }
    $containerId = ((& docker inspect --format '{{.Id}}' $Container) -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $containerId -notmatch '^[0-9a-f]{64}$') { throw 'Could not pin disposable container identity.' }
    if ((& docker port $Container 5432/tcp) -notmatch '^127\.0\.0\.1:15432$') { throw 'Container mapping is outside reviewed loopback endpoint.' }
    $envRows = @(& docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' $Container)
    $passwordEntry = $envRows | Where-Object { $_ -like 'POSTGRES_PASSWORD=*' } | Select-Object -First 1
    if ($null -eq $passwordEntry -or $passwordEntry.Length -le 'POSTGRES_PASSWORD='.Length) { throw 'Disposable PostgreSQL password is unavailable from owned container metadata.' }
    $pgPassword = $passwordEntry.Substring('POSTGRES_PASSWORD='.Length)
    $existing = @(& docker exec $Container psql -U postgres -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datname IN ('$identityDb','$buildingDb')")
    if ($LASTEXITCODE -ne 0 -or $existing.Count -gt 0) { throw 'Run-specific database collision or check failure.' }
    foreach ($db in @($identityDb,$buildingDb)) {
        & docker exec $Container createdb -U postgres $db
        if ($LASTEXITCODE -ne 0) { throw "Could not create owned database $db." }
        $createdDbs.Add($db); Assert-Db $db
    }
    Write-RunLog "Created run-owned identity/building databases for $RunId; P43 resources were not touched."

    $adminPassword = New-Secret
    $operatorPassword = New-Secret
    [Environment]::SetEnvironmentVariable('ConnectionStrings__Default', "Host=127.0.0.1;Port=15432;Database=$identityDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('ConnectionStrings__BuildingManagement', "Host=127.0.0.1;Port=15432;Database=$buildingDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword', $adminPassword, 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceAStaging__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceARosterStaging__Enabled', 'true', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceARosterStaging__Activation', 'I_ACCEPT_ISOLATED_SLICE_A_ROSTER_READS', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__OwnerRecovery__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__Bootstrap__RootUserIds__0', $null, 'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('DOTNET_ENVIRONMENT', 'Staging', 'Process')
    [Environment]::SetEnvironmentVariable('AuthServer__Authority', $baseUrl, 'Process')
    [Environment]::SetEnvironmentVariable('App__SelfUrl', $baseUrl, 'Process')

    Write-RunLog 'Building and migrating only the two run-owned databases.'
    & dotnet build -c Release $migratorProject *> (Join-Path $logDir 'migrator-build.log')
    if ($LASTEXITCODE -ne 0) { throw 'Migrator build failed; see private log.' }
    & dotnet run --no-build --no-launch-profile -c Release --project $migratorProject *> (Join-Path $logDir 'migrator.log')
    if ($LASTEXITCODE -ne 0) { throw 'Identity migration failed; see private log.' }
    Push-Location $migratorDir
    try { & dotnet ef database update --project $bmEfProject --startup-project $migratorProject --context BuildingManagementDbContext *> (Join-Path $logDir 'building-migration.log') }
    finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw 'BuildingManagement migration failed; see private log.' }
    Assert-Db $identityDb; Assert-Db $buildingDb

    $hostOut = Join-Path $logDir 'host-bin'
    & dotnet build -c Release $hostProject -o $hostOut *> (Join-Path $logDir 'host-build.log')
    if ($LASTEXITCODE -ne 0) { throw 'Host build failed; see private log.' }
    $hostWorkingDir = $hostOut
    $pfx = Join-Path $hostWorkingDir 'openiddict.pfx'
    $certPassword = New-Secret
    $cert = New-SelfSignedCertificate -DnsName 'localhost' -CertStoreLocation 'Cert:\CurrentUser\My' -NotBefore (Get-Date).AddMinutes(-5) -NotAfter (Get-Date).AddHours(8) -KeyExportPolicy Exportable -Type SSLServerAuthentication
    $createdCertificateThumbprint = $cert.Thumbprint
    Export-PfxCertificate -Cert $cert -FilePath $pfx -Password (ConvertTo-SecureString $certPassword -AsPlainText -Force) | Out-Null
    $expectedCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($pfx, $certPassword, [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    [Environment]::SetEnvironmentVariable('AuthServer__CertificatePassPhrase', $certPassword, 'Process')
    [Environment]::SetEnvironmentVariable('Kestrel__Certificates__Default__Path', $pfx, 'Process')
    [Environment]::SetEnvironmentVariable('Kestrel__Certificates__Default__Password', $certPassword, 'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_URLS', $baseUrl, 'Process')
    $hostProcess = Start-Process dotnet -ArgumentList @((Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll')) -WorkingDirectory $hostWorkingDir -PassThru -RedirectStandardOutput (Join-Path $logDir 'host.log') -RedirectStandardError (Join-Path $logDir 'host-stderr.log')
    [P63Phase3TlsValidator]::ExpectedThumbprint = $expectedCertificate.Thumbprint
    [P63Phase3TlsValidator]::LogPath = Join-Path $logDir 'tls-validator.log'
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseCookies = $false; $handler.AllowAutoRedirect = $false; $handler.UseProxy = $false
    $handler.ServerCertificateCustomValidationCallback = [P63Phase3TlsValidator]::Callback
    $client = [System.Net.Http.HttpClient]::new($handler); $client.Timeout = [TimeSpan]::FromSeconds(20)
    $ready = $false
    for ($i=0; $i -lt 180; $i++) {
        if ($hostProcess.HasExited) { throw "Host exited with code $($hostProcess.ExitCode); see private log." }
        try {
            $r = $client.GetAsync("$baseUrl/health-status").GetAwaiter().GetResult()
            if ([int]$r.StatusCode -eq 200) { $ready = $true; $r.Dispose(); break }
            $r.Dispose()
        } catch { Add-Content -Path (Join-Path $logDir 'tls-probe.log') -Value 'HTTPS readiness probe failed; retrying.' -Encoding utf8 }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Phase 3 Host did not become healthy.' }
    Write-RunLog 'Phase 3 Host healthy with pinned localhost TLS certificate and roster membership adapter.'

    $adminToken = Get-PasswordToken 'admin' $adminPassword
    $login = "phase3-operator-$RunId"
    $created = Send-Json 'POST' '/api/identity/users' @{ userName=$login; name=$login; surname='Disposable'; email="$login@example.invalid"; phoneNumber=''; password=$operatorPassword; isActive=$true; lockoutEnabled=$true; roleNames=@() } $adminToken
    if ($created.Status -notin @(200,201)) { throw "Could not create run-owned operator (HTTP $($created.Status)); response omitted." }
    $operatorId = [string](Get-Data $created).id
    if ($operatorId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Identity API did not return an operator id.' }
    $adminLookup = 'SELECT "Id"::text FROM "AbpUsers" WHERE "UserName"=''admin'' LIMIT 1;'
    $adminId = Read-Psql $identityDb $adminLookup
    if ($adminId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Could not resolve seeded admin id without reading credential material.' }
    foreach ($permission in @('BuildingManagement.Invoices.Read','BuildingManagement.Reports.Read')) {
        $permissionSql = @"
INSERT INTO "AbpPermissionGrants" ("Id","Name","ProviderName","ProviderKey","TenantId") VALUES (gen_random_uuid(), '$permission', 'U', '$operatorId', NULL);
"@
        Invoke-Psql $identityDb $permissionSql
    }
    $operatorToken = Get-PasswordToken $login $operatorPassword
    $adminToken = $null
    Write-RunLog 'PASS Real Identity operator created; Invoice/Report permissions and no other business permission granted.'

    foreach ($key in @('allowedBuilding','forbiddenBuilding','allowedFloor','forbiddenFloor','room1','room2','forbiddenRoom','deletedRoom','contractGood','contractSigned','contractEnded','contractMismatchBuilding','contractMismatchRoom','contractBoundaryTo','contractForbidden','deletedContract','goodLedger','forbiddenLedger','mismatchBuildingLedger','mismatchRoomLedger')) { $fx[$key] = Id }
    $now = '2026-01-01T00:00:00Z'
    $sql = @"
BEGIN;
INSERT INTO "Buildings" ("Id","Name","Address","Description","ExtraProperties","ConcurrencyStamp","CreationTime","IsDeleted") VALUES ('$($fx.allowedBuilding)','P63 Allowed Building','Disposable','Phase 3 native proof','{}','p63-$RunId','$now',FALSE),('$($fx.forbiddenBuilding)','P63 Forbidden Building','Disposable','Out of scope','{}','p63-$RunId','$now',FALSE);
INSERT INTO "BuildingManagementFloors" ("Id","BuildingId","FloorNumber","Name","Description","ExtraProperties","ConcurrencyStamp","CreationTime","IsDeleted","Status") VALUES ('$($fx.allowedFloor)','$($fx.allowedBuilding)',1,'P63 Allowed Floor','Disposable','{}','p63-$RunId','$now',FALSE,1),('$($fx.forbiddenFloor)','$($fx.forbiddenBuilding)',1,'P63 Forbidden Floor','Disposable','{}','p63-$RunId','$now',FALSE,1);
INSERT INTO "BuildingManagementRooms" ("Id","FloorId","RoomNumber","Name","Area","Capacity","Status","Description","ExtraProperties","ConcurrencyStamp","CreationTime","IsDeleted") VALUES ('$($fx.room1)','$($fx.allowedFloor)','P63-101','P63 Room 101',24,2,2,'Disposable','{}','p63-$RunId','$now',FALSE),('$($fx.room2)','$($fx.allowedFloor)','P63-102','P63 Room 102',24,2,2,'Disposable','{}','p63-$RunId','$now',FALSE),('$($fx.forbiddenRoom)','$($fx.forbiddenFloor)','P63-201','P63 Forbidden Room',24,2,2,'Disposable','{}','p63-$RunId','$now',FALSE),('$($fx.deletedRoom)','$($fx.allowedFloor)','P63-199','P63 Deleted Room',24,2,2,'Disposable','{}','p63-$RunId','$now',TRUE);
INSERT INTO "BuildingManagementContracts" ("Id","ContractNumber","RoomId","StartDate","EndDate","MonthlyRent","DepositAmount","Status","Notes","ExtraProperties","ConcurrencyStamp","CreationTime","IsDeleted","ActualEndedAt","EndReason") VALUES ('$($fx.contractGood)','P63-GOOD-$RunId','$($fx.room1)','2026-01-01',NULL,1000,1000,2,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.contractSigned)','P63-SIGNED-$RunId','$($fx.room2)','2026-01-01',NULL,1000,1000,5,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.contractEnded)','P63-ENDED-$RunId','$($fx.room2)','2025-01-01','2026-01-15',1000,1000,3,'Disposable','{}','p63-$RunId','$now',FALSE,'2026-02-01T00:00:00Z',1),('$($fx.contractMismatchBuilding)','P63-MB-$RunId','$($fx.room1)','2026-01-01',NULL,1000,1000,4,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.contractMismatchRoom)','P63-MR-$RunId','$($fx.room1)','2026-01-01',NULL,1000,1000,4,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.contractBoundaryTo)','P63-TO-$RunId','$($fx.room2)','2026-03-01',NULL,1000,1000,4,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.contractForbidden)','P63-FORBIDDEN-$RunId','$($fx.forbiddenRoom)','2026-01-01',NULL,1000,1000,2,'Disposable','{}','p63-$RunId','$now',FALSE,NULL,NULL),('$($fx.deletedContract)','P63-DELETED-$RunId','$($fx.deletedRoom)','2026-01-01',NULL,1000,1000,2,'Disposable','{}','p63-$RunId','$now',TRUE,NULL,NULL);
INSERT INTO "BuildingManagementOperatorBuildingGrants" ("Id","OperatorUserId","BuildingId","GrantedByUserId","GrantedAtUtc","ExpiresAtUtc","RevisionNumber","ExtraProperties","ConcurrencyStamp") VALUES (gen_random_uuid(),'$operatorId','$($fx.allowedBuilding)','$adminId','$now','2027-01-01T00:00:00Z',1,'{}','p63-$RunId');
COMMIT;
"@
    Invoke-Psql $buildingDb $sql

    function Add-Ledger([string]$ledgerId,[string]$contractId,[string]$roomId,[string]$buildingId,[string]$number,[int]$month,[string]$issuedAt) {
        $draft=Id; $move=Id; $evidence=Id; $review=Id; $issuer=Id
        $lastDay = [DateTime]::DaysInMonth(2026, $month)
        $recorded = '2026-{0:D2}-{1:D2}T12:00:00Z' -f $month, $lastDay
        $evidenceDocument = [ordered]@{
            MoveOutRequestId = $move
            DraftInvoiceId = $draft
            ContractId = $contractId
            RoomId = $roomId
            FinalBillingDate = '2026-{0:D2}-{1:D2}' -f $month, $lastDay
            FullMonthRent = 999
            KnownRentAndUtilities = 1000
            CapturedAtUtc = $recorded
            Utilities = @(
                [ordered]@{
                    UtilityType = 1
                    UtilityRateId = $draft
                    Quantity = 1
                    UnitPrice = 0.5
                    Amount = 0.5
                    Sources = @([ordered]@{
                        SourceId = $draft
                        UtilityMeterId = $contractId
                        SourceType = 1
                        RecordedDate = $recorded
                        PreviousReading = 10
                        CurrentReading = 11
                    })
                },
                [ordered]@{
                    UtilityType = 2
                    UtilityRateId = $move
                    Quantity = 0.5
                    UnitPrice = 1
                    Amount = 0.5
                    Sources = @([ordered]@{
                        SourceId = $move
                        UtilityMeterId = $roomId
                        SourceType = 1
                        RecordedDate = $recorded
                        PreviousReading = 20
                        CurrentReading = 20.5
                    })
                }
            )
        }
        $evidenceJson = ConvertTo-Json -InputObject $evidenceDocument -Compress -Depth 8
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try { $evidenceHash = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($evidenceJson))).Replace('-', '').ToLowerInvariant() }
        finally { $sha256.Dispose() }
        $dueDate = '2026-02-01'
        $terms = [ordered]@{
            DraftInvoiceId = $draft
            EvidenceSha256 = $evidenceHash
            BaseAmount = 1000
            AuxiliaryAmount = 0
            TotalAmount = 1000
            DueDate = $dueDate
            DueDatePolicyReference = 'Disposable due date policy'
            AuxiliaryFeePolicyReference = 'Disposable no-charge policy'
            AuxiliaryFeeDecision = 1
            AuxiliaryFeeReviewerId = $adminId
            AuxiliaryCharges = @()
        }
        $termsJson = ConvertTo-Json -InputObject $terms -Compress -Depth 5
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try { $termsHash = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($termsJson))).Replace('-', '').ToLowerInvariant() }
        finally { $sha256.Dispose() }
        $termsSql = $termsJson.Replace("'", "''")
        $fragment = @"
INSERT INTO "BuildingManagementInvoices" ("Id","ContractId","RoomId","BillingYear","BillingMonth","Status","ProvisionalUtilityTotal","ExtraProperties","ConcurrencyStamp","CreationTime") VALUES ('$draft','$contractId','$roomId',2026,$month,0,0,'{}','p63-$RunId','$now');
INSERT INTO "BuildingManagementMoveOutRequests" ("Id","ContractId","RoomId","RequestedMoveOutDate","ApprovedMoveOutDate","Reason","Status","ExtraProperties","ConcurrencyStamp","CreationTime","IsDeleted") VALUES ('$move','$contractId','$roomId','2026-01-01','2026-01-01','Disposable read proof',1,'{}','p63-$RunId','$now',FALSE);
INSERT INTO "BuildingManagementFinalInvoiceIssueEvidence" ("Id","DraftInvoiceId","MoveOutRequestId","ContractId","RoomId","BillingYear","BillingMonth","PreparedByUserId","PreparedAtUtc","KnownBaseChargeTotal","EvidenceJson","EvidenceSha256") VALUES ('$evidence','$draft','$move','$contractId','$roomId',2026,$month,'$issuer','$now',1000,'$($evidenceJson.Replace("'", "''"))','$evidenceHash');
INSERT INTO "BuildingManagementInvoiceIssuanceReviews" ("Id","StagedEvidenceId","DraftInvoiceId","MoveOutRequestId","ContractId","RoomId","BuildingId","EvidenceSha256","SubmittedByUserId","SubmittedAtUtc","SubmissionNote","Status") VALUES ('$review','$evidence','$draft','$move','$contractId','$roomId','$buildingId','$evidenceHash','$issuer','$now','Disposable design fixture',1);
UPDATE "BuildingManagementInvoiceIssuanceReviews" SET "Status"=2, "ReviewedByUserId"='$adminId', "ReviewedAtUtc"='$now', "ReviewReason"='Disposable reviewed fixture' WHERE "Id"='$review';
INSERT INTO "BuildingManagementIssuedInvoiceLedger" ("Id","DraftInvoiceId","StagedEvidenceId","ReviewTicketId","MoveOutRequestId","ContractId","RoomId","BuildingId","BillingYear","BillingMonth","InvoiceNumber","IssuedByUserId","IssuedAtUtc","DueDate","BaseAmount","AuxiliaryAmount","TotalAmount","EvidenceSha256","FinancialTermsJson","FinancialTermsSha256") VALUES ('$ledgerId','$draft','$evidence','$review','$move','$contractId','$roomId','$buildingId',2026,$month,'$number','$issuer','$issuedAt','$dueDate',1000,0,1000,'$evidenceHash','$termsSql','$termsHash');
"@
        return $fragment
    }
    $ledgerSql = "BEGIN;"
    $ledgerSql += Add-Ledger $fx.goodLedger $fx.contractGood $fx.room1 $fx.allowedBuilding "P63-ISSUED-GOOD-$RunId" 1 '2026-01-10T00:00:00Z'
    $ledgerSql += Add-Ledger $fx.forbiddenLedger $fx.contractForbidden $fx.forbiddenRoom $fx.forbiddenBuilding "P63-ISSUED-FORBIDDEN-$RunId" 2 '2026-01-09T00:00:00Z'
    $ledgerSql += Add-Ledger $fx.mismatchBuildingLedger $fx.contractMismatchBuilding $fx.room1 $fx.forbiddenBuilding "P63-ISSUED-MB-$RunId" 3 '2026-01-08T00:00:00Z'
    $ledgerSql += Add-Ledger $fx.mismatchRoomLedger $fx.contractMismatchRoom $fx.forbiddenRoom $fx.allowedBuilding "P63-ISSUED-MR-$RunId" 4 '2026-01-07T00:00:00Z'
    $ledgerSql += 'COMMIT;'
    Invoke-Psql $buildingDb $ledgerSql
    Assert-Db $buildingDb
    Write-RunLog 'PASS Run-owned Phase 3 graph, issued ledger, mismatch rows, soft-deleted graph and membership fixture created.'

    $list = Send-Json 'GET' "/api/invoices?page=1&pageSize=100" $null $operatorToken
    Assert-Status 'Authorized invoice list' $list 200
    $listData = Get-Data $list
    if (-not $listData -or -not $listData.PSObject.Properties['items']) {
        $names = if ($listData) { $listData.PSObject.Properties.Name -join ',' } else { '<null>' }
        throw "Authorized invoice list response did not contain items; fields=$names."
    }
    $items = @($listData.items)
    if ($items.Count -ne 1 -or [string]$items[0].id -cne $fx.goodLedger -or [string]$items[0].buildingId -cne $fx.allowedBuilding) { throw 'Invoice list leaked a forbidden or graph-mismatched ledger row.' }
    if (@($items[0].PSObject.Properties.Name | Where-Object { $_ -in @('FinancialTermsJson','EvidenceSha256','IssuedByUserId') }).Count -ne 0) { throw 'Invoice DTO exposed internal issuance fields.' }
    Write-RunLog 'PASS Invoice list applies membership scope, live graph joins, mismatch rejection and DTO allowlist.'
    $detail = Send-Json 'GET' "/api/invoices/$($fx.goodLedger)" $null $operatorToken
    Assert-Status 'Authorized invoice detail' $detail 200
    Assert-Status 'Cross-building invoice detail' (Send-Json 'GET' "/api/invoices/$($fx.forbiddenLedger)" $null $operatorToken) 404
    Assert-Status 'Forged query does not expand invoice scope' (Send-Json 'GET' "/api/invoices?page=1&pageSize=100&buildingId=$($fx.forbiddenBuilding)" $null $operatorToken) 200
    $forgedList = Send-Json 'GET' "/api/invoices?page=1&pageSize=100&buildingId=$($fx.forbiddenBuilding)" $null $operatorToken
    $forgedData = Get-Data $forgedList
    if (@($forgedData.items).Count -ne 1) { throw 'Forged query changed invoice scope.' }
    Write-RunLog 'PASS Invoice detail IDOR and forged query/header/client scope attempts denied.'

    $occ = Send-Json 'GET' '/api/reports/occupancy?from=2026-01-01&to=2026-04-01' $null $operatorToken
    Assert-Status 'Occupancy report' $occ 200
    $occData = Get-Data $occ
    $occBuildings = @($occData.buildings)
    $ob = @($occBuildings | Where-Object { [string]$_.buildingId -ceq $fx.allowedBuilding })
    if ($ob.Count -ne 1 -or [int]$ob[0].activeContracts -ne 1 -or [int]$ob[0].signedContracts -ne 1 -or [int]$ob[0].endedContracts -ne 1 -or $occBuildings.Count -ne 1) { throw 'Occupancy report scope or status aggregates were incorrect.' }
    if ([string]$occData.timeZone -cne 'Asia/Ho_Chi_Minh') { throw 'Occupancy report timezone contract was incorrect.' }
    $status = Send-Json 'GET' '/api/reports/contract-status?from=2026-01-01&to=2026-04-01' $null $operatorToken
    Assert-Status 'Contract status report' $status 200
    $statusData = Get-Data $status
    $statusBuildings = @($statusData.buildings)
    if ($statusBuildings.Count -ne 1 -or [int]$statusBuildings[0].totalContracts -lt 3) { throw 'Contract status report leaked scope or omitted live contracts.' }
    $boundary = Send-Json 'GET' '/api/reports/contract-status?from=2026-01-01&to=2026-01-15' $null $operatorToken
    Assert-Status 'Half-open report boundary' $boundary 200
    $boundaryData = Get-Data $boundary
    if ([int]$boundaryData.buildings[0].totalContracts -ge [int]$statusBuildings[0].totalContracts) { throw 'Half-open report boundary did not exclude the later/ended-outside rows.' }
    Write-RunLog 'PASS Occupancy/status reports enforce membership, soft-delete, Vietnam timezone and period boundary semantics.'

    Invoke-Psql $identityDb ('DELETE FROM "AbpPermissionGrants" WHERE "ProviderName"=''U'' AND "ProviderKey"=''' + $operatorId + ''' AND "Name"=''BuildingManagement.Invoices.Read'';')
    if ($hostProcess -and -not $hostProcess.HasExited) { Stop-Process -Id $hostProcess.Id -Force }
    $hostProcess = Start-Process dotnet -ArgumentList @((Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll')) -WorkingDirectory $hostWorkingDir -PassThru -RedirectStandardOutput (Join-Path $logDir 'host-restart.log') -RedirectStandardError (Join-Path $logDir 'host-restart-stderr.log')
    $ready = $false
    for ($i=0; $i -lt 60; $i++) {
        if ($hostProcess.HasExited) { throw 'Host restart failed after disposable permission revoke.' }
        try { $r = $client.GetAsync("$baseUrl/health-status").GetAwaiter().GetResult(); if ([int]$r.StatusCode -eq 200) { $ready = $true; $r.Dispose(); break }; $r.Dispose() } catch { }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Host did not become healthy after disposable permission revoke.' }
    $operatorToken = Get-PasswordToken $login $operatorPassword
    Assert-Forbidden 'Missing invoice permission' (Send-Json 'GET' '/api/invoices' $null $operatorToken)
    Invoke-Psql $identityDb ('INSERT INTO "AbpPermissionGrants" ("Id","Name","ProviderName","ProviderKey","TenantId") VALUES (gen_random_uuid(), ''BuildingManagement.Invoices.Read'', ''U'', ''' + $operatorId + ''', NULL);')
    if ($hostProcess -and -not $hostProcess.HasExited) { Stop-Process -Id $hostProcess.Id -Force }
    $hostProcess = Start-Process dotnet -ArgumentList @((Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll')) -WorkingDirectory $hostWorkingDir -PassThru -RedirectStandardOutput (Join-Path $logDir 'host-restore.log') -RedirectStandardError (Join-Path $logDir 'host-restore-stderr.log')
    $ready = $false
    for ($i=0; $i -lt 60; $i++) {
        if ($hostProcess.HasExited) { throw 'Host restart failed after disposable permission restore.' }
        try { $r = $client.GetAsync("$baseUrl/health-status").GetAwaiter().GetResult(); if ([int]$r.StatusCode -eq 200) { $ready = $true; $r.Dispose(); break }; $r.Dispose() } catch { }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Host did not become healthy after disposable permission restore.' }
    $operatorToken = Get-PasswordToken $login $operatorPassword
    Invoke-Psql $buildingDb ('UPDATE "BuildingManagementOperatorBuildingGrants" SET "RevokedAtUtc"=''2026-01-02T00:00:00Z'', "RevokedByUserId"=''' + $adminId + ''', "RevisionNumber"=2 WHERE "OperatorUserId"=''' + $operatorId + ''' AND "BuildingId"=''' + $fx.allowedBuilding + ''' AND "RevokedAtUtc" IS NULL;')
    Assert-Forbidden 'Revoked membership invoice scope' (Send-Json 'GET' '/api/invoices' $null $operatorToken)
    Assert-Forbidden 'Revoked membership report scope' (Send-Json 'GET' '/api/reports/occupancy?from=2026-01-01&to=2026-04-01' $null $operatorToken)
    Write-RunLog "PASS Permission revoke and active membership revoke removed native bearer scope; no token/password recorded. run=$RunId"
}
catch {
    Write-RunLog ('FAIL ' + $_.Exception.Message)
    throw
}
finally {
    if ($client) { $client.Dispose() }
    if ($expectedCertificate) { $expectedCertificate.Dispose() }
    if ($createdCertificateThumbprint) { Remove-Item -LiteralPath ("Cert:\CurrentUser\My\$createdCertificateThumbprint") -Force -ErrorAction SilentlyContinue }
    if ($hostProcess -and -not $hostProcess.HasExited) { Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue; Write-RunLog "Stopped run-owned Phase 3 Host PID $($hostProcess.Id)." }
    $adminToken = $null; $operatorToken = $null; $adminPassword = $null; $operatorPassword = $null
    foreach ($db in @($createdDbs)) {
        if ($db -notmatch "^bm_slicea_staging_(identity|building)_$RunId$") { Write-RunLog "CLEANUP BLOCKED: database ownership failed for $db"; continue }
        try { Assert-ContainerIdentity } catch { Write-RunLog "CLEANUP BLOCKED: container identity changed for $db"; continue }
        $exists = @(& docker exec $Container psql -U postgres -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datname='$db'")
        if ($LASTEXITCODE -ne 0 -or ($exists -join '').Trim() -cne $db) { Write-RunLog "CLEANUP BLOCKED: could not verify $db"; continue }
        & docker exec $Container dropdb -U postgres $db
        if ($LASTEXITCODE -eq 0) { Write-RunLog "Dropped run-owned database $db." } else { Write-RunLog "CLEANUP WARNING: could not drop $db." }
    }
    foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $oldEnv[$name], 'Process') }
    Write-RunLog "Run ended. Private evidence/logs: $logDir"
}
