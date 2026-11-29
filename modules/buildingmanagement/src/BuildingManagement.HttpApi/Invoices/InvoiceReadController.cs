using System;
using System.Threading.Tasks;
using BuildingManagement.Invoices;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace BuildingManagement.HttpApi.Invoices;

[ApiController]
[Authorize]
[Route("api/invoices")]
public sealed class InvoiceReadController : ControllerBase
{
    private readonly IInvoiceReadAppService _service;

    public InvoiceReadController(IInvoiceReadAppService service)
    {
        _service = service;
    }

    [HttpGet]
    public async Task<InvoiceReadPageDto> GetListAsync(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        Response.Headers["Cache-Control"] = "no-store, private";
        return await _service.GetListAsync(page, pageSize);
    }

    [HttpGet("{id:guid}")]
    public async Task<InvoiceReadDto> GetAsync(Guid id)
    {
        Response.Headers["Cache-Control"] = "no-store, private";
        return await _service.GetAsync(id);
    }
}
