using System;
using System.Linq;
using System.Net;
using System.Text.Encodings.Web;
using System.Threading.Tasks;
using BuildingManagement;
using BuildingManagement.HttpApi.Invoices;
using BuildingManagement.HttpApi.Reports;
using BuildingManagement.Invoices;
using BuildingManagement.Reports;
using BuildingManagement.Samples;
using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Authorization.Infrastructure;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.AspNetCore.Mvc.Authorization;
using Microsoft.AspNetCore.Mvc.ActionConstraints;
using Microsoft.AspNetCore.Mvc.Infrastructure;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;
using Microsoft.Extensions.Hosting;
using Xunit;

namespace NgocTrangHouseManagementSystem.Security.Tests;

/// <summary>
/// A disposable in-memory ASP.NET Core pipeline, NOT the real ABP host.
/// It discovers the original BuildingManagement.HttpApi controller assembly,
/// applies the actual security convention and verifies an anonymous request
/// gets challenged before any application-service dependency is resolved.
/// No DB connection or business mutation is configured.
/// </summary>
public sealed class BuildingManagementExplicitHttpAuthorization_Tests
{
    [Fact]
    public async Task APIHTTP01_Explicit_Routes_Are_Discovered_With_Auth_Filter()
    {
        using var host = await CreateIsolatedHostAsync();

        var actions = host.Services
            .GetRequiredService<IActionDescriptorCollectionProvider>()
            .ActionDescriptors.Items
            .OfType<ControllerActionDescriptor>()
            .Where(x => x.ControllerTypeInfo.Assembly ==
                        typeof(BuildingManagementHttpApiModule).Assembly)
            .ToList();

        Assert.NotEmpty(actions);

        var sample = Assert.Single(actions, x =>
            x.ControllerTypeInfo.AsType() == typeof(ExampleController) &&
            x.MethodInfo.Name == nameof(ExampleController.GetAsync));
        Assert.Contains("building-management/example",
            sample.AttributeRouteInfo?.Template ?? string.Empty);

        foreach (var action in actions)
        {
            var authFilters = action.FilterDescriptors
                .Select(x => x.Filter)
                .OfType<AuthorizeFilter>()
                .ToList();

            Assert.Contains(authFilters, filter =>
                filter.Policy is not null &&
                filter.Policy.Requirements.Any(x =>
                    x is DenyAnonymousAuthorizationRequirement));
        }
    }

    [Fact]
    public async Task APIHTTP02_Phase3_Exposes_Only_Get_Read_Routes()
    {
        using var host = await CreateIsolatedHostAsync();

        var actions = host.Services
            .GetRequiredService<IActionDescriptorCollectionProvider>()
            .ActionDescriptors.Items
            .OfType<ControllerActionDescriptor>()
            .Where(x => x.ControllerTypeInfo.Assembly ==
                        typeof(BuildingManagementHttpApiModule).Assembly)
            .Where(x => x.ControllerTypeInfo.AsType() == typeof(InvoiceReadController) ||
                        x.ControllerTypeInfo.AsType() == typeof(ReportController))
            .ToArray();

        Assert.Equal(4, actions.Length);
        Assert.Equal(
            new[]
            {
                "api/invoices",
                "api/invoices/{id:guid}",
                "api/reports/contract-status",
                "api/reports/occupancy"
            },
            actions.Select(x => x.AttributeRouteInfo?.Template)
                .OrderBy(x => x, StringComparer.Ordinal)
                .ToArray());
        Assert.All(actions, action =>
        {
            var methods = (action.ActionConstraints ?? Array.Empty<IActionConstraintMetadata>())
                .OfType<HttpMethodActionConstraint>()
                .SelectMany(x => x.HttpMethods)
                .ToArray();
            Assert.Equal(new[] { "GET" }, methods);
        });
    }

    [Fact]
    public async Task APIHTTP03_Anonymous_Explicit_Get_Is_Challenged_With_401()
    {
        using var host = await CreateIsolatedHostAsync();
        using var client = host.GetTestClient();

        using var response = await client.GetAsync(
            "/api/building-management/example");

        Assert.Equal(HttpStatusCode.Unauthorized, response.StatusCode);
    }

    private static async Task<IHost> CreateIsolatedHostAsync()
    {
        var builder = new HostBuilder()
            .ConfigureWebHost(webHost => webHost
            .UseTestServer()
            .ConfigureServices(services =>
            {
                services.AddRouting();
                services.AddAuthentication("ApiAuthProbe")
                    .AddScheme<AuthenticationSchemeOptions,
                        RejectAnonymousAuthenticationHandler>(
                        "ApiAuthProbe", _ => { });
                services.AddAuthorization();
                services.AddControllers(options =>
                    {
                        options.Conventions.Add(
                            new BuildingManagementAuthenticatedControllerConvention());
                    })
                    .AddApplicationPart(typeof(ExampleController).Assembly);
            })
            .Configure(app =>
            {
                app.UseRouting();
                app.UseAuthentication();
                app.UseAuthorization();
                app.UseEndpoints(routes => routes.MapControllers());
            }));

        return await builder.StartAsync();
    }

    private sealed class RejectAnonymousAuthenticationHandler
        : AuthenticationHandler<AuthenticationSchemeOptions>
    {
        public RejectAnonymousAuthenticationHandler(
            IOptionsMonitor<AuthenticationSchemeOptions> options,
            ILoggerFactory logger,
            UrlEncoder encoder)
            : base(options, logger, encoder)
        {
        }

        protected override Task<AuthenticateResult> HandleAuthenticateAsync()
            => Task.FromResult(AuthenticateResult.NoResult());
    }
}
