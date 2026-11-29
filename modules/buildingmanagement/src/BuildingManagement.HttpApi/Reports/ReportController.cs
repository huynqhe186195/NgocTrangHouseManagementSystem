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
    public async Task<OccupancyReportDto> GetOccupancyAsync(
        [FromQuery] DateOnly from,
        [FromQuery] DateOnly to)
    {
        Response.Headers["Cache-Control"] = "no-store, private";
        return await _service.GetOccupancyAsync(from, to);
    }

    [HttpGet("contract-status")]
    public async Task<ContractStatusReportDto> GetContractStatusAsync(
        [FromQuery] DateOnly from,
        [FromQuery] DateOnly to)
    {
        Response.Headers["Cache-Control"] = "no-store, private";
        return await _service.GetContractStatusAsync(from, to);
    }
}
