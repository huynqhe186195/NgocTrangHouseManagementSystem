[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$IdentityDatabase,

    [Parameter(Mandatory = $true)]
    [string]$BuildingDatabase,

    [string]$BaseUrl = 'https://localhost:44321',
    [string]$Container = 'bm-p21-pg-15432',
    [string]$PostgresPassword = 'postgres',
    [switch]$IUnderstandDisposableOnly
)

# P4.3 MOBILE SMOKE FIXTURE - disposable lane only.
#
# This script creates three real ABP Identity users through the local API and
# seeds a synthetic RentalAccount graph in the disposable BuildingManagement
# database. It must never be pointed at a developer or production database.
# Passwords and bearer tokens are read only into process memory and are never
# written to files or printed.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Net.Http

if (-not $IUnderstandDisposableOnly) {
    throw 'SAFETY_GATE: pass -IUnderstandDisposableOnly explicitly for a disposable lane.'
}
if ($IdentityDatabase -notmatch '^bm_slicea_staging_identity_[0-9a-f]{12}$' -or
    $BuildingDatabase -notmatch '^bm_slicea_staging_building_[0-9a-f]{12}$') {
    throw 'SAFETY_GATE: database names must be current run-scoped bm_slicea_staging_* databases.'
}
if ($BaseUrl -notmatch '^https://localhost:[0-9]+$') {
    throw 'SAFETY_GATE: fixture bootstrap only accepts the local HTTPS staging host.'
}

$apiBase = $BaseUrl.TrimEnd('/')
$runKey = $IdentityDatabase.Substring('bm_slicea_staging_identity_'.Length)
$stamp = Get-Date
$identityIds = @{}
$identityPasswords = @{}
$httpHandler = $null
$httpClient = $null
$adminToken = $null

function Read-SecretText([string]$Prompt) {
    $secure = Read-Host $Prompt -AsSecureString
    $ptr = [IntPtr]::Zero
    try {
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    }
    finally {
        if ($ptr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        }
        $secure = $null
    }
}

function Get-PasswordGaps([string]$Candidate) {
    $gaps = @()
    if ($Candidate.Length -lt 16) { $gaps += 'minimum 16 characters' }
    if ($Candidate -cnotmatch '[A-Z]') { $gaps += 'uppercase' }
    if ($Candidate -cnotmatch '[a-z]') { $gaps += 'lowercase' }
    if ($Candidate -notmatch '[0-9]') { $gaps += 'digit' }
    if ($Candidate -notmatch '[^A-Za-z0-9]') { $gaps += 'symbol' }
    return $gaps
}

function Unwrap-ApiData($Payload) {
    if ($null -eq $Payload) { throw 'API returned an empty payload.' }
    if ($null -ne $Payload.PSObject.Properties['data']) { return $Payload.data }
    if ($null -ne $Payload.PSObject.Properties['result']) { return $Payload.result }
    return $Payload
}

function Get-PasswordGrantToken([string]$UserName, [string]$Password) {
    $request = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::Post, ($apiBase + '/connect/token'))
    try {
        $request.Headers.Accept.ParseAdd('application/json')
        $formValues = [System.Collections.Generic.List[System.Collections.Generic.KeyValuePair[string,string]]]::new()
        foreach ($entry in @(
            [System.Collections.Generic.KeyValuePair[string,string]]::new('grant_type', 'password'),
            [System.Collections.Generic.KeyValuePair[string,string]]::new('client_id', 'NgocTrangHouseManagementSystem_App'),
            [System.Collections.Generic.KeyValuePair[string,string]]::new('username', $UserName),
            [System.Collections.Generic.KeyValuePair[string,string]]::new('password', $Password),
            [System.Collections.Generic.KeyValuePair[string,string]]::new('scope', 'openid profile email roles NgocTrangHouseManagementSystem')
        )) { $formValues.Add($entry) }
        $request.Content = [System.Net.Http.FormUrlEncodedContent]::new($formValues)
        $response = $httpClient.SendAsync($request).GetAwaiter().GetResult()
        try {
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
                throw 'Password grant was denied. Response body was not printed.'
            }
            $token = (ConvertFrom-Json -InputObject $text).access_token
            if ([string]::IsNullOrWhiteSpace([string]$token) -or $token.Split('.').Count -ne 3) {
                throw 'Password grant returned an invalid bearer token.'
            }
            return [string]$token
        }
        finally { $response.Dispose() }
    }
    finally { $request.Dispose() }
}

function Invoke-IdentityApi([string]$Method, [string]$Path, $Body = $null) {
    $request = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($Method), ($apiBase + $Path))
    try {
        $request.Headers.Accept.ParseAdd('application/json')
        $request.Headers.Authorization =
            [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $adminToken)
        if ($null -ne $Body) {
            $json = ConvertTo-Json -InputObject $Body -Depth 8 -Compress
            $request.Content = [System.Net.Http.StringContent]::new(
                $json, [Text.Encoding]::UTF8, 'application/json')
            $json = $null
        }
        $response = $httpClient.SendAsync($request).GetAwaiter().GetResult()
        try {
            $status = [int]$response.StatusCode
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            if ($status -lt 200 -or $status -ge 300) {
                throw "Identity API denied $Method $Path with HTTP $status. Response body was not printed."
            }
            if ([string]::IsNullOrWhiteSpace($text)) { throw "Identity API returned no data for $Method $Path." }
            return Unwrap-ApiData (ConvertFrom-Json -InputObject $text)
        }
        finally { $response.Dispose() }
    }
    finally { $request.Dispose() }
}

function Invoke-Db([string]$Database, [string]$Sql) {
    $output = @($Sql | & docker exec -i $Container psql -U postgres -d $Database -v ON_ERROR_STOP=1 -t -A)
    if ($LASTEXITCODE -ne 0) { throw "psql failed for disposable database $Database." }
    return (($output | ForEach-Object { [string]$_ }) -join "`n")
}

function Assert-DisposableDatabase([string]$Database) {
    $exists = (& docker exec $Container psql -U postgres -d postgres -t -A -v ON_ERROR_STOP=1 `
        -c ("SELECT 1 FROM pg_database WHERE datname = '{0}'" -f $Database)).Trim()
    if ($LASTEXITCODE -ne 0 -or $exists -ne '1') {
        throw "Database $Database does not exist in the selected PostgreSQL container."
    }
}

function Find-Role([string]$Name) {
    $payload = Invoke-IdentityApi 'GET' '/api/identity/roles?maxResultCount=1000'
    return @($payload.items | Where-Object { [string]$_.name -ceq $Name })
}

function Ensure-Role([string]$Name) {
    $matches = @(Find-Role $Name)
    if ($matches.Count -gt 1) { throw "Duplicate Identity role $Name." }
    if ($matches.Count -eq 1) {
        if ([bool]$matches[0].isDefault -or [bool]$matches[0].isPublic) {
            throw "Unsafe existing Identity role $Name is default/public."
        }
        return $matches[0]
    }
    $created = Invoke-IdentityApi 'POST' '/api/identity/roles' @{
        name = $Name; isDefault = $false; isPublic = $false
    }
    if ([string]$created.name -cne $Name) { throw "Role creation mismatch for $Name." }
    return $created
}

function New-Actor([string]$UserName, [string]$RoleName, [string]$Label) {
    $password = $null
    $passwordEnvName = "P43_MOBILE_$($Label.ToUpperInvariant())_PASSWORD"
    try {
        $password = [Environment]::GetEnvironmentVariable($passwordEnvName, 'Process')
        if ([string]::IsNullOrWhiteSpace($password)) {
            do {
                $password = Read-SecretText ("Password for disposable {0} ({1}, hidden)" -f $Label, $UserName)
                $gaps = @(Get-PasswordGaps $password)
                if ($gaps.Count -gt 0) {
                    Write-Warning ("{0} password missing: {1}. Re-enter it." -f $Label, ($gaps -join ', '))
                    $password = $null
                }
            } while ($gaps.Count -gt 0)
        }
        else {
            $gaps = @(Get-PasswordGaps $password)
            if ($gaps.Count -gt 0) { throw "$passwordEnvName does not satisfy the Identity password policy." }
        }

        $created = Invoke-IdentityApi 'POST' '/api/identity/users' @{
            userName = $UserName
            name = $Label
            surname = 'Disposable'
            email = "$UserName@example.invalid"
            phoneNumber = ''
            password = $password
            isActive = $true
            lockoutEnabled = $true
            roleNames = @($RoleName)
        }
        $id = [string]$created.id
        if ($id -notmatch '^[0-9a-fA-F-]{36}$' -or [string]$created.userName -cne $UserName) {
            throw "Identity API returned an unexpected user for $Label."
        }
        $identityIds[$Label] = $id
        $identityPasswords[$Label] = $password
        Write-Host "$Label identity created for this disposable run." -ForegroundColor Green
    }
    finally {
        $password = $null
    }
}

function SqlQuote([string]$Value) {
    return "'" + $Value.Replace("'", "''") + "'"
}

try {
    Assert-DisposableDatabase $IdentityDatabase
    Assert-DisposableDatabase $BuildingDatabase

    $httpHandler = [System.Net.Http.HttpClientHandler]::new()
    $httpHandler.AllowAutoRedirect = $false
    $httpHandler.UseCookies = $false
    # Keep certificate validation enabled here as well as in Flutter. If the
    # local certificate is not trusted by Windows, stop and report TLS blocked;
    # never turn this bootstrap into a certificate-bypass path.
    $httpClient = [System.Net.Http.HttpClient]::new($httpHandler)
    $httpClient.Timeout = [TimeSpan]::FromSeconds(15)

    $adminToken = [Environment]::GetEnvironmentVariable('P43_MOBILE_ADMIN_TOKEN', 'Process')
    if ([string]::IsNullOrWhiteSpace($adminToken)) {
        $adminToken = Read-SecretText 'Disposable lane admin bearer token (hidden)'
    }
    if ([string]::IsNullOrWhiteSpace($adminToken)) { throw 'Admin bearer token is required.' }
    $adminToken = [regex]::Replace($adminToken.Trim(), '^\s*(Authorization\s*:\s*)?Bearer\s+', '', 'IgnoreCase')
    if ($adminToken.Split('.').Count -ne 3) { throw 'Admin token format is invalid.' }

    # Verify Identity management access before creating any fixture rows.
    $null = Invoke-IdentityApi 'GET' '/api/identity/users?maxResultCount=1'
    $ownerRole = Ensure-Role 'Owner'
    $staffRole = Ensure-Role 'Staff'
    $tenantRole = Ensure-Role 'Tenant'

    $ownerName = "owner-p43-$runKey"
    $staffName = "staff-p43-$runKey"
    $tenantName = "tenant-p43-$runKey"
    New-Actor $ownerName 'Owner' 'Owner'
    New-Actor $staffName 'Staff' 'Staff'
    New-Actor $tenantName 'Tenant' 'Tenant'

    $ownerId = $identityIds['Owner']
    $staffId = $identityIds['Staff']
    $tenantIdentityId = $identityIds['Tenant']
    $adminId = (Invoke-Db $IdentityDatabase 'SELECT "Id"::text FROM "AbpUsers" WHERE "UserName" = ''admin'' LIMIT 1;').Trim()
    if ($adminId -notmatch '^[0-9a-fA-F-]{36}$') { throw 'Could not resolve the disposable admin id.' }
    $grantTableExists = (Invoke-Db $BuildingDatabase @"
SELECT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'BuildingManagementOperatorBuildingGrants'
      AND c.relkind = 'r'
);
"@).Trim()
    if ($grantTableExists -ne 't') {
        throw 'Operator-building grant migration is not present in the disposable database; refusing an unscoped Owner/Staff smoke test.'
    }
    $tenantDomainId = [Guid]::NewGuid().ToString()
    $buildingId = [Guid]::NewGuid().ToString()
    $floorId = [Guid]::NewGuid().ToString()
    $roomId = [Guid]::NewGuid().ToString()
    $accountId = [Guid]::NewGuid().ToString()
    $accountUserId = [Guid]::NewGuid().ToString()
    $contractId = [Guid]::NewGuid().ToString()
    $contractTenantId = [Guid]::NewGuid().ToString()
    $ownerGrantId = [Guid]::NewGuid().ToString()
    $staffGrantId = [Guid]::NewGuid().ToString()
    $now = $stamp.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss.ffffff')
    $concurrency = [Guid]::NewGuid().ToString('N')
    $extra = '{}'
    $ownerRoleKey = [string]$ownerRole.name
    $staffRoleKey = [string]$staffRole.name
    if ([string]::IsNullOrWhiteSpace($ownerRoleKey) -or
        [string]::IsNullOrWhiteSpace($staffRoleKey)) {
        throw 'Identity API returned roles without stable names.'
    }

    # These are the minimum read/manage grants needed to render the operator
    # shell. No admin, payment, or financial permission is granted.
    $ownerPermissions = @(
        'BuildingManagement.Buildings.Read', 'BuildingManagement.Buildings.Manage',
        'BuildingManagement.Floors.Read', 'BuildingManagement.Rooms.Read',
        'BuildingManagement.Contracts.Read', 'BuildingManagement.Tenants.Read'
    )
    $staffPermissions = @(
        'BuildingManagement.Buildings.Read', 'BuildingManagement.Floors.Read',
        'BuildingManagement.Rooms.Read', 'BuildingManagement.Contracts.Read',
        'BuildingManagement.Tenants.Read'
    )

    # ABP role permission grants use the role NAME as ProviderKey, not the
    # role UUID. The API-created users inherit these grants through AbpRoles.
    $permissionRows = @()
    foreach ($permission in $ownerPermissions) {
        $permissionRows += "(gen_random_uuid(), $(SqlQuote $permission), 'R', $(SqlQuote $ownerRoleKey), NULL)"
    }
    foreach ($permission in $staffPermissions) {
        $permissionRows += "(gen_random_uuid(), $(SqlQuote $permission), 'R', $(SqlQuote $staffRoleKey), NULL)"
    }

    $identitySql = @"
BEGIN;
INSERT INTO "AbpPermissionGrants" ("Id", "Name", "ProviderName", "ProviderKey", "TenantId") VALUES
$($permissionRows -join ",`n");
COMMIT;
"@
    $null = Invoke-Db $IdentityDatabase $identitySql

    $sql = @"
BEGIN;
INSERT INTO "Buildings" ("Id", "Name", "Address", "Description", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$buildingId', 'P43 Mobile Fixture $runKey', 'Synthetic address $runKey', 'Disposable smoke fixture', '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementOperatorBuildingGrants" ("Id", "OperatorUserId", "BuildingId", "GrantedByUserId", "GrantedAtUtc", "ExpiresAtUtc", "RevokedAtUtc", "RevokedByUserId", "RevisionNumber", "ExtraProperties", "ConcurrencyStamp")
VALUES ('$ownerGrantId', '$ownerId', '$buildingId', '$adminId', '$now+00', NULL, NULL, NULL, 1, '$extra', '$concurrency'),
       ('$staffGrantId', '$staffId', '$buildingId', '$adminId', '$now+00', NULL, NULL, NULL, 1, '$extra', '$concurrency');
INSERT INTO "BuildingManagementFloors" ("Id", "BuildingId", "FloorNumber", "Name", "Description", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$floorId', '$buildingId', 1, 'Fixture Floor', 'Disposable smoke fixture', '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementRooms" ("Id", "FloorId", "RoomNumber", "Name", "Area", "Capacity", "Status", "Description", "RoomType", "Direction", "LocationNote", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$roomId', '$floorId', 'F-101', 'Fixture Room', 24.00, 2, 2, 'Disposable smoke fixture', 'Standard', 3, 'Synthetic fixture location', '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementTenants" ("Id", "FullName", "PhoneNumber", "Email", "DateOfBirth", "Gender", "IdentityType", "IdentityNumber", "PermanentAddress", "EmergencyContactName", "EmergencyContactPhone", "Notes", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$tenantDomainId', 'Synthetic Tenant $runKey', '090000$($runKey.Replace('-', '').Substring(0, 6))', 'tenant-domain-$runKey@example.invalid', NULL, 3, 1, 'SYNTH-$($runKey.Replace('-', ''))', NULL, NULL, NULL, 'Disposable smoke fixture', '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementRentalAccounts" ("Id", "AccountNumber", "DisplayName", "IsActive", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$accountId', 'ACC-MOBILE-$($runKey.Replace('-', ''))', 'Disposable Tenant Account $runKey', TRUE, '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementRentalAccountUsers" ("Id", "RentalAccountId", "IdentityUserId", "TenantId", "AccessRole", "IsActive", "RevokedAt", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$accountUserId', '$accountId', '$tenantIdentityId', '$tenantDomainId', 1, TRUE, NULL, '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
INSERT INTO "BuildingManagementContracts" ("Id", "ContractNumber", "RoomId", "RentalAccountId", "StartDate", "EndDate", "ActualEndedAt", "EndReason", "MonthlyRent", "DepositAmount", "Status", "Notes", "ExtraProperties", "ConcurrencyStamp", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime", "RenewedFromContractId")
VALUES ('$contractId', 'CON-MOBILE-$($runKey.Replace('-', ''))', '$roomId', '$accountId', CURRENT_DATE, NULL, NULL, NULL, 5000000, 5000000, 2, 'Disposable smoke fixture', '$extra', '$concurrency', '$now', NULL, NULL, NULL, FALSE, NULL, NULL, NULL);
INSERT INTO "BuildingManagementContractTenants" ("Id", "ContractId", "TenantId", "Role", "CreationTime", "CreatorId", "LastModificationTime", "LastModifierId", "IsDeleted", "DeleterId", "DeletionTime")
VALUES ('$contractTenantId', '$contractId', '$tenantDomainId', 1, '$now', NULL, NULL, NULL, FALSE, NULL, NULL);
COMMIT;
"@
    $null = Invoke-Db $BuildingDatabase $sql

    $counts = Invoke-Db $BuildingDatabase @"
SELECT 'building=' || COUNT(*) FROM "Buildings" WHERE "Id" = '$buildingId';
SELECT 'floor=' || COUNT(*) FROM "BuildingManagementFloors" WHERE "Id" = '$floorId' AND "BuildingId" = '$buildingId';
SELECT 'room=' || COUNT(*) FROM "BuildingManagementRooms" WHERE "Id" = '$roomId' AND "FloorId" = '$floorId';
SELECT 'tenant=' || COUNT(*) FROM "BuildingManagementTenants" WHERE "Id" = '$tenantDomainId';
SELECT 'account=' || COUNT(*) FROM "BuildingManagementRentalAccounts" WHERE "Id" = '$accountId' AND "IsActive";
SELECT 'accountUser=' || COUNT(*) FROM "BuildingManagementRentalAccountUsers" WHERE "Id" = '$accountUserId' AND "IdentityUserId" = '$tenantIdentityId' AND "IsActive";
SELECT 'contract=' || COUNT(*) FROM "BuildingManagementContracts" WHERE "Id" = '$contractId' AND "RentalAccountId" = '$accountId' AND "Status" = 2;
SELECT 'contractTenant=' || COUNT(*) FROM "BuildingManagementContractTenants" WHERE "Id" = '$contractTenantId' AND "ContractId" = '$contractId' AND "TenantId" = '$tenantDomainId';
"@
    $expected = @('building=1','floor=1','room=1','tenant=1','account=1','accountUser=1','contract=1','contractTenant=1')
    $actual = @($counts -split "`r?`n" | Where-Object { $_ })
    if ((Compare-Object $expected $actual)) { throw 'Fixture verification failed; graph was not fully created.' }

    Write-Host ''
    Write-Host 'MOBILE_FIXTURE_READY: disposable Owner/Staff/Tenant identities and RentalAccount graph created.' -ForegroundColor Green
    Write-Host "Owner username:  $ownerName"
    Write-Host "Staff username:  $staffName"
    Write-Host "Tenant username: $tenantName"
    Write-Host 'Passwords remain only in this PowerShell process. Do not put them in logs or chat.' -ForegroundColor Yellow
    Write-Host 'Use the Tenant identity token for GET /api/mobile/rental-account/me; admin is not a tenant smoke-test result.'
}
finally {
    $adminToken = $null
    foreach ($label in 'OWNER', 'STAFF', 'TENANT') {
        [Environment]::SetEnvironmentVariable("P43_MOBILE_${label}_PASSWORD", $null, 'Process')
    }
    $identityPasswords.Clear()
    if ($httpClient) { $httpClient.Dispose() }
    if ($httpHandler) { $httpHandler.Dispose() }
}
