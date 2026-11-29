using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading.Tasks;
using Xunit;

namespace BuildingManagement.Security;

public sealed class Phase3ReadContract_Tests
{
    [Fact]
    public void PHASE3_01_Invoice_And_Report_Permissions_Are_Separate()
    {
        var declared = BuildingManagement.Permissions.BuildingManagementPermissions.GetAll();

        Assert.Contains(BuildingManagement.Permissions.BuildingManagementPermissions.Invoices.Read, declared);
        Assert.Contains(BuildingManagement.Permissions.BuildingManagementPermissions.Reports.Read, declared);
        Assert.NotEqual(
            BuildingManagement.Permissions.BuildingManagementPermissions.Invoices.Read,
            BuildingManagement.Permissions.BuildingManagementPermissions.Reports.Read);
    }

    [Theory]
    [InlineData(BuildingBusinessCapability.ReadInvoice)]
    [InlineData(BuildingBusinessCapability.ReadReport)]
    public async Task PHASE3_02_New_Capabilities_Use_Real_Principal_And_Grant_Gates(
        BuildingBusinessCapability capability)
    {
        var f = Fixture.Create();
        var policy = new BuildingCrudAccessPolicy(
            f.Principal, f.Account, f.Grants, f.Resources);

        f.Account.Active = false;
        await Assert.ThrowsAsync<Volo.Abp.Authorization.AbpAuthorizationException>(
            () => policy.GetAuthorizedBuildingIdsAsync(capability));
        Assert.Equal(0, f.Grants.Calls);

        f.Account.Active = true;
        f.Principal.Allowed = true;
        f.Grants.Ids = new[] { f.Building };
        var ids = await policy.GetAuthorizedBuildingIdsAsync(capability);
        Assert.Equal(new[] { f.Building }, ids);
    }

    [Fact]
    public void PHASE3_03_Invoice_DTO_Does_Not_Expose_Archive_Or_Payment_Data()
    {
        var names = typeof(BuildingManagement.Invoices.InvoiceReadDto)
            .GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Select(x => x.Name)
            .ToArray();

        Assert.DoesNotContain("FinancialTermsJson", names);
        Assert.DoesNotContain("FinancialTermsSha256", names);
        Assert.DoesNotContain("EvidenceSha256", names);
        Assert.DoesNotContain("IssuedByUserId", names);
        Assert.DoesNotContain("PaymentId", names);
        Assert.DoesNotContain("TenantName", names);
    }

    [Fact]
    public void PHASE3_04_Report_DTO_Does_Not_Expose_Money_Payment_Or_PII()
    {
        var all = typeof(BuildingManagement.Reports.OccupancyReportDto)
            .GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Select(x => x.Name)
            .Concat(typeof(BuildingManagement.Reports.BuildingOccupancyReportDto)
                .GetProperties(BindingFlags.Public | BindingFlags.Instance)
                .Select(x => x.Name));

        Assert.DoesNotContain("Amount", all);
        Assert.DoesNotContain("PaymentId", all);
        Assert.DoesNotContain("TenantName", all);
        Assert.DoesNotContain("BankReference", all);
    }

    private sealed class Fixture
    {
        public Guid Building { get; } = Guid.NewGuid();
        public FakePrincipal Principal { get; } = new();
        public FakeAccount Account { get; } = new();
        public FakeGrants Grants { get; } = new();
        public FakeResources Resources { get; } = new();

        public static Fixture Create()
        {
            var f = new Fixture();
            f.Principal.Actor = Guid.NewGuid();
            f.Principal.Allowed = true;
            f.Grants.Ids = new[] { f.Building };
            f.Resources.Scope = new BuildingBusinessResolvedScope(
                Guid.NewGuid(), f.Building);
            return f;
        }
    }

    private sealed class FakePrincipal : IBuildingBusinessPrincipalReader
    {
        public Guid? Actor { get; set; }
        public bool Allowed { get; set; }
        public Task<BuildingBusinessPrincipal?> ReadAsync(
            BuildingBusinessCapability capability)
            => Task.FromResult(Actor.HasValue
                ? new BuildingBusinessPrincipal(Actor.Value, Allowed)
                : null);
    }

    private sealed class FakeAccount : IBuildingOperatorActiveAccountReader
    {
        public bool Active { get; set; }
        public Task<bool> IsActiveAsync(Guid operatorId)
            => Task.FromResult(Active);
    }

    private sealed class FakeGrants : IBuildingOperatorGrantReader
    {
        public Guid[]? Ids { get; set; }
        public int Calls { get; private set; }
        public Task<IReadOnlyCollection<Guid>> GetActiveBuildingIdsAsync(Guid operatorId)
        {
            Calls++;
            return Task.FromResult<IReadOnlyCollection<Guid>>(
                Ids ?? Array.Empty<Guid>());
        }
    }

    private sealed class FakeResources : IBuildingBusinessResourceScopeReader
    {
        public BuildingBusinessResolvedScope? Scope { get; set; }
        public Task<BuildingBusinessResolvedScope?> ReadAsync(
            BuildingBusinessResourceKind kind, Guid resourceId)
            => Task.FromResult(Scope);
    }
}
