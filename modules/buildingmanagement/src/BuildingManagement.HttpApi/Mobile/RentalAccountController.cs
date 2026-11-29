using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using BuildingManagement.Mobile;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Volo.Abp;
using Volo.Abp.Authorization;

namespace BuildingManagement.HttpApi.Mobile;

[ApiController]
[Authorize]
[Route("api/mobile/rental-account")]
public sealed class RentalAccountController : ControllerBase
{
    private readonly IMobileTenantAppService _service;

    public RentalAccountController(IMobileTenantAppService service)
    {
        _service = service;
    }

    [HttpGet]
    public Task<List<TenantMobileAccountSummaryDto>> GetAccountsAsync()
        => _service.GetAccountsAsync();

    [HttpGet("{accountId:guid}")]
    public async Task<IActionResult> GetAccountAsync(Guid accountId)
    {
        try
        {
            return Ok(await _service.GetAccountAsync(accountId));
        }
        catch (AbpAuthorizationException)
        {
            // Return a protocol-level denial directly. Redirecting through
            // ABP's browser error page can fail in isolated host output dirs
            // that do not contain the bundled UI assets.
            Response.Headers["Cache-Control"] = "no-store, private";
            return StatusCode(StatusCodes.Status403Forbidden);
        }
    }

    [HttpGet("me")]
    public async Task<IActionResult> GetMeAsync()
    {
        try
        {
            return Ok(await _service.GetMeAsync());
        }
        catch (BusinessException ex) when (ex.Code ==
            "BuildingManagement:Tenant:AccountSelectionRequired")
        {
            Response.Headers["Cache-Control"] = "no-store, private";
            return BadRequest(new
            {
                code = ex.Code,
                message = "Chọn một tài khoản thuê trước khi xem thông tin chi tiết."
            });
        }
        catch (AbpAuthorizationException)
        {
            Response.Headers["Cache-Control"] = "no-store, private";
            return StatusCode(StatusCodes.Status403Forbidden);
        }
    }
}
