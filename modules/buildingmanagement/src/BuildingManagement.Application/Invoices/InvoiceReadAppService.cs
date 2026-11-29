using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using BuildingManagement.Buildings;
using BuildingManagement.Contracts;
using BuildingManagement.Floors;
using BuildingManagement.Rooms;
using BuildingManagement.Security;
using Volo.Abp;
using Volo.Abp.Application.Services;
using Volo.Abp.Authorization;
using Volo.Abp.Domain.Entities;
using Volo.Abp.Domain.Repositories;
using Volo.Abp.Linq;
using Volo.Abp.Validation;

namespace BuildingManagement.Invoices;

/// <summary>
/// Read-only operator projection over the immutable issued ledger. Drafts,
/// provisional candidates, evidence and payment records are intentionally not
/// part of this service.
/// </summary>
[RemoteService(IsEnabled = false)]
public class InvoiceReadAppService : ApplicationService, IInvoiceReadAppService
{
    private const int MaxPageSize = 100;
    private readonly IRepository<IssuedInvoiceLedgerRecord, Guid> _ledger;
    private readonly IRepository<FinalInvoiceIssueEvidenceRecord, Guid> _evidence;
    private readonly IRepository<InvoiceIssuanceReviewTicket, Guid> _reviews;
    private readonly IRepository<Contract, Guid> _contracts;
    private readonly IRepository<Room, Guid> _rooms;
    private readonly IRepository<Floor, Guid> _floors;
    private readonly IRepository<Building, Guid> _buildings;
    private readonly IBuildingCrudAccessPolicy _access;
    private readonly IAsyncQueryableExecuter _queryExecuter;

    public InvoiceReadAppService(
        IRepository<IssuedInvoiceLedgerRecord, Guid> ledger,
        IRepository<FinalInvoiceIssueEvidenceRecord, Guid> evidence,
        IRepository<InvoiceIssuanceReviewTicket, Guid> reviews,
        IRepository<Contract, Guid> contracts,
        IRepository<Room, Guid> rooms,
        IRepository<Floor, Guid> floors,
        IRepository<Building, Guid> buildings,
        IBuildingCrudAccessPolicy access,
        IAsyncQueryableExecuter queryExecuter)
    {
        _ledger = ledger;
        _evidence = evidence;
        _reviews = reviews;
        _contracts = contracts;
        _rooms = rooms;
        _floors = floors;
        _buildings = buildings;
        _access = access;
        _queryExecuter = queryExecuter;
    }

    public async Task<InvoiceReadPageDto> GetListAsync(int page = 1, int pageSize = 50)
    {
        ValidatePaging(page, pageSize);
        var authorized = await _access.GetAuthorizedBuildingIdsAsync(
            BuildingBusinessCapability.ReadInvoice);
        var scoped = await BuildScopedQueryAsync(authorized);
        var totalCount = await _queryExecuter.CountAsync(scoped);
        var offset = checked((int)(((long)page - 1L) * pageSize));
        var rows = await _queryExecuter.ToListAsync(
            scoped
                .OrderByDescending(x => x.IssuedAtUtc)
                .ThenBy(x => x.InvoiceNumber)
                .Skip(offset)
                .Take(pageSize));
        await VerifyRowsAsync(rows);

        return new InvoiceReadPageDto
        {
            Items = rows.Select(Map).ToArray(),
            TotalCount = totalCount,
            Page = page,
            PageSize = pageSize
        };
    }

    public async Task<InvoiceReadDto> GetAsync(Guid id)
    {
        if (id == Guid.Empty)
            throw new EntityNotFoundException(typeof(IssuedInvoiceLedgerRecord), id);

        var authorized = await _access.GetAuthorizedBuildingIdsAsync(
            BuildingBusinessCapability.ReadInvoice);
        var scoped = await BuildScopedQueryAsync(authorized);
        var row = await _queryExecuter.FirstOrDefaultAsync(
            scoped.Where(x => x.Id == id));
        if (row is null)
            throw new EntityNotFoundException(typeof(IssuedInvoiceLedgerRecord), id);
        await VerifyRowsAsync(new[] { row });
        return Map(row);
    }

    private async Task<IQueryable<InvoiceReadRow>> BuildScopedQueryAsync(
        IReadOnlyCollection<Guid> authorized)
    {
        var ledgers = await _ledger.GetQueryableAsync();
        var contracts = await _contracts.GetQueryableAsync();
        var rooms = await _rooms.GetQueryableAsync();
        var floors = await _floors.GetQueryableAsync();
        var buildings = await _buildings.GetQueryableAsync();

        // Every scope fact is reconstructed from the live graph. The ledger's
        // denormalized BuildingId is only accepted when it agrees with the
        // Contract -> Room -> Floor -> Building path.
        return from ledger in ledgers
               join contract in contracts
                   on ledger.ContractId equals contract.Id
               join room in rooms
                   on contract.RoomId equals room.Id
               join floor in floors
                   on room.FloorId equals floor.Id
               join building in buildings
                   on floor.BuildingId equals building.Id
               where authorized.Contains(building.Id)
                   && ledger.BuildingId == building.Id
                   && ledger.RoomId == contract.RoomId
                   && !contract.IsDeleted
                   && !room.IsDeleted
                   && !floor.IsDeleted
                   && !building.IsDeleted
               select new InvoiceReadRow
               {
                   Ledger = ledger,
                   Id = ledger.Id,
                   InvoiceNumber = ledger.InvoiceNumber,
                   ContractId = contract.Id,
                   ContractNumber = contract.ContractNumber,
                   RoomId = room.Id,
                   RoomNumber = room.RoomNumber,
                   FloorId = floor.Id,
                   FloorName = floor.Name,
                   BuildingId = building.Id,
                   BuildingName = building.Name,
                   BillingYear = ledger.BillingYear,
                   BillingMonth = ledger.BillingMonth,
                   IssuedAtUtc = ledger.IssuedAtUtc,
                   DueDate = ledger.DueDate,
                   BaseAmount = ledger.BaseAmount,
                   AuxiliaryAmount = ledger.AuxiliaryAmount,
                   TotalAmount = ledger.TotalAmount
               };
    }

    private async Task VerifyRowsAsync(IEnumerable<InvoiceReadRow> rows)
    {
        foreach (var row in rows)
        {
            try
            {
                var evidence = await _evidence.GetAsync(
                    row.Ledger.StagedEvidenceId);
                var review = await _reviews.GetAsync(
                    row.Ledger.ReviewTicketId);
                row.Ledger.VerifyStoredTerms(evidence, review);
            }
            catch (Exception error) when (error is InvalidDataException or
                EntityNotFoundException or KeyNotFoundException or
                ArgumentException or InvalidOperationException or JsonException)
            {
                throw new InvalidDataException(
                    $"Issued invoice integrity verification failed for {row.Id}: " +
                    error.Message, error);
            }
        }
    }

    private static InvoiceReadDto Map(InvoiceReadRow row) => new()
    {
        Id = row.Id,
        InvoiceNumber = row.InvoiceNumber,
        ContractId = row.ContractId,
        ContractNumber = row.ContractNumber,
        RoomId = row.RoomId,
        RoomNumber = row.RoomNumber,
        FloorId = row.FloorId,
        FloorName = row.FloorName,
        BuildingId = row.BuildingId,
        BuildingName = row.BuildingName,
        BillingYear = row.BillingYear,
        BillingMonth = row.BillingMonth,
        IssuedAtUtc = row.IssuedAtUtc,
        DueDate = row.DueDate,
        BaseAmount = row.BaseAmount,
        AuxiliaryAmount = row.AuxiliaryAmount,
        TotalAmount = row.TotalAmount,
        Status = "Issued"
    };

    private static void ValidatePaging(int page, int pageSize)
    {
        if (page < 1 || pageSize < 1 || pageSize > MaxPageSize)
            throw new AbpValidationException(
                "Page must be positive and page size must be between 1 and 100.");

        // Keep the offset calculation inside Int32 and return a protocol-level
        // validation error instead of allowing an arithmetic overflow to become
        // an unhandled HTTP 500.
        var offset = ((long)page - 1L) * pageSize;
        if (offset > int.MaxValue)
            throw new AbpValidationException(
                "The requested page is too large.");
    }

    private sealed class InvoiceReadRow
    {
        public IssuedInvoiceLedgerRecord Ledger { get; init; } = null!;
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
    }
}
