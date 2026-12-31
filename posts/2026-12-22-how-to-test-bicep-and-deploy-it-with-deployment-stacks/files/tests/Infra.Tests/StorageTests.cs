using Bicep.RpcClient;
using Bicep.Testing.Framework;
using Microsoft.VisualStudio.TestTools.UnitTesting;

[TestClass]
public class StorageTests
{
    private const string SubscriptionId = "00000000-0000-0000-0000-000000000001";
    private const string ResourceGroup = "test-rg";
    private const string StorageAccountName = "<storage-account-name>";

    private static async Task<SnapshotResult> GetSnapshot(PooledBicepClientFactory factory)
    {
        var helper = new BicepTestHelper(factory);
        var configuration = new BicepClientConfiguration
        {
            BicepVersion = "0.50.24",
        };

        return await helper.GetSnapshot(configuration, new SnapshotOptions
        {
            FilePath = Path.Combine(AppContext.BaseDirectory, "infra", "main.bicepparam"),
            SubscriptionId = SubscriptionId,
            ResourceGroup = ResourceGroup,
            Location = "eastus",
            DeploymentName = "offline-test",
        });
    }

    [TestMethod]
    public async Task Storage_disallows_public_blob_access()
    {
        using var factory = new PooledBicepClientFactory();
        var snapshot = await GetSnapshot(factory);

        // Always first: evaluation can produce an incomplete snapshot.
        Assert.IsEmpty(snapshot.Diagnostics, string.Join(Environment.NewLine, snapshot.Diagnostics));

        var storage = snapshot.GetArmResourceOfType("Microsoft.Storage/storageAccounts").Single();

        Assert.IsFalse(storage.GetRequiredBoolProperty("/properties/allowBlobPublicAccess"));
        Assert.AreEqual("Standard_LRS", storage.GetRequiredStringProperty("/sku/name"));
    }

    [TestMethod]
    public async Task Storage_has_the_expected_resource_id()
    {
        using var factory = new PooledBicepClientFactory();
        var snapshot = await GetSnapshot(factory);

        Assert.IsEmpty(snapshot.Diagnostics, string.Join(Environment.NewLine, snapshot.Diagnostics));

        var storage = snapshot.GetArmResourceOfType("Microsoft.Storage/storageAccounts").Single();

        Assert.AreEqual(
            $"/subscriptions/{SubscriptionId}/resourceGroups/{ResourceGroup}/providers/Microsoft.Storage/storageAccounts/{StorageAccountName}",
            storage.GetRequiredStringProperty("/id"));
    }
}
