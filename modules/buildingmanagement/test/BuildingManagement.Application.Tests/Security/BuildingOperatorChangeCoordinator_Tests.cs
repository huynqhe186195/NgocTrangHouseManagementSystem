using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using BuildingManagement.Security;
using Xunit;
using Volo.Abp.Authorization;
using Volo.Abp.Validation;

namespace BuildingManagement.Security;

public sealed class BuildingOperatorChangeCoordinator_Tests
{
    private static readonly DateTime Now =
        new(2026, 11, 28, 12, 0, 0, DateTimeKind.Utc);

    [Fact]
    public async Task ASSIGN01_Invalid_Expiry_Is_Rejected_Before_Preflight_And_Writer()
    {
        var fixture = Valid();
        var coordinator = fixture.Create();

        await Assert.ThrowsAsync<AbpValidationException>(() =>
            coordinator.AssignAsync(fixture.Building, fixture.Recipient, null));

        Assert.Equal(0, fixture.Issuer.Calls);
        Assert.Equal(0, fixture.Writer.AssignCalls);
    }

    [Theory]
    [InlineData(DateTimeKind.Unspecified)]
    [InlineData(DateTimeKind.Local)]
    public async Task ASSIGN02_NonUtc_Expiry_Is_Rejected_Before_Preflight_And_Writer(
        DateTimeKind kind)
    {
        var fixture = Valid();
        var coordinator = fixture.Create();
        var expiry = DateTime.SpecifyKind(Now.AddDays(30), kind);

        await Assert.ThrowsAsync<AbpValidationException>(() =>
            coordinator.AssignAsync(fixture.Building, fixture.Recipient, expiry));

        Assert.Equal(0, fixture.Issuer.Calls);
        Assert.Equal(0, fixture.Writer.AssignCalls);
    }

    [Theory]
    [InlineData(-1)]
    [InlineData(0)]
    [InlineData(365)]
    public async Task ASSIGN03_Expiry_Boundaries_Are_Validated(
        int daysFromNow)
    {
        var fixture = Valid();
        var coordinator = fixture.Create();
        var expiry = Now.AddDays(daysFromNow);

        if (daysFromNow is 365)
        {
            var id = await coordinator.AssignAsync(
                fixture.Building, fixture.Recipient, expiry);
            Assert.Equal(fixture.Writer.GrantId, id);
            Assert.Equal(1, fixture.Writer.AssignCalls);
            return;
        }

        await Assert.ThrowsAsync<AbpValidationException>(() =>
            coordinator.AssignAsync(fixture.Building, fixture.Recipient, expiry));
        Assert.Equal(0, fixture.Writer.AssignCalls);
    }

    [Fact]
    public async Task ASSIGN04_Expiry_One_Tick_Beyond_Maximum_Is_Rejected()
    {
        var fixture = Valid();
        var coordinator = fixture.Create();

        await Assert.ThrowsAsync<AbpValidationException>(() =>
            coordinator.AssignAsync(fixture.Building, fixture.Recipient,
                Now.AddDays(365).AddTicks(1)));

        Assert.Equal(0, fixture.Writer.AssignCalls);
    }

    [Fact]
    public async Task REVOKE01_Invalid_Revision_Is_Rejected_Before_Preflight_And_Writer()
    {
        var fixture = Valid();
        var coordinator = fixture.Create();

        await Assert.ThrowsAsync<AbpAuthorizationException>(() =>
            coordinator.RevokeAsync(fixture.Building, fixture.Recipient, 0));

        Assert.Equal(0, fixture.Issuer.Calls);
        Assert.Equal(0, fixture.Writer.RevokeCalls);
    }

    private static Fixture Valid()
    {
        var issuerId = Guid.NewGuid();
        var recipientId = Guid.NewGuid();
        var buildingId = Guid.NewGuid();
        var issuer = new FakeIssuer
        {
            Value = new BuildingOperatorChangeIssuer(issuerId, true)
        };
        var accounts = new FakeAccounts();
        var resources = new FakeResources
        {
            Value = new BuildingBusinessResolvedScope(buildingId, buildingId)
        };
        var grants = new FakeGrants(buildingId);
        var preflight = new BuildingOperatorChangeDesignGate(
            issuer, accounts, resources, grants);
        var writer = new FakeWriter();
        return new Fixture(issuerId, recipientId, buildingId, issuer, writer,
            preflight);
    }

    private sealed record Fixture(
        Guid IssuerId,
        Guid Recipient,
        Guid Building,
        FakeIssuer Issuer,
        FakeWriter Writer,
        BuildingOperatorChangeDesignGate Preflight)
    {
        public BuildingOperatorChangeCoordinator Create()
            => new(Preflight, Issuer, Writer, new FixedTimeProvider(Now));
    }

    private sealed class FixedTimeProvider : TimeProvider
    {
        private readonly DateTimeOffset _now;
        public FixedTimeProvider(DateTime utcNow)
            => _now = new DateTimeOffset(utcNow);
        public override DateTimeOffset GetUtcNow() => _now;
    }

    private sealed class FakeIssuer : IBuildingOperatorChangeIssuerReader
    {
        public BuildingOperatorChangeIssuer? Value { get; init; }
        public int Calls { get; private set; }
        public Task<BuildingOperatorChangeIssuer?> ReadAsync(
            BuildingOperatorChangeKind change)
        {
            Calls++;
            return Task.FromResult(Value);
        }
    }

    private sealed class FakeAccounts : IBuildingOperatorActiveAccountReader
    {
        public Task<bool> IsActiveAsync(Guid userId) => Task.FromResult(true);
    }

    private sealed class FakeResources : IBuildingBusinessResourceScopeReader
    {
        public BuildingBusinessResolvedScope? Value { get; init; }
        public Task<BuildingBusinessResolvedScope?> ReadAsync(
            BuildingBusinessResourceKind kind, Guid resourceId)
            => Task.FromResult(Value);
    }

    private sealed class FakeGrants : IBuildingOperatorGrantReader
    {
        private readonly Guid _buildingId;
        public FakeGrants(Guid buildingId) => _buildingId = buildingId;
        public Task<IReadOnlyCollection<Guid>> GetActiveBuildingIdsAsync(Guid id)
            => Task.FromResult<IReadOnlyCollection<Guid>>(
                new[] { _buildingId });
    }

    private sealed class FakeWriter : IBuildingOperatorGrantMutationWriter
    {
        public Guid GrantId { get; } = Guid.NewGuid();
        public int AssignCalls { get; private set; }
        public int RevokeCalls { get; private set; }

        public Task<Guid> AssignAtomicallyAsync(
            Guid trustedIssuerId, Guid recipientUserId, Guid buildingId,
            DateTime? expiresAtUtc)
        {
            AssignCalls++;
            return Task.FromResult(GrantId);
        }

        public Task RevokeAtomicallyAsync(
            Guid trustedIssuerId, Guid recipientUserId, Guid buildingId,
            int expectedRevision)
        {
            RevokeCalls++;
            return Task.CompletedTask;
        }
    }
}
