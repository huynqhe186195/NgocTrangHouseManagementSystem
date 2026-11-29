using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;
using BuildingManagement.Buildings;
using BuildingManagement.Contracts;
using BuildingManagement.Floors;
using BuildingManagement.Invoices;
using BuildingManagement.MoveOuts;
using BuildingManagement.Reports;
using BuildingManagement.Rooms;
using BuildingManagement.Security;
using BuildingManagement.Utilities;
using Microsoft.EntityFrameworkCore;
using Volo.Abp;
using Volo.Abp.Domain.Entities;
using Volo.Abp.Domain.Repositories;
using Volo.Abp.Linq;
using Volo.Abp.Validation;
using Xunit;

namespace BuildingManagement.EntityFrameworkCore;

/// <summary>
/// Direct application-service read-model proof over the disposable SQLite
/// store. The policy is an explicit test double; production grant providers
/// remain fail-closed and are not replaced by this fixture.
/// </summary>
public sealed class Phase3ReadModelsSqlite_Tests
    : BuildingManagementEntityFrameworkCoreTestBase
{
    private readonly IRepository<Building, Guid> _buildings;
    private readonly IRepository<Floor, Guid> _floors;
    private readonly IRepository<Room, Guid> _rooms;
    private readonly IRepository<Contract, Guid> _contracts;
    private readonly IRepository<IssuedInvoiceLedgerRecord, Guid> _ledger;
    private readonly IRepository<Invoice, Guid> _draftInvoices;
    private readonly IRepository<MoveOutRequest, Guid> _moveOutRequests;
    private readonly IRepository<FinalInvoiceIssueEvidenceRecord, Guid> _evidence;
    private readonly IRepository<InvoiceIssuanceReviewTicket, Guid> _reviews;

    public Phase3ReadModelsSqlite_Tests()
    {
        _buildings = GetRequiredService<IRepository<Building, Guid>>();
        _floors = GetRequiredService<IRepository<Floor, Guid>>();
        _rooms = GetRequiredService<IRepository<Room, Guid>>();
        _contracts = GetRequiredService<IRepository<Contract, Guid>>();
        _ledger = GetRequiredService<IRepository<IssuedInvoiceLedgerRecord, Guid>>();
        _draftInvoices = GetRequiredService<IRepository<Invoice, Guid>>();
        _moveOutRequests = GetRequiredService<IRepository<MoveOutRequest, Guid>>();
        _evidence = GetRequiredService<IRepository<FinalInvoiceIssueEvidenceRecord, Guid>>();
        _reviews = GetRequiredService<IRepository<InvoiceIssuanceReviewTicket, Guid>>();
    }

    [Fact]
    public async Task PHASE3SQL01_Invoice_List_Uses_Authorized_Live_Graph()
    {
        var f = await SeedInvoiceGraphAsync();
        var service = CreateInvoiceService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            var page = await service.GetListAsync(1, 100);

            Assert.Equal(1, page.TotalCount);
            var item = Assert.Single(page.Items);
            Assert.Equal(f.GoodInvoiceId, item.Id);
            Assert.Equal(f.AuthorizedBuildingId, item.BuildingId);
            Assert.Equal(f.GoodRoomId, item.RoomId);
            Assert.Equal("ISSUED-GOOD", item.InvoiceNumber);
            Assert.Equal("Issued", item.Status);
        });
    }

    [Fact]
    public async Task PHASE3SQL02_Invoice_Detail_Denies_CrossBuilding_And_Graph_Mismatch()
    {
        var f = await SeedInvoiceGraphAsync();
        var service = CreateInvoiceService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            await Assert.ThrowsAsync<EntityNotFoundException>(() =>
                service.GetAsync(f.ForbiddenInvoiceId));
            await Assert.ThrowsAsync<EntityNotFoundException>(() =>
                service.GetAsync(f.MismatchedBuildingInvoiceId));
            await Assert.ThrowsAsync<EntityNotFoundException>(() =>
                service.GetAsync(f.MismatchedRoomInvoiceId));
            await Assert.ThrowsAsync<EntityNotFoundException>(() =>
                service.GetAsync(Guid.Empty));
        });
    }

    [Fact]
    public async Task PHASE3SQL03_Invoice_Count_And_Page_Are_After_Scope()
    {
        var f = await SeedInvoiceGraphAsync(includeSecondGoodInvoice: true);
        var service = CreateInvoiceService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            var first = await service.GetListAsync(1, 1);
            var second = await service.GetListAsync(2, 1);

            Assert.Equal(2, first.TotalCount);
            Assert.Equal(2, second.TotalCount);
            Assert.Single(first.Items);
            Assert.Single(second.Items);
            Assert.NotEqual(first.Items[0].Id, second.Items[0].Id);
            Assert.DoesNotContain(f.ForbiddenInvoiceId,
                first.Items.Concat(second.Items).Select(x => x.Id));
        });
    }

    [Fact]
    public async Task PHASE3SQL04_Invoice_Invalid_Paging_Is_Rejected()
    {
        var f = await SeedInvoiceGraphAsync();
        var service = CreateInvoiceService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetListAsync(0, 1));
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetListAsync(1, 0));
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetListAsync(1, 101));
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetListAsync(int.MaxValue, 100));
        });
    }

    [Fact]
    public async Task PHASE3SQL05_Report_Occupancy_Uses_Distinct_Rooms_And_Scope()
    {
        var f = await SeedReportGraphAsync();
        var service = CreateReportService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            var result = await service.GetOccupancyAsync(
                new DateOnly(2026, 1, 1), new DateOnly(2026, 4, 1));

            var building = Assert.Single(result.Buildings);
            Assert.Equal(f.AuthorizedBuildingId, building.BuildingId);
            Assert.Equal("Allowed", building.BuildingName);
            Assert.Equal(2, building.TotalRooms);
            Assert.Equal(1, building.OccupiedRooms);
            Assert.Equal(1, building.VacantRooms);
            Assert.Equal(2, building.ActiveContracts);
            Assert.Equal(1, building.SignedContracts);
            Assert.Equal(1, building.EndedContracts);
            Assert.Equal(0, building.CancelledContracts);
            Assert.Equal("Asia/Ho_Chi_Minh", result.TimeZone);
            Assert.Equal(new DateOnly(2026, 1, 1), result.From);
            Assert.Equal(new DateOnly(2026, 4, 1), result.To);
        });
    }

    [Fact]
    public async Task PHASE3SQL06_Report_Status_Groups_Live_Contracts_Only()
    {
        var f = await SeedReportGraphAsync();
        var service = CreateReportService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            var result = await service.GetContractStatusAsync(
                new DateOnly(2026, 1, 1), new DateOnly(2026, 4, 1));

            var building = Assert.Single(result.Buildings);
            Assert.Equal(4, building.TotalContracts);
            Assert.Equal(
                new[] { "Active", "Ended", "Signed" },
                building.Counts.Select(x => x.Status).ToArray());
            Assert.Equal(new[] { 2, 1, 1 },
                building.Counts.Select(x => x.Count).ToArray());
            Assert.DoesNotContain(result.Buildings,
                x => x.BuildingId == f.ForbiddenBuildingId);
        });
    }

    [Fact]
    public async Task PHASE3SQL07_Report_Uses_HalfOpen_Vietnam_Boundaries_And_ActualEnd_Precedence()
    {
        var f = await SeedBoundaryReportGraphAsync();
        var service = CreateReportService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            var result = await service.GetContractStatusAsync(
                new DateOnly(2026, 1, 1), new DateOnly(2026, 3, 1));
            var building = Assert.Single(result.Buildings);

            // Included: open-ended and EndDate exactly at the local start.
            // Included: ActualEndedAt is inside the period even though EndDate
            // is before it, because ActualEndedAt has precedence.
            Assert.Equal(4, building.TotalContracts);
            Assert.Equal(4, building.Counts.Sum(x => x.Count));
        });
    }

    [Fact]
    public async Task PHASE3SQL08_Report_Invalid_Period_Is_Rejected()
    {
        var f = await SeedReportGraphAsync();
        var service = CreateReportService(f.AuthorizedBuildingId);

        await WithUnitOfWorkAsync(async () =>
        {
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetOccupancyAsync(
                    new DateOnly(2026, 3, 1), new DateOnly(2026, 3, 1)));
            await Assert.ThrowsAsync<AbpValidationException>(() =>
                service.GetContractStatusAsync(
                    new DateOnly(2026, 1, 1), new DateOnly(2027, 1, 3)));
        });
    }

    private InvoiceReadAppService CreateInvoiceService(Guid authorizedBuildingId)
        => new(
            _ledger,
            _evidence,
            _reviews,
            _contracts,
            _rooms,
            _floors,
            _buildings,
            new FakeAccessPolicy(authorizedBuildingId),
            GetRequiredService<IAsyncQueryableExecuter>());

    private ReportAppService CreateReportService(Guid authorizedBuildingId)
        => new(
            _buildings,
            _floors,
            _rooms,
            _contracts,
            new FakeAccessPolicy(authorizedBuildingId),
            GetRequiredService<IAsyncQueryableExecuter>());

    private async Task<InvoiceSeed> SeedInvoiceGraphAsync(
        bool includeSecondGoodInvoice = false)
    {
        var allowed = Guid.NewGuid();
        var forbidden = Guid.NewGuid();
        var floorAllowed = Guid.NewGuid();
        var floorForbidden = Guid.NewGuid();
        var roomAllowed = Guid.NewGuid();
        var roomForbidden = Guid.NewGuid();
        var contractAllowed = Guid.NewGuid();
        var contractForbidden = Guid.NewGuid();
        var contractSecond = Guid.NewGuid();
        var contractBuildingMismatch = Guid.NewGuid();
        var contractRoomMismatch = Guid.NewGuid();
        var good = Guid.NewGuid();
        var secondGood = Guid.NewGuid();
        var forbiddenInvoice = Guid.NewGuid();
        var mismatchedBuilding = Guid.NewGuid();
        var mismatchedRoom = Guid.NewGuid();

        await WithUnitOfWorkAsync(async () =>
        {
            await _buildings.InsertAsync(new Building(allowed, "Allowed", "A"), true);
            await _buildings.InsertAsync(new Building(forbidden, "Forbidden", "B"), true);
            await _floors.InsertAsync(new Floor(floorAllowed, allowed, 1, "A-1"), true);
            await _floors.InsertAsync(new Floor(floorForbidden, forbidden, 1, "B-1"), true);
            await _rooms.InsertAsync(new Room(roomAllowed, floorAllowed, "101", "A101",
                20m, 2, RoomStatus.Available), true);
            await _rooms.InsertAsync(new Room(roomForbidden, floorForbidden, "201", "B201",
                20m, 2, RoomStatus.Available), true);

            var allowedContract = NewContract(contractAllowed, roomAllowed, "C-GOOD");
            allowedContract.Activate();
            await _contracts.InsertAsync(allowedContract, true);
            var forbiddenContract = NewContract(contractForbidden, roomForbidden, "C-FORBIDDEN");
            forbiddenContract.Activate();
            await _contracts.InsertAsync(forbiddenContract, true);
            var secondContract = NewContract(contractSecond, roomAllowed, "C-SECOND");
            secondContract.Sign();
            await _contracts.InsertAsync(secondContract, true);
            var buildingMismatchContract = NewContract(
                contractBuildingMismatch, roomAllowed, "C-BUILDING-MISMATCH");
            buildingMismatchContract.Activate();
            await _contracts.InsertAsync(buildingMismatchContract, true);
            var roomMismatchContract = NewContract(
                contractRoomMismatch, roomAllowed, "C-ROOM-MISMATCH");
            roomMismatchContract.Activate();
            await _contracts.InsertAsync(roomMismatchContract, true);

            // These source-only ledger rows are seeded together with the
            // minimal FK parents required by the SQLite schema. They are test
            // fixtures only; no issuance workflow is invoked.
            await InsertLedgerAsync(good, contractAllowed, roomAllowed,
                allowed, "ISSUED-GOOD", 1, DateTime.UtcNow);
            if (includeSecondGoodInvoice)
            {
                await InsertLedgerAsync(secondGood, contractSecond, roomAllowed,
                    allowed, "ISSUED-SECOND", 2, DateTime.UtcNow.AddMinutes(-1));
            }
            await InsertLedgerAsync(forbiddenInvoice, contractForbidden,
                roomForbidden, forbidden, "ISSUED-FORBIDDEN", 3, DateTime.UtcNow.AddMinutes(-2));
            await InsertLedgerAsync(mismatchedBuilding, contractBuildingMismatch,
                roomAllowed, forbidden, "ISSUED-BUILDING-MISMATCH", 4, DateTime.UtcNow.AddMinutes(-3));
            await InsertLedgerAsync(mismatchedRoom, contractRoomMismatch,
                roomForbidden, allowed, "ISSUED-ROOM-MISMATCH", 5, DateTime.UtcNow.AddMinutes(-4));
        });

        return new InvoiceSeed(allowed, roomAllowed, good, forbiddenInvoice,
            mismatchedBuilding, mismatchedRoom);
    }

    private async Task<ReportSeed> SeedReportGraphAsync()
    {
        var allowed = Guid.NewGuid();
        var forbidden = Guid.NewGuid();
        var allowedFloor = Guid.NewGuid();
        var forbiddenFloor = Guid.NewGuid();
        var occupiedRoom = Guid.NewGuid();
        var vacantRoom = Guid.NewGuid();
        var forbiddenRoom = Guid.NewGuid();

        await WithUnitOfWorkAsync(async () =>
        {
            await _buildings.InsertAsync(new Building(allowed, "Allowed", "A"), true);
            await _buildings.InsertAsync(new Building(forbidden, "Forbidden", "B"), true);
            await _floors.InsertAsync(new Floor(allowedFloor, allowed, 1, "A-1"), true);
            await _floors.InsertAsync(new Floor(forbiddenFloor, forbidden, 1, "B-1"), true);
            await _rooms.InsertAsync(new Room(occupiedRoom, allowedFloor, "101", "A101",
                20m, 2, RoomStatus.Available), true);
            await _rooms.InsertAsync(new Room(vacantRoom, allowedFloor, "102", "A102",
                20m, 2, RoomStatus.Available), true);
            await _rooms.InsertAsync(new Room(forbiddenRoom, forbiddenFloor, "201", "B201",
                20m, 2, RoomStatus.Available), true);

            var activeOne = NewContract(Guid.NewGuid(), occupiedRoom, "R-ACTIVE-1");
            activeOne.Activate();
            await _contracts.InsertAsync(activeOne, true);
            var activeTwo = NewContract(Guid.NewGuid(), occupiedRoom, "R-ACTIVE-2");
            activeTwo.Activate();
            await _contracts.InsertAsync(activeTwo, true);
            var signed = NewContract(Guid.NewGuid(), vacantRoom, "R-SIGNED");
            signed.Sign();
            await _contracts.InsertAsync(signed, true);
            var ended = NewContract(Guid.NewGuid(), vacantRoom, "R-ENDED");
            ended.End(DateTime.SpecifyKind(new DateTime(2026, 2, 1), DateTimeKind.Utc),
                ContractEndReason.EarlyTermination);
            await _contracts.InsertAsync(ended, true);
            var forbiddenContract = NewContract(Guid.NewGuid(), forbiddenRoom, "R-FORBIDDEN");
            forbiddenContract.Activate();
            await _contracts.InsertAsync(forbiddenContract, true);

            var deletedContract = NewContract(Guid.NewGuid(), vacantRoom, "R-DELETED");
            deletedContract.Activate();
            await _contracts.InsertAsync(deletedContract, true);
            await _contracts.DeleteAsync(deletedContract, autoSave: true);
        });

        return new ReportSeed(allowed, forbidden);
    }

    private async Task<ReportSeed> SeedBoundaryReportGraphAsync()
    {
        var allowed = Guid.NewGuid();
        var floor = Guid.NewGuid();
        var room = Guid.NewGuid();

        await WithUnitOfWorkAsync(async () =>
        {
            await _buildings.InsertAsync(new Building(allowed, "Allowed", "A"), true);
            await _floors.InsertAsync(new Floor(floor, allowed, 1, "A-1"), true);
            await _rooms.InsertAsync(new Room(room, floor, "101", "A101", 20m, 2,
                RoomStatus.Available), true);

            var open = NewContract(Guid.NewGuid(), room, "BOUNDARY-OPEN",
                new DateTime(2026, 1, 1), null);
            open.Activate();
            await _contracts.InsertAsync(open, true);
            var startsAtTo = NewContract(Guid.NewGuid(), room, "BOUNDARY-TO",
                new DateTime(2026, 3, 1), null);
            startsAtTo.Activate();
            await _contracts.InsertAsync(startsAtTo, true);
            var endsBefore = NewContract(Guid.NewGuid(), room, "BOUNDARY-BEFORE",
                new DateTime(2025, 1, 1), new DateTime(2025, 12, 31));
            endsBefore.Activate();
            await _contracts.InsertAsync(endsBefore, true);
            var endsAtFrom = NewContract(Guid.NewGuid(), room, "BOUNDARY-FROM",
                new DateTime(2025, 1, 1), new DateTime(2026, 1, 1));
            endsAtFrom.End(DateTime.SpecifyKind(new DateTime(2026, 1, 1),
                DateTimeKind.Utc), ContractEndReason.EarlyTermination);
            await _contracts.InsertAsync(endsAtFrom, true);
            var actualPrecedesEndDate = NewContract(Guid.NewGuid(), room,
                "BOUNDARY-ACTUAL", new DateTime(2025, 1, 1),
                new DateTime(2025, 12, 31));
            actualPrecedesEndDate.End(DateTime.SpecifyKind(
                new DateTime(2026, 2, 1), DateTimeKind.Utc),
                ContractEndReason.EarlyTermination);
            await _contracts.InsertAsync(actualPrecedesEndDate, true);

            var endsAfterPeriod = NewContract(Guid.NewGuid(), room,
                "BOUNDARY-ACTUAL-AFTER", new DateTime(2025, 1, 1),
                new DateTime(2025, 12, 31));
            endsAfterPeriod.End(DateTime.SpecifyKind(
                new DateTime(2026, 5, 1), DateTimeKind.Utc),
                ContractEndReason.EarlyTermination);
            await _contracts.InsertAsync(endsAfterPeriod, true);
        });

        return new ReportSeed(allowed, Guid.Empty);
    }

    private static Contract NewContract(
        Guid id, Guid roomId, string number,
        DateTime? start = null, DateTime? end = null)
        => new(id, number, roomId, start ?? new DateTime(2026, 1, 1), end,
            1_000_000m);

    private async Task InsertLedgerAsync(
        Guid id, Guid contractId, Guid roomId, Guid buildingId,
        string invoiceNumber, int ordinal, DateTime issuedAtUtc)
    {
        var draftId = Guid.NewGuid();
        var evidenceId = Guid.NewGuid();
        var reviewId = Guid.NewGuid();
        var moveOutId = Guid.NewGuid();
        var issuerId = Guid.NewGuid();

        var snapshot = InvoiceDraftSnapshot.Capture(
            contractId, roomId, 2026, ordinal,
            new[]
            {
                new InvoiceDraftUtilityLineSnapshot(
                    UtilityType.Electricity, null,
                    "NoRate", 0m, null, null,
                    Array.Empty<InvoiceDraftMeterSegmentSnapshot>(),
                    Array.Empty<string>())
            });
        var draft = Invoice.CreateDraft(draftId, snapshot, Guid.NewGuid);
        await _draftInvoices.InsertAsync(draft, autoSave: true);

        var moveOut = new MoveOutRequest(
            moveOutId, contractId, roomId,
            new DateOnly(2026, ordinal,
                Math.Min(28, DateTime.DaysInMonth(2026, ordinal))),
            "Read-model SQLite fixture");
        moveOut.Approve(DateTime.UtcNow, null);
        await _moveOutRequests.InsertAsync(moveOut, autoSave: true);

        var evidence = CreateEvidence(evidenceId, draftId, moveOutId,
            contractId, roomId, ordinal);
        await _evidence.InsertAsync(evidence, autoSave: true);
        var review = CreateReview(reviewId, evidenceId, draftId, moveOutId,
            contractId, roomId, buildingId, evidence.EvidenceSha256, ordinal);
        await _reviews.InsertAsync(review, autoSave: true);

        await _ledger.InsertAsync(NewLedger(id, contractId, roomId,
            buildingId, invoiceNumber, ordinal, issuedAtUtc,
            draftId, evidenceId, reviewId, moveOutId, issuerId),
            autoSave: true);
    }

    private static IssuedInvoiceLedgerRecord NewLedger(
        Guid id, Guid contractId, Guid roomId, Guid buildingId,
        string invoiceNumber, int billingMonth, DateTime issuedAtUtc,
        Guid draftId, Guid evidenceId, Guid reviewId, Guid moveOutId,
        Guid issuerId)
    {
        var ledger = (IssuedInvoiceLedgerRecord)Activator.CreateInstance(
            typeof(IssuedInvoiceLedgerRecord),
            BindingFlags.Instance | BindingFlags.NonPublic,
            binder: null,
            args: new object[] { id },
            culture: null)!;
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.DraftInvoiceId), draftId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.StagedEvidenceId), evidenceId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.ReviewTicketId), reviewId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.MoveOutRequestId), moveOutId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.ContractId), contractId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.RoomId), roomId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.BuildingId), buildingId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.BillingYear), 2026);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.BillingMonth), billingMonth);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.InvoiceNumber), invoiceNumber);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.IssuedByUserId), issuerId);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.IssuedAtUtc), issuedAtUtc);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.DueDate),
            new DateOnly(2026, Math.Min(12, billingMonth + 1), 1));
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.BaseAmount), 1_000_000m);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.AuxiliaryAmount), 0m);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.TotalAmount), 1_000_000m);
        var evidenceHash = EvidenceHash(draftId, moveOutId, contractId, roomId,
            billingMonth);
        var termsJson = JsonSerializer.Serialize(new
        {
            DraftInvoiceId = draftId,
            EvidenceSha256 = evidenceHash,
            BaseAmount = 1_000_000m,
            AuxiliaryAmount = 0m,
            TotalAmount = 1_000_000m,
            DueDate = new DateOnly(2026, Math.Min(12, billingMonth + 1), 1)
                .ToString("yyyy-MM-dd"),
            DueDatePolicyReference = "Disposable due date policy",
            AuxiliaryFeePolicyReference = "Disposable no-charge policy",
            AuxiliaryFeeDecision = 1,
            AuxiliaryFeeReviewerId = issuerId,
            AuxiliaryCharges = Array.Empty<object>()
        });
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.EvidenceSha256), evidenceHash);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.FinancialTermsJson), termsJson);
        Set(ledger, nameof(IssuedInvoiceLedgerRecord.FinancialTermsSha256),
            Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(termsJson)))
                .ToLowerInvariant());
        return ledger;
    }

    private static string BuildEvidenceJson(
        Guid draftId, Guid moveOutId, Guid contractId, Guid roomId,
        int billingMonth)
    {
        var electricityRate = draftId;
        var waterRate = moveOutId;
        var electricityMeter = contractId;
        var waterMeter = roomId;
        var electricitySource = draftId;
        var waterSource = moveOutId;
        var recorded = new DateTime(2026, billingMonth,
            DateTime.DaysInMonth(2026, billingMonth), 12, 0, 0,
            DateTimeKind.Utc);
        return JsonSerializer.Serialize(new
        {
            MoveOutRequestId = moveOutId,
            DraftInvoiceId = draftId,
            ContractId = contractId,
            RoomId = roomId,
            FinalBillingDate = new DateOnly(2026, billingMonth,
                DateTime.DaysInMonth(2026, billingMonth)),
            FullMonthRent = 999_000m,
            KnownRentAndUtilities = 1_000_000m,
            CapturedAtUtc = recorded,
            Utilities = new[]
            {
                new
                {
                    UtilityType = 1,
                    UtilityRateId = electricityRate,
                    Quantity = 1m,
                    UnitPrice = 500m,
                    Amount = 500m,
                    Sources = new[]
                    {
                        new
                        {
                            SourceId = electricitySource,
                            UtilityMeterId = electricityMeter,
                            SourceType = 1,
                            RecordedDate = recorded,
                            PreviousReading = 10m,
                            CurrentReading = 11m
                        }
                    }
                },
                new
                {
                    UtilityType = 2,
                    UtilityRateId = waterRate,
                    Quantity = 0.5m,
                    UnitPrice = 1_000m,
                    Amount = 500m,
                    Sources = new[]
                    {
                        new
                        {
                            SourceId = waterSource,
                            UtilityMeterId = waterMeter,
                            SourceType = 1,
                            RecordedDate = recorded,
                            PreviousReading = 20m,
                            CurrentReading = 20.5m
                        }
                    }
                }
            }
        });
    }

    private static string EvidenceHash(
        Guid draftId, Guid moveOutId, Guid contractId, Guid roomId,
        int billingMonth)
        => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
            BuildEvidenceJson(draftId, moveOutId, contractId, roomId,
                billingMonth)))).ToLowerInvariant();

    private static FinalInvoiceIssueEvidenceRecord CreateEvidence(
        Guid id, Guid draftId, Guid moveOutId, Guid contractId,
        Guid roomId, int billingMonth)
    {
        var evidence = (FinalInvoiceIssueEvidenceRecord)Activator.CreateInstance(
            typeof(FinalInvoiceIssueEvidenceRecord),
            BindingFlags.Instance | BindingFlags.NonPublic,
            binder: null, args: Array.Empty<object>(), culture: null)!;
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.DraftInvoiceId), draftId);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.MoveOutRequestId), moveOutId);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.ContractId), contractId);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.RoomId), roomId);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.BillingYear), 2026);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.BillingMonth), billingMonth);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.PreparedByUserId), Guid.NewGuid());
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.PreparedAtUtc), DateTime.UtcNow);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.KnownBaseChargeTotal), 1_000_000m);
        var json = BuildEvidenceJson(draftId, moveOutId, contractId, roomId,
            billingMonth);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.EvidenceJson), json);
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.EvidenceSha256),
            Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(json)))
                .ToLowerInvariant());
        Set(evidence, nameof(FinalInvoiceIssueEvidenceRecord.PreparedAtUtc),
            new DateTime(2026, billingMonth,
                DateTime.DaysInMonth(2026, billingMonth), 6, 0, 0,
                DateTimeKind.Utc));
        Set(evidence, nameof(Entity<Guid>.Id), id);
        return evidence;
    }

    private static InvoiceIssuanceReviewTicket CreateReview(
        Guid id, Guid evidenceId, Guid draftId, Guid moveOutId,
        Guid contractId, Guid roomId, Guid buildingId, string hash,
        int billingMonth)
    {
        var review = (InvoiceIssuanceReviewTicket)Activator.CreateInstance(
            typeof(InvoiceIssuanceReviewTicket),
            BindingFlags.Instance | BindingFlags.NonPublic,
            binder: null, args: Array.Empty<object>(), culture: null)!;
        Set(review, nameof(InvoiceIssuanceReviewTicket.StagedEvidenceId), evidenceId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.DraftInvoiceId), draftId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.MoveOutRequestId), moveOutId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.ContractId), contractId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.RoomId), roomId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.BuildingId), buildingId);
        Set(review, nameof(InvoiceIssuanceReviewTicket.EvidenceSha256), hash);
        Set(review, nameof(InvoiceIssuanceReviewTicket.SubmittedByUserId), Guid.NewGuid());
        var submittedAt = new DateTime(2026, billingMonth,
            DateTime.DaysInMonth(2026, billingMonth), 8, 0, 0,
            DateTimeKind.Utc);
        Set(review, nameof(InvoiceIssuanceReviewTicket.SubmittedAtUtc), submittedAt);
        Set(review, nameof(InvoiceIssuanceReviewTicket.ReviewedByUserId), Guid.NewGuid());
        Set(review, nameof(InvoiceIssuanceReviewTicket.ReviewedAtUtc),
            submittedAt.AddHours(1));
        Set(review, nameof(InvoiceIssuanceReviewTicket.ReviewReason),
            "Disposable read-model review evidence");
        Set(review, nameof(InvoiceIssuanceReviewTicket.Status),
            InvoiceIssuanceReviewStatus.ReviewedForDesign);
        Set(review, nameof(Entity<Guid>.Id), id);
        return review;
    }

    private static void Set<T>(T target, string property, object value)
        => typeof(T).GetProperty(property, BindingFlags.Instance |
                BindingFlags.Public | BindingFlags.NonPublic)!
            .SetValue(target, value);

    private sealed class FakeAccessPolicy : IBuildingCrudAccessPolicy
    {
        private readonly Guid _authorized;

        public FakeAccessPolicy(Guid authorized) => _authorized = authorized;

        public Task<IReadOnlyCollection<Guid>> GetAuthorizedBuildingIdsAsync(
            BuildingBusinessCapability capability)
            => Task.FromResult<IReadOnlyCollection<Guid>>(new[] { _authorized });

        public Task EnsureBuildingAsync(Guid buildingId,
            BuildingBusinessCapability capability) => Task.CompletedTask;

        public Task EnsureResourceAsync(BuildingBusinessResourceKind kind,
            Guid resourceId, BuildingBusinessCapability capability)
            => Task.CompletedTask;

        public Task EnsureBuildingCreationAsync() => Task.CompletedTask;
    }

    private sealed record InvoiceSeed(
        Guid AuthorizedBuildingId,
        Guid GoodRoomId,
        Guid GoodInvoiceId,
        Guid ForbiddenInvoiceId,
        Guid MismatchedBuildingInvoiceId,
        Guid MismatchedRoomInvoiceId);

    private sealed record ReportSeed(Guid AuthorizedBuildingId,
        Guid ForbiddenBuildingId);
}
