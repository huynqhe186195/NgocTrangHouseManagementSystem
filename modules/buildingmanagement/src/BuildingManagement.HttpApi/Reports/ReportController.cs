using System;
using System.Threading.Tasks;
using BuildingManagement.Reports;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace BuildingManagement.HttpApi.Reports;

[ApiController]
[Authorize]
[Route("api/reports")]
public sealed class ReportController : ControllerBase
{
    private readonly IReportAppService _service;

    public ReportController(IReportAppService service)
    {
        _service = service;
    }

    [HttpGet("occupancy")]
    public Task<OccupancyReportDto> GetOccupancyAsync(
        [FromQuery] DateOnly from,
        [FromQuery] DateOnly to)
        => _service.GetOccupancyAsync(from, to);

    [HttpGet("contract-status")]
    public Task<ContractStatusReportDto> GetContractStatusAsync(
        [FromQuery] DateOnly from,
        [FromQuery] DateOnly to)
        => _service.GetContractStatusAsync(from, to);
}
