[CmdletBinding()]
param(
    [string]$RunId = ([Guid]::NewGuid().ToString('N').Substring(0, 12)),
    [string]$Container = 'bm-p21-pg-15432',
    [int]$PostgresPort = 15432,
    [int]$HostPort = 44322,
    [switch]$MobileUi,
    [string]$MobileUiControlPath = ''
)

# P6.2 Tenant read-only proof. This runner creates two run-owned databases,
# uses no Slice A staging profile, seeds synthetic graph data only there, and
# removes only resources whose ownership it can verify.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Net.Http
if (-not ('P62TenantTlsValidator' -as [type])) {
    $httpAssembly = 'System.Net.Http.dll'
    $systemAssembly = 'System.dll'
    $securityAssembly = 'System.Security.dll'
    $source = @'
using System;
using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

public static class P62TenantTlsValidator
{
    public static string ExpectedThumbprint;
    public static string LogPath;
    public static readonly Func<HttpRequestMessage, X509Certificate2, X509Chain, SslPolicyErrors, bool> Callback = Validate;

    private static void Log(string message)
    {
        if (!string.IsNullOrWhiteSpace(LogPath))
        {
            try { System.IO.File.AppendAllText(LogPath, message + Environment.NewLine); } catch { }
        }
    }

    public static bool Validate(HttpRequestMessage request, X509Certificate2 certificate, X509Chain chain, SslPolicyErrors errors)
    {
        if (request == null || request.RequestUri == null || certificate == null)
        {
            Log("reject: missing request/certificate");
            return false;
        }
        var dnsName = certificate.GetNameInfo(X509NameType.DnsName, false);
        var pinMatch = string.Equals(certificate.Thumbprint, ExpectedThumbprint, StringComparison.OrdinalIgnoreCase);
        var validNow = certificate.NotBefore.ToUniversalTime() <= DateTime.UtcNow && certificate.NotAfter.ToUniversalTime() >= DateTime.UtcNow;
        var hostMatch = string.Equals(request.RequestUri.Host, "localhost", StringComparison.Ordinal);
        Log("host=" + request.RequestUri.Host + " errors=" + errors + " presented=" + certificate.Thumbprint + " expected=" + ExpectedThumbprint + " dns=" + dnsName + " pin=" + pinMatch + " valid=" + validNow + " host=" + hostMatch);
        return pinMatch && validNow && hostMatch;
    }
}
'@
    Add-Type -TypeDefinition $source -ReferencedAssemblies @($httpAssembly, $systemAssembly, $securityAssembly)
}
if ($RunId -cnotmatch '^[0-9a-f]{12}$') { throw 'RunId must be 12 lowercase hex characters.' }
if ($PostgresPort -ne 15432) { throw 'Only the reviewed disposable PostgreSQL port 15432 is allowed.' }
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$hostProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.HttpApi.Host\NgocTrangHouseManagementSystem.HttpApi.Host.csproj'
$migratorProject = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator\NgocTrangHouseManagementSystem.DbMigrator.csproj'
$migratorDir = Join-Path $root 'src\NgocTrangHouseManagementSystem.DbMigrator'
$bmEfProject = Join-Path $root 'modules\buildingmanagement\src\BuildingManagement.EntityFrameworkCore\BuildingManagement.EntityFrameworkCore.csproj'
$identityDb = "bm_tenant_p2_identity_$RunId"
$buildingDb = "bm_tenant_p2_building_$RunId"
$baseUrl = "https://localhost:$HostPort"
$logDir = Join-Path (Join-Path $env:USERPROFILE 'NgocTrang-Test-Logs') "p62-tenant-$RunId-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
New-Item -ItemType Directory -Path $logDir | Out-Null
if ([string]::IsNullOrWhiteSpace($MobileUiControlPath)) {
    $MobileUiControlPath = Join-Path $logDir 'mobile-ui-control.json'
}
$envNames = @('ASPNETCORE_ENVIRONMENT','DOTNET_ENVIRONMENT','ASPNETCORE_URLS','ConnectionStrings__Default','ConnectionStrings__BuildingManagement','AuthServer__CertificatePassPhrase','AuthServer__Authority','App__SelfUrl','Kestrel__Certificates__Default__Path','Kestrel__Certificates__Default__Password','NgocTrang__LocalBootstrap__AdminPassword','P62_MOBILE_UI_PASSWORD','BuildingManagement__SliceAStaging__Enabled','BuildingManagement__SliceAStaging__Activation','BuildingManagement__SliceARosterStaging__Enabled','BuildingManagement__SliceARosterStaging__Activation','BuildingManagement__OwnerRecovery__Enabled','BuildingManagement__Bootstrap__RootUserIds__0')
$oldEnv = @{}
foreach ($name in $envNames) { $oldEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
$originalCertCallback = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
$createdDbs = [System.Collections.Generic.List[string]]::new()
$containerId = $null
$pgPassword = $null
$hostProcess = $null
$client = $null
$expectedCertificate = $null
$createdCertificateThumbprint = $null
$tenantPassword = $null
$adminToken = $null
$tenantTokens = @{}
$fixture = @{}

function Write-RunLog([string]$Message) {
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    Write-Host $line
    Add-Content -Path (Join-Path $logDir 'proof.log') -Value $line -Encoding utf8
}
function Assert-ContainerIdentity {
    $currentId = ((& docker inspect --format '{{.Id}}' $Container) -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $currentId -cne $containerId) {
        throw 'Disposable PostgreSQL container identity changed; refusing to continue or clean up.'
    }
}
function Invoke-Psql([string]$Database, [string]$Sql) {
    Assert-ContainerIdentity
    $result = @($Sql | & docker exec -i $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -t -A)
    if ($LASTEXITCODE -ne 0) { throw "PostgreSQL command failed for owned DB $Database." }
    return (($result | ForEach-Object { [string]$_ }) -join "`n").Trim()
}
function Assert-DbIdentity([string]$Database) {
    # psql inside the disposable container uses its local Unix socket, where
    # inet_server_port() is NULL. Confirm the selected database here; the
    # separately checked docker port mapping proves host access is 15432.
    $actual = Invoke-Psql $Database 'SELECT current_database();'
    if ($actual -cne $Database) { throw "Database identity mismatch: $actual" }
}
function New-Secret {
    $bytes = New-Object byte[] 28
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $raw = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','A').Replace('/','b')
    return ('Aa9!' + $raw + 'Zz7#')
}
function Send-Json([string]$Method, [string]$Path, $Body = $null, [string]$Token = $null) {
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), "$baseUrl$Path")
    try {
        $request.Headers.Accept.ParseAdd('application/json')
        if ($Token) { $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $Token) }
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
        if (-not $response.IsSuccessStatusCode) { throw 'OpenIddict password token request failed; body omitted.' }
        $token = [string](ConvertFrom-Json -InputObject $text).access_token
        if ($token.Split('.').Count -ne 3) { throw 'Token response was not a JWT.' }
        return $token
    } finally { $response.Dispose() }
}
function Assert-Status([string]$Name, $Response, [int]$Expected) {
    if ($Response.Status -ne $Expected) { throw "$Name expected HTTP $Expected, got $($Response.Status)." }
    Write-RunLog "PASS $Name HTTP $Expected"
}

try {
    # The selected P62 host port must be free, while the Owner host port
    # remains protected. A separate disposable lane on 44321 is allowed when
    # P62 is explicitly isolated on another host port.
    foreach ($port in @($HostPort, 44311) | Select-Object -Unique) {
        if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) { throw "Port $port already has a listener; refusing collision." }
    }
    $pgListeners = @(Get-NetTCPConnection -LocalPort 15432 -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalAddress -eq '127.0.0.1' })
    if ($pgListeners.Count -eq 0) { throw 'No loopback listener exists on 15432.' }
    $containerNames = @(& docker ps --format '{{.Names}}')
    if ($LASTEXITCODE -ne 0 -or $containerNames -notcontains $Container) { throw "Disposable container $Container is not running." }
    $containerId = ((& docker inspect --format '{{.Id}}' $Container) -join '').Trim()
    if ($LASTEXITCODE -ne 0 -or $containerId -notmatch '^[0-9a-f]{64}$') { throw 'Could not pin the disposable PostgreSQL container identity.' }
    $containerPort = (& docker port $Container 5432/tcp)
    if ($LASTEXITCODE -ne 0 -or $containerPort -notmatch '^127\.0\.0\.1:15432$') { throw 'Container port mapping does not match the approved loopback endpoint.' }
    $containerEnv = @(& docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' $Container)
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the disposable PostgreSQL environment.' }
    $passwordEntry = $containerEnv | Where-Object { $_ -like 'POSTGRES_PASSWORD=*' } | Select-Object -First 1
    if ($null -eq $passwordEntry -or $passwordEntry.Length -le 'POSTGRES_PASSWORD='.Length) { throw 'Disposable PostgreSQL password is not available from owned container metadata.' }
    $pgPassword = $passwordEntry.Substring('POSTGRES_PASSWORD='.Length)
    $existing = @(& docker exec $Container psql -U postgres -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datname IN ('$identityDb','$buildingDb')")
    if ($LASTEXITCODE -ne 0 -or $existing.Count -gt 0) { throw 'Run-specific database collision or database check failure.' }
    foreach ($db in @($identityDb,$buildingDb)) {
        & docker exec $Container createdb -U postgres $db
        if ($LASTEXITCODE -ne 0) { throw "Could not create run database $db." }
        $createdDbs.Add($db)
        Assert-DbIdentity $db
    }
    Write-RunLog "Created isolated DBs for run $RunId; PostgreSQL container and port verified."
    Assert-ContainerIdentity

    [Environment]::SetEnvironmentVariable('ConnectionStrings__Default', "Host=127.0.0.1;Port=15432;Database=$identityDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('ConnectionStrings__BuildingManagement', "Host=127.0.0.1;Port=15432;Database=$buildingDb;Username=postgres;Password=$pgPassword", 'Process')
    [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword', (New-Secret), 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceAStaging__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__SliceARosterStaging__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__OwnerRecovery__Enabled', 'false', 'Process')
    [Environment]::SetEnvironmentVariable('BuildingManagement__Bootstrap__RootUserIds__0', $null, 'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_ENVIRONMENT','Staging','Process')
    [Environment]::SetEnvironmentVariable('DOTNET_ENVIRONMENT','Staging','Process')
    [Environment]::SetEnvironmentVariable('AuthServer__Authority',$baseUrl,'Process')
    [Environment]::SetEnvironmentVariable('App__SelfUrl',$baseUrl,'Process')

    Write-RunLog 'Building and migrating only the run-owned databases.'
    & dotnet build -c Release $migratorProject *> (Join-Path $logDir 'migrator-build.log')
    if ($LASTEXITCODE -ne 0) { throw 'DbMigrator build failed; see private run log.' }
    & dotnet run --no-build --no-launch-profile -c Release --project $migratorProject *> (Join-Path $logDir 'migrator.log')
    if ($LASTEXITCODE -ne 0) { throw 'Identity migration failed; see private run log.' }
    Push-Location $migratorDir
    try {
        & dotnet ef database update --project $bmEfProject --startup-project $migratorProject --context BuildingManagementDbContext *> (Join-Path $logDir 'building-migration.log')
    } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { throw 'BuildingManagement migration failed; see private run log.' }
    Assert-DbIdentity $identityDb; Assert-DbIdentity $buildingDb

    $hostOut = Join-Path $logDir 'host-bin'
    & dotnet build -c Release $hostProject -o $hostOut *> (Join-Path $logDir 'host-build.log')
    if ($LASTEXITCODE -ne 0) { throw 'Host build failed; see private run log.' }
    # Keep the process working directory inside this run's private output; the
    # staged certificate and generated logs must not touch the source tree.
    $hostWorkingDir = $hostOut
    $pfx = Join-Path $hostWorkingDir 'openiddict.pfx'
    $certPassword = New-Secret
    # dotnet dev-certs may reuse an existing certificate whose SAN is not
    # localhost (Docker Desktop can expose host.containers.internal). Create a
    # run-owned localhost certificate explicitly instead of weakening TLS.
    $certStorePath = 'Cert:\CurrentUser\My'
    if ($MobileUi) {
        $mobileCertThumbprint = '47FD096356B674B75B5885DAF0A03A4B29C1D452'
        $createdCertificate = Get-ChildItem -Path $certStorePath | Where-Object Thumbprint -eq $mobileCertThumbprint | Select-Object -First 1
        if ($null -eq $createdCertificate -or -not $createdCertificate.HasPrivateKey) {
            throw 'Mobile UI gate requires the reviewed localhost certificate with an available private key.'
        }
        $createdCertificateThumbprint = $null
    }
    else {
        $createdCertificate = New-SelfSignedCertificate -DnsName 'localhost' -CertStoreLocation $certStorePath -NotBefore (Get-Date).AddMinutes(-5) -NotAfter (Get-Date).AddHours(8) -KeyExportPolicy Exportable -Type SSLServerAuthentication
        $createdCertificateThumbprint = $createdCertificate.Thumbprint
    }
    $certSecurePassword = ConvertTo-SecureString -String $certPassword -AsPlainText -Force
    Export-PfxCertificate -Cert $createdCertificate -FilePath $pfx -Password $certSecurePassword | Out-Null
    $certSecurePassword = $null
    if (-not (Test-Path -LiteralPath $pfx)) { throw 'Could not provision trusted local HTTPS certificate.' }
    $expectedCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $pfx, $certPassword,
        [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    $certNow = [DateTime]::UtcNow
    if ([string]::IsNullOrWhiteSpace($expectedCertificate.Thumbprint) -or
        $expectedCertificate.NotBefore.ToUniversalTime() -gt $certNow -or
        $expectedCertificate.NotAfter.ToUniversalTime() -lt $certNow) {
        throw 'Disposable HTTPS certificate was not suitable for localhost pinning.'
    }
    [Environment]::SetEnvironmentVariable('AuthServer__CertificatePassPhrase',$certPassword,'Process')
    [Environment]::SetEnvironmentVariable('Kestrel__Certificates__Default__Path',$pfx,'Process')
    [Environment]::SetEnvironmentVariable('Kestrel__Certificates__Default__Password',$certPassword,'Process')
    [Environment]::SetEnvironmentVariable('ASPNETCORE_URLS',$baseUrl,'Process')
    $hostProcess = Start-Process -FilePath 'dotnet' -ArgumentList @((Join-Path $hostOut 'NgocTrangHouseManagementSystem.HttpApi.Host.dll')) -WorkingDirectory $hostWorkingDir -PassThru -RedirectStandardOutput (Join-Path $logDir 'host.log') -RedirectStandardError (Join-Path $logDir 'host-stderr.log')
    [P62TenantTlsValidator]::ExpectedThumbprint = $expectedCertificate.Thumbprint
    [P62TenantTlsValidator]::LogPath = Join-Path $logDir 'tls-validator.log'
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseCookies = $false; $handler.AllowAutoRedirect = $false; $handler.UseProxy = $false
    $handler.ServerCertificateCustomValidationCallback = [P62TenantTlsValidator]::Callback
    $client = [System.Net.Http.HttpClient]::new($handler); $client.Timeout = [TimeSpan]::FromSeconds(20)
    $ready = $false
    for ($i=0; $i -lt 180; $i++) {
        if ($hostProcess.HasExited) { throw "Host exited with code $($hostProcess.ExitCode); see private run log." }
        try {
            $response = $client.GetAsync("$baseUrl/health-status").GetAwaiter().GetResult()
            if ([int]$response.StatusCode -eq 200) {
                $ready = $true
                $response.Dispose()
                break
            }
            $response.Dispose()
        } catch {
            $inner = $_.Exception
            $details = [System.Collections.Generic.List[string]]::new()
            while ($null -ne $inner) {
                $details.Add("$($inner.GetType().Name): $($inner.Message)")
                $inner = $inner.InnerException
            }
            Add-Content -Path (Join-Path $logDir 'tls-probe.log') -Value ("probe failure: " + ($details -join ' <- ')) -Encoding utf8
        }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Host did not become healthy within timeout.' }
    Write-RunLog 'Host healthy; both Slice A flags remain false.'

    $adminPassword = [Environment]::GetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword','Process')
    $adminToken = Get-PasswordToken 'admin' $adminPassword
    $roleResponse = Send-Json 'POST' '/api/identity/roles' @{ name='Tenant'; isDefault=$false; isPublic=$false } $adminToken
    if ($roleResponse.Status -notin @(200,201)) {
        $found = Get-Data (Send-Json 'GET' '/api/identity/roles?maxResultCount=1000' $null $adminToken)
        if (@($found.items | Where-Object { $_.name -ceq 'Tenant' }).Count -ne 1) { throw "Could not establish Tenant role (HTTP $($roleResponse.Status))." }
    }
    $tenantPassword = if ($MobileUi) {
        $mobilePassword = [Environment]::GetEnvironmentVariable('P62_MOBILE_UI_PASSWORD', 'Process')
        if ([string]::IsNullOrWhiteSpace($mobilePassword)) { throw 'Mobile UI mode requires a process-scoped Tenant password.' }
        $mobilePassword
    } else { New-Secret }
    $loginA = "tenant-a-$RunId"; $loginB = "tenant-b-$RunId"; $loginUnlinked = "tenant-u-$RunId"
    $actors = @{}
    foreach ($login in @($loginA,$loginB,$loginUnlinked)) {
        $body = @{ userName=$login; name=$login; surname='Disposable'; email="$login@example.invalid"; phoneNumber=''; password=$tenantPassword; isActive=$true; lockoutEnabled=$true; roleNames=@('Tenant') }
        $created = Send-Json 'POST' '/api/identity/users' $body $adminToken
        if ($created.Status -notin @(200,201)) { throw "Could not create synthetic Identity subject (HTTP $($created.Status)); response omitted." }
        $actor = Get-Data $created
        if ([string]$actor.id -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Identity API did not return an actor ID.' }
        $actors[$login] = [string]$actor.id
    }
    foreach ($login in @($loginA,$loginB,$loginUnlinked)) { $tenantTokens[$login] = Get-PasswordToken $login $tenantPassword }
    $adminToken = $null; [Environment]::SetEnvironmentVariable('NgocTrang__LocalBootstrap__AdminPassword',$null,'Process')

    $fx = @{}; foreach ($key in @('account1','account2','foreignAccount','inactiveAccount','revokedAccount','tenant1','tenant2','tenant3','tenant4','building','floor','room1','room2','contract1','contract2','ct1','ct2','linkA1','linkA2','linkB1','linkSharedA','linkForeignA','linkRevoked','linkInactive','linkInactiveB','linkInactiveA')) { $fx[$key]=[Guid]::NewGuid().ToString() }
    $fx['userA']=$actors[$loginA]; $fx['userB']=$actors[$loginB]; $fx['userU']=$actors[$loginUnlinked]
    $fixture=$fx
    $now=(Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss.ffffff')
    $sql=@"
BEGIN;
INSERT INTO "Buildings" ("Id","Name","Address","Description","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.building)','Tenant proof building','Synthetic address','Disposable only','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementFloors" ("Id","BuildingId","FloorNumber","Name","Description","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.floor)','$($fx.building)',1,'Synthetic floor','Disposable only','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementRooms" ("Id","FloorId","RoomNumber","Name","Area","Capacity","Status","Description","RoomType","Direction","LocationNote","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.room1)','$($fx.floor)','P62-101','Proof room 101',24,2,2,'Disposable only','Standard',3,'Synthetic','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.room2)','$($fx.floor)','P62-102','Proof room 102',24,2,2,'Disposable only','Standard',3,'Synthetic','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementTenants" ("Id","FullName","PhoneNumber","Email","DateOfBirth","Gender","IdentityType","IdentityNumber","PermanentAddress","EmergencyContactName","EmergencyContactPhone","Notes","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.tenant1)','Synthetic Tenant A','0900000001','tenant-a@example.invalid',NULL,3,1,'P62-A-$RunId',NULL,NULL,NULL,'Disposable','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.tenant2)','Synthetic Tenant B','0900000002','tenant-b@example.invalid',NULL,3,1,'P62-B-$RunId',NULL,NULL,NULL,'Disposable','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.tenant3)','Synthetic Tenant C','0900000003','tenant-c@example.invalid',NULL,3,1,'P62-C-$RunId',NULL,NULL,NULL,'Disposable','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.tenant4)','Synthetic Tenant D','0900000004','tenant-d@example.invalid',NULL,3,1,'P62-D-$RunId',NULL,NULL,NULL,'Disposable','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementRentalAccounts" ("Id","AccountNumber","DisplayName","IsActive","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.account1)','P62-RA1-$RunId','Synthetic Account One',TRUE,'{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.account2)','P62-RA2-$RunId','Synthetic Account Two',TRUE,'{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.foreignAccount)','P62-RA3-$RunId','Synthetic Foreign Account',TRUE,'{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.inactiveAccount)','P62-RA4-$RunId','Synthetic Inactive Account',FALSE,'{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.revokedAccount)','P62-RA5-$RunId','Synthetic Revoked Account',TRUE,'{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementRentalAccountUsers" ("Id","RentalAccountId","IdentityUserId","TenantId","AccessRole","IsActive","RevokedAt","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.linkA1)','$($fx.account1)','$($fx.userA)','$($fx.tenant1)',1,TRUE,NULL,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkA2)','$($fx.account2)','$($fx.userA)','$($fx.tenant2)',1,TRUE,NULL,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkB1)','$($fx.account1)','$($fx.userB)','$($fx.tenant1)',2,TRUE,NULL,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkSharedA)','$($fx.account2)','$($fx.userB)','$($fx.tenant2)',2,TRUE,NULL,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkForeignA)','$($fx.foreignAccount)','$($fx.userB)','$($fx.tenant3)',2,TRUE,NULL,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkRevoked)','$($fx.revokedAccount)','$($fx.userB)','$($fx.tenant3)',2,FALSE,'$now','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkInactiveA)','$($fx.inactiveAccount)','$($fx.userA)','$($fx.tenant1)',1,FALSE,'$now','$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.linkInactiveB)','$($fx.inactiveAccount)','$($fx.userB)','$($fx.tenant3)',2,FALSE,'$now','$now',NULL,NULL,NULL,FALSE,NULL,NULL);
INSERT INTO "BuildingManagementContracts" ("Id","ContractNumber","RoomId","RentalAccountId","StartDate","EndDate","ActualEndedAt","EndReason","MonthlyRent","DepositAmount","Status","Notes","ExtraProperties","ConcurrencyStamp","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime","RenewedFromContractId") VALUES ('$($fx.contract1)','P62-CON1-$RunId','$($fx.room1)','$($fx.account1)',CURRENT_DATE,NULL,NULL,NULL,1000,1000,2,'Disposable proof','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL,NULL),('$($fx.contract2)','P62-CON2-$RunId','$($fx.room2)','$($fx.account2)',CURRENT_DATE,NULL,NULL,NULL,2000,2000,2,'Disposable proof','{}','p62-$RunId','$now',NULL,NULL,NULL,FALSE,NULL,NULL,NULL);
INSERT INTO "BuildingManagementContractTenants" ("Id","ContractId","TenantId","Role","CreationTime","CreatorId","LastModificationTime","LastModifierId","IsDeleted","DeleterId","DeletionTime") VALUES ('$($fx.ct1)','$($fx.contract1)','$($fx.tenant1)',1,'$now',NULL,NULL,NULL,FALSE,NULL,NULL),('$($fx.ct2)','$($fx.contract2)','$($fx.tenant2)',1,'$now',NULL,NULL,NULL,FALSE,NULL,NULL);
COMMIT;
"@
    $null=Invoke-Psql $buildingDb $sql
    Assert-DbIdentity $buildingDb

    if ($MobileUi) {
        $uiState = [ordered]@{
            runId = $RunId
            baseUrl = $baseUrl
            tenantLogin = $loginA
            controlPath = $MobileUiControlPath
            certificateThumbprint = $expectedCertificate.Thumbprint
        }
        Set-Content -LiteralPath (Join-Path $logDir 'mobile-ui-state.json') -Value ($uiState | ConvertTo-Json -Compress) -Encoding utf8
        Write-RunLog 'Mobile UI fixture ready; waiting for runtime gate result.'
        $uiDeadline = (Get-Date).AddMinutes(10)
        $uiResult = $null
        while ((Get-Date) -lt $uiDeadline) {
            if (Test-Path -LiteralPath $MobileUiControlPath) {
                $uiResult = (Get-Content -LiteralPath $MobileUiControlPath -Raw -Encoding utf8).Trim()
                if ($uiResult -eq 'PASS') {
                    Write-RunLog 'PASS Mobile UI runtime gate acknowledged.'
                    break
                }
                if ($uiResult -eq 'FAIL') { throw 'Mobile UI runtime gate reported FAIL.' }
            }
            Start-Sleep -Seconds 1
        }
        if ($uiResult -ne 'PASS') { throw 'Mobile UI runtime gate timed out.' }
    }

    $listA=Send-Json 'GET' '/api/mobile/rental-account' $null $tenantTokens[$loginA]
    Assert-Status 'Tenant A account list' $listA 200
    $dataA=Get-Data $listA
    if (@($dataA).Count -ne 2 -or (@($dataA.id) -notcontains $fx.account1) -or (@($dataA.id) -notcontains $fx.account2)) { throw 'Tenant A did not receive exactly the two linked active accounts.' }
    foreach ($item in @($dataA)) {
        $properties=@($item.PSObject.Properties.Name)
        if ($properties | Where-Object { $_ -notin @('id','accountNumber','displayName') }) { throw 'Account summary exposed fields outside the allowlist.' }
    }
    Write-RunLog 'PASS Tenant A list contains exactly two active linked accounts and only allowlisted fields.'
    foreach ($accountId in @($fx.account1,$fx.account2)) {
        $detail=Send-Json 'GET' "/api/mobile/rental-account/$accountId" $null $tenantTokens[$loginA]
        Assert-Status "Tenant A detail $accountId" $detail 200
        $detailData=Get-Data $detail
        if ([string]$detailData.account.id -cne $accountId) { throw 'Detail returned a different account than the selected linked account.' }
    }
    $revokeSql = @"
UPDATE "BuildingManagementRentalAccountUsers" SET "IsActive"=FALSE, "RevokedAt"=CURRENT_TIMESTAMP WHERE "Id"='$($fx.linkA2)' AND "IdentityUserId"='$($fx.userA)' AND "RentalAccountId"='$($fx.account2)';
"@
    $null=Invoke-Psql $buildingDb $revokeSql
    $postRevoke=Send-Json 'GET' "/api/mobile/rental-account/$($fx.account2)" $null $tenantTokens[$loginA]
    Assert-Status 'Post-revoke scope loss' $postRevoke 403
    Write-RunLog 'PASS Revoking an active link removed detail scope immediately.'
    $graphMismatchSql = @"
UPDATE "BuildingManagementRooms" SET "IsDeleted"=TRUE, "DeletionTime"=CURRENT_TIMESTAMP WHERE "Id"='$($fx.room1)';
"@
    $null=Invoke-Psql $buildingDb $graphMismatchSql
    $graphMismatch=Send-Json 'GET' "/api/mobile/rental-account/$($fx.account1)" $null $tenantTokens[$loginA]
    Assert-Status 'Missing active room graph' $graphMismatch 403
    Write-RunLog 'PASS Missing active Room graph denied overview.'
    $listB=Send-Json 'GET' '/api/mobile/rental-account' $null $tenantTokens[$loginB]
    Assert-Status 'Tenant B list' $listB 200
    $dataB=Get-Data $listB
    if (@($dataB).Count -ne 3 -or (@($dataB.id) -contains $fx.inactiveAccount) -or (@($dataB.id) -contains $fx.revokedAccount)) { throw 'Tenant B list included an inactive or revoked account.' }
    Write-RunLog 'PASS Tenant B list excludes inactive and revoked accounts.'
    $shared=Send-Json 'GET' "/api/mobile/rental-account/$($fx.account2)" $null $tenantTokens[$loginB]
    Assert-Status 'Second login shared account detail' $shared 200
    $foreign=Send-Json 'GET' "/api/mobile/rental-account/$($fx.foreignAccount)" $null $tenantTokens[$loginA]
    Assert-Status 'Cross-account IDOR' $foreign 403
    Write-RunLog 'PASS Cross-account IDOR denied HTTP 403.'
    $me=Send-Json 'GET' '/api/mobile/rental-account/me' $null $tenantTokens[$loginB]
    if ($me.Status -notin @(400,403)) { throw "Multi-account /me expected typed selection error HTTP 400/403; got $($me.Status)." }
    if ($me.Text -notmatch 'AccountSelectionRequired|selection|required') { throw 'Multi-account /me response did not communicate selection-required.' }
    Write-RunLog "PASS Multi-account /me selection required (HTTP $($me.Status))."
    $anon=Send-Json 'GET' '/api/mobile/rental-account' $null $null
    if ($anon.Status -ne 302 -or $anon.Location -notmatch 'httpStatusCode=401') { throw "Anonymous list expected a 302 challenge redirect encoding httpStatusCode=401; got HTTP $($anon.Status), Location '$($anon.Location)'" }
    Write-RunLog 'PASS Anonymous Tenant list denied by 302 cookie challenge redirect (Location encodes httpStatusCode=401).'
    $unlinkedList=Send-Json 'GET' '/api/mobile/rental-account' $null $tenantTokens[$loginUnlinked]
    Assert-Status 'Truly unlinked account list' $unlinkedList 200
    if (@(Get-Data $unlinkedList).Count -ne 0) { throw 'Truly unlinked subject received rental accounts.' }
    Write-RunLog 'PASS Truly unlinked subject received an empty account list.'
    $unlinked=Send-Json 'GET' "/api/mobile/rental-account/$($fx.account1)" $null $tenantTokens[$loginUnlinked]
    Assert-Status 'Truly unlinked detail' $unlinked 403
    Write-RunLog 'PASS Truly unlinked detail denied HTTP 403.'
    $inactive=Send-Json 'GET' "/api/mobile/rental-account/$($fx.inactiveAccount)" $null $tenantTokens[$loginA]
    Assert-Status 'Inactive account detail' $inactive 403
    Write-RunLog 'PASS Inactive account denied HTTP 403.'
    $revoked=Send-Json 'GET' "/api/mobile/rental-account/$($fx.revokedAccount)" $null $tenantTokens[$loginB]
    Assert-Status 'Revoked link detail' $revoked 403
    Write-RunLog 'PASS Revoked link denied HTTP 403.'
    Write-RunLog "PASS proof complete run=$RunId; no token or password recorded."
}
catch {
    Write-RunLog ("FAIL " + $_.Exception.Message)
    throw
}
finally {
    if ($client) { $client.Dispose() }
    if ($expectedCertificate) { $expectedCertificate.Dispose() }
    if ($createdCertificateThumbprint) {
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\$createdCertificateThumbprint") -Force -ErrorAction SilentlyContinue
    }
    if ($hostProcess -and -not $hostProcess.HasExited) { Stop-Process -Id $hostProcess.Id -Force -ErrorAction SilentlyContinue; Write-RunLog "Stopped run-owned Host PID $($hostProcess.Id)." }
    $tenantTokens.Clear(); $tenantPassword=$null; $adminToken=$null
    foreach ($db in @($createdDbs)) {
        $prefix = if ($db -eq $identityDb) { "bm_tenant_p2_identity_$RunId" } else { "bm_tenant_p2_building_$RunId" }
        if ($db -cne $prefix -or $db -notmatch "^bm_tenant_p2_(identity|building)_$RunId$") { Write-RunLog "CLEANUP BLOCKED: ownership check failed for $db"; continue }
        try { Assert-ContainerIdentity } catch { Write-RunLog "CLEANUP BLOCKED: container ownership changed for $db"; continue }
        $check = @(& docker exec $Container psql -U postgres -d postgres -t -A -c "SELECT datname FROM pg_database WHERE datname='$db'")
        if ($LASTEXITCODE -ne 0 -or ($check -join '').Trim() -cne $db) { Write-RunLog "CLEANUP BLOCKED: could not verify ownership/existence for $db"; continue }
        & docker exec $Container dropdb -U postgres $db
        if ($LASTEXITCODE -eq 0) { Write-RunLog "Dropped run-owned database $db." } else { Write-RunLog "CLEANUP WARNING: could not drop $db; inspect manually." }
    }
    foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $oldEnv[$name], 'Process') }
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $originalCertCallback
    Write-RunLog "Run ended. Safe evidence/logs: $logDir"
}
