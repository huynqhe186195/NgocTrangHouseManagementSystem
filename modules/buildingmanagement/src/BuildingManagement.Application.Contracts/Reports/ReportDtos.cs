using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Volo.Abp.Application.Services;

namespace BuildingManagement.Reports;

public sealed class BuildingOccupancyReportDto
{
    public Guid BuildingId { get; init; }
    public string BuildingName { get; init; } = string.Empty;
    public DateOnly From { get; init; }
    public DateOnly To { get; init; }
    public int TotalRooms { get; init; }
    public int OccupiedRooms { get; init; }
    public int VacantRooms { get; init; }
    public int ActiveContracts { get; init; }
    public int SignedContracts { get; init; }
    public int EndedContracts { get; init; }
    public int CancelledContracts { get; init; }
}

public sealed class OccupancyReportDto
{
    public string TimeZone { get; init; } = "Asia/Ho_Chi_Minh";
    public DateOnly From { get; init; }
    public DateOnly To { get; init; }
    public IReadOnlyList<BuildingOccupancyReportDto> Buildings { get; init; } = Array.Empty<BuildingOccupancyReportDto>();
}

public sealed class ContractStatusCountDto
{
    public string Status { get; init; } = string.Empty;
    public int Count { get; init; }
}

public sealed class BuildingContractStatusReportDto
{
    public Guid BuildingId { get; init; }
    public string BuildingName { get; init; } = string.Empty;
    public DateOnly From { get; init; }
    public DateOnly To { get; init; }
    public int TotalContracts { get; init; }
    public IReadOnlyList<ContractStatusCountDto> Counts { get; init; } = Array.Empty<ContractStatusCountDto>();
}

public sealed class ContractStatusReportDto
{
    public string TimeZone { get; init; } = "Asia/Ho_Chi_Minh";
    public DateOnly From { get; init; }
    public DateOnly To { get; init; }
    public IReadOnlyList<BuildingContractStatusReportDto> Buildings { get; init; } = Array.Empty<BuildingContractStatusReportDto>();
}

public interface IReportAppService : IApplicationService
{
    Task<OccupancyReportDto> GetOccupancyAsync(DateOnly from, DateOnly to);
    Task<ContractStatusReportDto> GetContractStatusAsync(DateOnly from, DateOnly to);
}
