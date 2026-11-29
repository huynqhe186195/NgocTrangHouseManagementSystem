using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using BuildingManagement.Buildings;
using BuildingManagement.Contracts;
using BuildingManagement.Floors;
using BuildingManagement.Rooms;
using BuildingManagement.Security;
using Volo.Abp;
using Volo.Abp.Application.Services;
using Volo.Abp.Authorization;
using Volo.Abp.Domain.Repositories;
using Volo.Abp.Linq;
using Volo.Abp.Validation;

namespace BuildingManagement.Reports;

/// <summary>
/// GET-only occupancy and contract-status aggregate. It never reads invoice,
/// payment, meter, bank or tenant PII tables.
/// </summary>
[RemoteService(IsEnabled = false)]
public class ReportAppService : ApplicationService, IReportAppService
{
    private const string VietnamTimeZone = "Asia/Ho_Chi_Minh";
    private readonly IRepository<Building, Guid> _buildings;
    private readonly IRepository<Floor, Guid> _floors;
    private readonly IRepository<Room, Guid> _rooms;
    private readonly IRepository<Contract, Guid> _contracts;
    private readonly IBuildingCrudAccessPolicy _access;
    private readonly IAsyncQueryableExecuter _queryExecuter;

    public ReportAppService(
        IRepository<Building, Guid> buildings,
        IRepository<Floor, Guid> floors,
        IRepository<Room, Guid> rooms,
        IRepository<Contract, Guid> contracts,
        IBuildingCrudAccessPolicy access,
        IAsyncQueryableExecuter queryExecuter)
    {
        _buildings = buildings;
        _floors = floors;
        _rooms = rooms;
        _contracts = contracts;
        _access = access;
        _queryExecuter = queryExecuter;
    }

    public async Task<OccupancyReportDto> GetOccupancyAsync(
        DateOnly from, DateOnly to)
    {
        ValidatePeriod(from, to);
        var authorized = await _access.GetAuthorizedBuildingIdsAsync(
            BuildingBusinessCapability.ReadReport);

        var buildings = await _buildings.GetQueryableAsync();
        var floors = await _floors.GetQueryableAsync();
        var rooms = await _rooms.GetQueryableAsync();
        var contracts = await _contracts.GetQueryableAsync();
        var start = LocalBoundary(from);
        var end = LocalBoundary(to);
        var startUtc = VietnamUtcBoundary(from);
        var buildingRows = await _queryExecuter.ToListAsync(
            from building in buildings
            where authorized.Contains(building.Id) && !building.IsDeleted
            select building);

        var roomRows = await _queryExecuter.ToListAsync(
            from room in rooms
            join floor in floors on room.FloorId equals floor.Id
            where authorized.Contains(floor.BuildingId)
                && !room.IsDeleted && !floor.IsDeleted
            select new RoomRow(room, floor));

        // A contract participates when its occupancy interval intersects the
        // half-open local period [from,to). ActualEndedAt takes precedence over
        // EndDate; null means the contract remains open-ended.
        var contractRows = await _queryExecuter.ToListAsync(
            from contract in contracts
            join room in rooms on contract.RoomId equals room.Id
            join floor in floors on room.FloorId equals floor.Id
            where authorized.Contains(floor.BuildingId)
                && !contract.IsDeleted && !room.IsDeleted && !floor.IsDeleted
                && contract.StartDate < end
                && ((!contract.ActualEndedAt.HasValue &&
                     (!contract.EndDate.HasValue || contract.EndDate >= start)) ||
                    (contract.ActualEndedAt.HasValue &&
                     contract.ActualEndedAt >= startUtc))
            select new ContractRow(contract, floor.BuildingId));

        var result = buildingRows.Select(building =>
        {
            var buildingRooms = roomRows.Where(x =>
                x.Floor.BuildingId == building.Id).ToArray();
            var buildingContracts = contractRows.Where(x =>
                x.BuildingId == building.Id).ToArray();
            var occupied = buildingContracts
                .Where(x => x.Contract.Status == ContractStatus.Active)
                .Select(x => x.Contract.RoomId)
                .Distinct().Count();
            return new BuildingOccupancyReportDto
            {
                BuildingId = building.Id,
                BuildingName = building.Name,
                From = from,
                To = to,
                TotalRooms = buildingRooms.Length,
                OccupiedRooms = occupied,
                VacantRooms = Math.Max(0, buildingRooms.Length - occupied),
                ActiveContracts = buildingContracts.Count(x =>
                    x.Contract.Status == ContractStatus.Active),
                SignedContracts = buildingContracts.Count(x =>
                    x.Contract.Status == ContractStatus.Signed),
                EndedContracts = buildingContracts.Count(x =>
                    x.Contract.Status == ContractStatus.Ended),
                CancelledContracts = buildingContracts.Count(x =>
                    x.Contract.Status == ContractStatus.Cancelled)
            };
        }).OrderBy(x => x.BuildingName).ToArray();

        return new OccupancyReportDto
        {
            TimeZone = VietnamTimeZone,
            From = from,
            To = to,
            Buildings = result
        };
    }

    public async Task<ContractStatusReportDto> GetContractStatusAsync(
        DateOnly from, DateOnly to)
    {
        ValidatePeriod(from, to);
        var authorized = await _access.GetAuthorizedBuildingIdsAsync(
            BuildingBusinessCapability.ReadReport);
        var buildings = await _buildings.GetQueryableAsync();
        var rooms = await _rooms.GetQueryableAsync();
        var floors = await _floors.GetQueryableAsync();
        var contracts = await _contracts.GetQueryableAsync();
        var start = LocalBoundary(from);
        var end = LocalBoundary(to);
        var startUtc = VietnamUtcBoundary(from);
        var buildingRows = await _queryExecuter.ToListAsync(
            from building in buildings
            where authorized.Contains(building.Id) && !building.IsDeleted
            select building);
        var contractRows = await _queryExecuter.ToListAsync(
            from contract in contracts
            join room in rooms on contract.RoomId equals room.Id
            join floor in floors on room.FloorId equals floor.Id
            where authorized.Contains(floor.BuildingId)
                && !contract.IsDeleted && !room.IsDeleted && !floor.IsDeleted
                && contract.StartDate < end
                && ((!contract.ActualEndedAt.HasValue &&
                     (!contract.EndDate.HasValue || contract.EndDate >= start)) ||
                    (contract.ActualEndedAt.HasValue &&
                     contract.ActualEndedAt >= startUtc))
            select new ContractRow(contract, floor.BuildingId));

        var result = buildingRows.Select(building =>
        {
            var rows = contractRows.Where(x => x.BuildingId == building.Id).ToArray();
            return new BuildingContractStatusReportDto
            {
                BuildingId = building.Id,
                BuildingName = building.Name,
                From = from,
                To = to,
                TotalContracts = rows.Length,
                Counts = rows.GroupBy(x => x.Contract.Status)
                    .OrderBy(x => x.Key)
                    .Select(x => new ContractStatusCountDto
                    {
                        Status = x.Key.ToString(),
                        Count = x.Count()
                    }).ToArray()
            };
        }).OrderBy(x => x.BuildingName).ToArray();

        return new ContractStatusReportDto
        {
            TimeZone = VietnamTimeZone,
            From = from,
            To = to,
            Buildings = result
        };
    }

    private static void ValidatePeriod(DateOnly from, DateOnly to)
    {
        if (from == default || to == default || to <= from ||
            to.DayNumber - from.DayNumber > 366)
            throw new AbpValidationException(
                "Report period must be non-empty and no longer than 366 days.");
    }

    private static DateTime LocalBoundary(DateOnly value)
        => value.ToDateTime(TimeOnly.MinValue, DateTimeKind.Unspecified);

    private static DateTime VietnamUtcBoundary(DateOnly value)
        => DateTime.SpecifyKind(
            value.ToDateTime(TimeOnly.MinValue).AddHours(-7),
            DateTimeKind.Utc);

    private sealed record RoomRow(Room Room, Floor Floor);
    private sealed record ContractRow(Contract Contract, Guid BuildingId);
}
