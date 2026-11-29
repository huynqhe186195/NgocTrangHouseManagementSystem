using System;
using System.Collections.Generic;
using Volo.Abp.Application.Services;

namespace BuildingManagement.Invoices;

/// <summary>
/// GET-only projection of the approved issued-invoice ledger. It deliberately
/// excludes draft snapshots, financial-terms JSON, evidence hashes, meter data,
/// payment allocation and bank references.
/// </summary>
public sealed class InvoiceReadDto
{
    public Guid Id { get; init; }
    public string InvoiceNumber { get; init; } = string.Empty;
    public Guid ContractId { get; init; }
    public string ContractNumber { get; init; } = string.Empty;
    public Guid RoomId { get; init; }
    public string RoomNumber { get; init; } = string.Empty;
    public Guid FloorId { get; init; }
    public string FloorName { get; init; } = string.Empty;
    public Guid BuildingId { get; init; }
    public string BuildingName { get; init; } = string.Empty;
    public int BillingYear { get; init; }
    public int BillingMonth { get; init; }
    public DateTime IssuedAtUtc { get; init; }
    public DateOnly DueDate { get; init; }
    public decimal BaseAmount { get; init; }
    public decimal AuxiliaryAmount { get; init; }
    public decimal TotalAmount { get; init; }
    public string Status { get; init; } = "Issued";
}

public sealed class InvoiceReadPageDto
{
    public IReadOnlyList<InvoiceReadDto> Items { get; init; } = Array.Empty<InvoiceReadDto>();
    public int TotalCount { get; init; }
    public int Page { get; init; }
    public int PageSize { get; init; }
}

public interface IInvoiceReadAppService : IApplicationService
{
    System.Threading.Tasks.Task<InvoiceReadPageDto> GetListAsync(
        int page = 1, int pageSize = 50);

    System.Threading.Tasks.Task<InvoiceReadDto> GetAsync(Guid id);
}
