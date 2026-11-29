using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Volo.Abp.Application.Services;

namespace BuildingManagement.Mobile;

public interface IMobileTenantAppService : IApplicationService
{
    Task<List<TenantMobileAccountSummaryDto>> GetAccountsAsync();
    Task<TenantMobileOverviewDto> GetAccountAsync(Guid accountId);
    Task<TenantMobileOverviewDto> GetMeAsync();
}
