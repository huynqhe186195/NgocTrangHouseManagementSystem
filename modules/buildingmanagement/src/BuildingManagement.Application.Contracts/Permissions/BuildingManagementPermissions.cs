using Volo.Abp.Reflection;

namespace BuildingManagement.Permissions;

public class BuildingManagementPermissions
{
    public const string GroupName = "BuildingManagement";

    // Permission definitions alone do not grant access. Never expose
    // invoice revision writes before room/building scope is verified.
    // Future server-side resource grants. Declaring these does not assign
    // users to buildings or authorize a controller operation by itself.
    public static class Buildings
    {
        public const string Read = GroupName + ".Buildings.Read";
        public const string Manage = GroupName + ".Buildings.Manage";
        // Separate privileged operations. ManageBuilding is NOT sufficient.
        public const string AssignOperators = GroupName + ".Buildings.AssignOperators";
        public const string RevokeOperators = GroupName + ".Buildings.RevokeOperators";
        public const string ReadOperators = GroupName + ".Buildings.ReadOperators";
        // Never assigned automatically. Dedicated, audited first-owner provisioning only.
        public const string BootstrapOwner = GroupName + ".Buildings.BootstrapOwner";
        // Separate from BootstrapOwner: recovery co-signers cannot create buildings.
        public const string CoSignOwnerRecovery = GroupName + ".Buildings.CoSignOwnerRecovery";
    }

    public static class Floors
    {
        public const string Read = GroupName + ".Floors.Read";
        public const string Manage = GroupName + ".Floors.Manage";
    }

    public static class Rooms
    {
        public const string Read = GroupName + ".Rooms.Read";
        public const string Manage = GroupName + ".Rooms.Manage";
    }

    public static class Contracts
    {
        public const string Read = GroupName + ".Contracts.Read";
        public const string Manage = GroupName + ".Contracts.Manage";
    }

    // Tenants carry PII (citizen id, address, emergency contact), so reading
    // them is its own grant rather than an implication of Contracts.Read.
    public static class Tenants
    {
        public const string Read = GroupName + ".Tenants.Read";
    }

    // D04 money-movement permissions are intentionally NOT part of
    // Contracts.Manage, Buildings.Manage or general operator CRUD grants.
    // Defining them creates no role assignment.
    public static class Payments
    {
        public const string ReviewBankEvidence = GroupName + ".Payments.ReviewBankEvidence";
        public const string ApproveD04Posting = GroupName + ".Payments.ApproveD04Posting";
    }

    public static class Utilities
    {
        public const string Read = GroupName + ".Utilities.Read";
        public const string Manage = GroupName + ".Utilities.Manage";
    }

    public static class Invoices
    {
        public const string Read = GroupName + ".Invoices.Read";
        public const string RebuildDraft = GroupName + ".Invoices.RebuildDraft";
        public const string ReadRevisionHistory = GroupName + ".Invoices.ReadRevisionHistory";
    }

    public static class Reports
    {
        public const string Read = GroupName + ".Reports.Read";
    }

    public static string[] GetAll()
    {
        return ReflectionHelper.GetPublicConstantsRecursively(typeof(BuildingManagementPermissions));
    }
}
