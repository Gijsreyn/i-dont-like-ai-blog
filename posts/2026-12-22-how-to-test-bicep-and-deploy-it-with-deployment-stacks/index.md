---
title: "How to test Bicep and deploy it with deployment stacks"
status: published            # published puts the post on the site
tags: ["Bicep", "Azure DevOps", "Azure", ".NET"]
custom_excerpt: "Both Bicep tests passed. The stack what-if showed Azure would delete my managed identity."
# feature_image: images/cover.png
# featured: true
feature_image: images/cover.jpg
---

I tried removing the managed identity from the Bicep file and tested again. Tests were successful, and there was no complaint from the linter.

Azure complained like this:

```text
Deleting - Resources Marked for Deletion 1 total:
```

Then I did another what-if of the stack, and it said that Azure will not remove the identity. There was no difference in Bicep code except what I am telling the stack about unmanaged resources.

Therefore, why did both tests succeed? Because I have created two valid tests for a storage account using `Azure.Bicep.Testing.Framework` which is an experimental .NET library available in Bicep v0.50.24. Here is how I could create a failing test, detect the absence of a managed identity without creating another test, and what I would expect to see in Azure DevOps to accept a deployment using `BicepDeploy@0`.

> [!NOTE]
> The testing and snapshotting were done on Windows 11 using .NET SDK 10.0.303 and Bicep CLI 0.50.24. For deploying and previewing the stack in my subscription and deleting the resource group, I used Azure CLI 2.94.1. The subscription ID and storage account name have been substituted in the output. The whole process in Azure DevOps has not been executed.

## Prerequisites

- .NET 10 SDK (the package is built for .NET 10)
- Standalone Bicep CLI version 0.41.2 or higher for the `snapshot` command. I am using 0.50.24, which is the latest version as of now.
- Azure CLI 2.89.0 or higher. Although deployment stacks have been supported since 2.61.0, the feature `az stack-whatif` was added in August 2026 in version 2.89.0.
- An Azure DevOps project with two Azure Resource Manager service connections and a resource group. The resource group is called `rg-bicep-testing` and the stack `stack-storage` in all commands below.

## What the linter doesn't catch

Removing the managed identity didn't cause either of my tests to fail. But what if I changed something on the storage account itself?

In the parameter file, I changed `allowPublicAccess` from `false` to `true`:

```bicep
param allowPublicAccess = true
```

`bicep lint` was perfectly happy with that change as well. I asked for a Boolean and provided one. But how would the linter know that I never want to allow anonymous access to blobs in this storage account?

It should be noted that allowing anonymous access to blobs by setting `allowBlobPublicAccess` to `true` allows enabling anonymous access to containers if one has permission but does not expose all blobs publicly. I wish to disallow this completely.

Nevertheless, I always start with `bicep lint` to check for compilation errors and apply the defined linter rules. Only an error level message would cause failure of the pipeline step not just a warning.

## Deployment stacks - what they manage, remove, or delete and deny options

A deployment stack (`Microsoft.Resources/deploymentStacks`) records the resources that it manages. In my example, there is a storage account and a managed identity at the beginning of the template. If I remove the managed identity from the template, the stack remembers that it was managing the identity.

The behavior on the next update is determined by the option [`actionOnUnmanage`][15]:

| Value | What happens to a resource that is no longer in the template |
| ----------------- | ------------------------------------------------------------ |
| `detachAll` | The resource remains in Azure but is not tracked by the stack |
| `deleteResources` | The resource is deleted. Resource groups are detached |
| `deleteAll` | The resource is deleted along with managed resource groups |

In my article on [deploying Bicep from Azure DevOps using new BicepDeploy@0 task][01] I suggested using `detach` initially. That would be my choice, particularly when the stack is being used to manage an existing storage account. It's better to discover you missed it in the template while you still have the storage account and its contents.

For this example, I am using `deleteResources` deliberately. To make sure it shows up in the preview, I am using an unused identity.

### Can't I use denyDelete?

I have applied `denyDelete` to this stack. This will prevent others from deleting the managed identity. However, it won't prevent the stack from deleting it during an update. Other values for deny settings are `none` and `denyWriteAndDelete` (which prevents write too).

Some [things to note regarding limits][11]:

- Deny settings are only for control plane operations and not for the data plane. For example, `denyDelete` on a storage account will not prevent deletion of blobs by someone who has data access.
- Deny settings work on resources that are explicitly created by the template and not implicitly created.
- By default deny settings don't cover child resources that are not managed by the stack. Use `--deny-settings-apply-to-child-scopes` to change this.
- Deletion of resource group ignores deny assignments of a stack at resource group level and deletes the stack and its resources.
- Managed resource moved to another resource group loses its protection.
- Maximum of five principals can be excluded. A sixth principal won't cause an error. Better to exclude a group.

Of the two built in stack roles Azure Deployment Stack Contributor can manage stacks but cannot create or delete deny assignments. Azure Deployment Stack Owner can do both.

## Sample - Managed Identity & Storage Account

This example uses the storage account from the [package guide][08] with the name as a parameter and the resource ID as an output. The managed identity is user-assigned and does not contain any data and is free. This is where the files will be stored:

```text
infra/
  main.bicep
  main.bicepparam
  main.snapshot.json
tests/
  Infra.Tests/
    Infra.Tests.csproj
    StorageTests.cs
azure-pipelines.yml
```

1. Create the following file as `infra/main.bicep`:

   ```bicep
   param storageAccountName string
   param allowPublicAccess bool
   param location string = resourceGroup().location

   resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
     name: storageAccountName
     location: location
     kind: 'StorageV2'
     sku: {
       name: 'Standard_LRS'
     }
     properties: {
       allowBlobPublicAccess: allowPublicAccess
     }
   }

   resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
     name: 'id-bicep-testing'
     location: location
   }

   output storageAccountId string = storage.id
   ```

   [The Bicep file with the identity and the storage account](files/infra/main.bicep)

2. Create the following file as `infra/main.bicepparam`:

   ```bicep
   using 'main.bicep'

   param storageAccountName = '<storage-account-name>'
   param allowPublicAccess = false
   ```

These two files will lint and build without any warnings on Bicep CLI 0.50.24. Note that the storage account name needs to be unique in Azure.

## So what am I testing if I have not deployed anything?

When I started writing this article, I had a whole section on how to clone the Bicep repository and build the framework. Anthony Martin's [pull request][12] had been merged on 21 November 2026, but there was no NuGet package yet.

As I finish this article on 22 December 2026, I've taken that section out. With the release of [Bicep v0.50.24][09] on 15 December I was able to run the tests below using [Azure.Bicep.Testing.Framework from NuGet][16]. If you see [AnthonyCMartin.BicepTesting][17] then that is a different project with a different API.

The framework is **experimental and not officially supported**. As mentioned in the [guide][08] the API and the snapshot behaviour may change in any release which is why I have specified the version.

The framework uses the same client as described in [Getting Started with Bicep's JSON-RPC Library][02]. It requests a snapshot from the Bicep CLI which is the predicted resources and outputs for a parameter file.

For example `resourceGroup().location`. What resource group? I have not logged into Azure at all. In the test below I provide a resource group called `test-rg` with a location of `eastus` and a made up subscription ID. This allows the Bicep CLI to calculate the expected storage account id for `resourceGroup().location` without having to look up the resources.

So what happens when I invoke [`BicepTestHelper.GetSnapshot`][18]:

1. Helper requests a client from the factory (CLI version or CLI path as configured). Client is released after the request.
2. Helper passes the complete path of the `.bicepparam` file with the stand-ins to the CLI.
3. CLI evaluates and compiles the file and provides predictions, diagnostics and outputs.
4. Resources having a parseable ARM ID will be represented as `ArmSnapshotResource` containing `Id`, `Type` and `Name`. All other resources will be represented as generic `SnapshotResource`.

![Figure 1: How a test gets its snapshot][03]

There are exceptions on compilation errors, bad response and communication errors. There might also be a partial snapshot and some messages in `Diagnostics` in case of evaluation issues. So I have my first assertion checking that the diagnostics list is empty.

Without stand-ins the CLI will generate placeholders. Some values might still be present as expression like `[parameters('name')]` if they can only be resolved during deployment. Also if someone has modified the storage account in Azure yesterday it won't be reflected in the snapshot.

Some things to note from the guide for configuration of the build agent:

- For snapshot evaluation CLI 0.36.1 or newer is required. For `ManagementGroupId` 0.47.16 is needed and for `ConfigPath` 0.48.0.
- By default factories will install the configured CLI to `~/.bicep/bin` which might require network access. With `ExistingCliPath` an existing CLI will be used.

## Full MSTest example (with an intentionally failing test)

### Install the framework

If you already have a .NET 10 test project, run this in its folder:

```powershell
dotnet add package Azure.Bicep.Testing.Framework --version 0.50.24
```

The package brings in `Azure.Bicep.RpcClient` 0.50.24, which contains `PooledBicepClientFactory`. If you're starting from scratch, the project below already includes the package reference.

### The test project

1. Create the file `tests/Infra.Tests/Infra.Tests.csproj` with the following content. Note that Bicep files are copied to the output directory, so they are available in the same location as the test assembly:

   ```xml
   <Project Sdk="Microsoft.NET.Sdk">
     <PropertyGroup>
       <TargetFramework>net10.0</TargetFramework>
       <Nullable>enable</Nullable>
       <ImplicitUsings>enable</ImplicitUsings>
       <IsPackable>false</IsPackable>
     </PropertyGroup>
     <ItemGroup>
       <PackageReference Include="Azure.Bicep.Testing.Framework" Version="0.50.24" />
       <PackageReference Include="MSTest" Version="4.5.1" />
     </ItemGroup>
     <ItemGroup>
       <None Include="..\..\infra\**\*.bicep*"
             Link="infra\%(RecursiveDir)%(Filename)%(Extension)"
             CopyToOutputDirectory="PreserveNewest" />
     </ItemGroup>
   </Project>
   ```

   [The test project](files/tests/Infra.Tests/Infra.Tests.csproj)

   I am using MSTest 4.5.1, which is also pinned in the Bicep repo.

2. Create the file `tests/Infra.Tests/StorageTests.cs` with the following content. Change `<storage-account-name>` to the parameter file name you used:

   ```csharp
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
   ```

   [The tests of the storage account](files/tests/Infra.Tests/StorageTests.cs)

3. Execute the tests:

   ```powershell
   dotnet test ./tests/Infra.Tests
   ```

   Tests succeeded. First execution takes 10 seconds due to downloading Bicep CLI. Subsequent executions take 2 seconds each:

   ```text
   Passed!  - Failed:     0, Passed:     2, Skipped:     0, Total:     2, Duration: 10 s - Infra.Tests.dll (net10.0)
   ```

Things to note while creating your own tests:

- `BicepVersion = "0.50.24"` fixes the version of Bicep CLI and ensures consistent results across different machines. It gets downloaded to `~/.bicep/bin` on first run.
- The factory is managed by the user. Make sure to dispose pooled factory at the end of test or fixture. For bigger test suites it is possible to share one factory per test class to avoid starting CLI for each test.
- Type lookup in `GetArmResourceOfType` is case insensitive. The property path `/properties/allowBlobPublicAccess` is case sensitive RFC 6901 JSON Pointer.
- Outputs are stored in `snapshot.Outputs` by their name as JSON values. `storageAccountId` is present.

### Make it fail on purpose

Up until now, I have shown that the test works when `allowPublicAccess` is `false`. Now I want to show what happens if I make it `true`.

1. Change the parameter in `infra/main.bicepparam` to `true`:

   ```bicep
   param allowPublicAccess = true
   ```

2. Run the tests again:

   ```powershell
   dotnet test ./tests/Infra.Tests
   ```

   This time, the test `Storage_disallows_public_blob_access` will fail on `Assert.IsFalse` while the rest of the tests pass. Here is the output (stack trace truncated):

   ```text
     Failed Storage_disallows_public_blob_access [1 s]
     Error Message:
      Assertion failed. Expected condition to be false.

   actual: true

   Assert.IsFalse(storage.GetRequiredBoolProperty("/properties/allowBlobPublicAccess"))
     Stack Trace:
        at StorageTests.Storage_disallows_public_blob_access() in ...\tests\Infra.Tests\StorageTests.cs:line 41

   Failed!  - Failed:     1, Passed:     1, Skipped:     0, Total:     2, Duration: 2 s - Infra.Tests.dll (net10.0)
   ```

   One thing I really like about MSTest 4 is the ability to print the assertion expression so you can easily see what went wrong.

3. Change the parameter back to `false`.

If you have a mistake in your JSON Pointer you will not get the error above but an exception. Here are some possibilities from [`SnapshotExtensions.cs`][19]:

| What is wrong                                            | What you get                |
|----------------------------------------------------------|-----------------------------|
| The path does not exist, `/properties/allowBlobPublic`   | `KeyNotFoundException`      |
| The pointer does not start with `/`                      | `ArgumentException`         |
| The value is of different json type e.g. string for bool | `InvalidOperationException` |
| The value is JSON null and using Required accessor       | `JsonException`             |
| The value is incorrect                                   | An assertion failure        |

In case of `KeyNotFoundException` I would first verify the spelling/case of the pointer and then look into the snapshot to see if the property exists.

I have already covered [Pester][04] extensively on this blog. Should I add C# and another SDK to my PowerShell project just to figure out if something has changed? Probably not. The Bicep CLI can do that for me. However, for things like this I prefer using the typed snapshot and accessors over doing it in Pester myself.

## Catching a change I didn't write a test for

None of the tests reference `id-bicep-testing`; however, the snapshot does. By keeping a copy of the snapshot in source control, I am able to look at the subsequent snapshot and identify the difference.

This is used as the base for the [`bicep snapshot` command][20], which performs the same evaluation as the framework but is available generally from Bicep CLI 0.41.2 and does not require .NET.

1. Create the baseline using the same stand-ins as the tests:

   ```powershell
   bicep snapshot infra/main.bicepparam `
     --mode overwrite `
     --subscription-id 00000000-0000-0000-0000-000000000001 `
     --resource-group test-rg `
     --location eastus
   ```

   This will create a file called `main.snapshot.json` beside the parameter file.

2. View the file and check it against the code. This is the expected output for the given input.

   My output is as follows. Note that the stand-ins are present in all IDs and also the identity, even though it is not referenced in any test:

   ```json
   {
     "predictedResources": [
       {
         "id": "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg/providers/Microsoft.Storage/storageAccounts/<storage-account-name>",
         "type": "Microsoft.Storage/storageAccounts",
         "name": "<storage-account-name>",
         "apiVersion": "2023-05-01",
         "location": "eastus",
         "sku": {
           "name": "Standard_LRS"
         },
         "kind": "StorageV2",
         "properties": {
           "allowBlobPublicAccess": false
         }
       },
       {
         "id": "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing",
         "type": "Microsoft.ManagedIdentity/userAssignedIdentities",
         "name": "id-bicep-testing",
         "apiVersion": "2023-01-31",
         "location": "eastus"
       }
     ],
     "diagnostics": [],
     "outputs": {
       "storageAccountId": "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg/providers/Microsoft.Storage/storageAccounts/<storage-account-name>"
     }
   }
   ```

3. Check against the baseline both locally and in the pipeline:

   ```powershell
   bicep snapshot infra/main.bicepparam `
     --mode validate `
     --subscription-id 00000000-0000-0000-0000-000000000001 `
     --resource-group test-rg `
     --location eastus
   ```

   The validate mode does an in memory comparison and does not overwrite the baseline. It will return an exit code of 1 if the resources are different or if the baseline is missing. In my case with a non changed file it returned 0 and produced no output.

I use the validate mode in the pipeline and the overwrite mode on my local machine. If the validation fails then I should look at the diff first. If I intended to make the change then I should regenerate the baseline, look at it and commit it together with the Bicep change. I wouldn't want the pipeline to overwrite it for me.

Make sure to use the same version of the CLI and the same stand-ins on both sides. Just changing the subscription ID will change all the resource IDs in this example. Also be careful not to include any secrets in the input as they may be included in the file you commit.

For testing expressions and functions without even having to write them into a file see [How to safely test your IaC functions and types with Bicep console][05].

## Would the stack delete or detach the identity?

Now I can disconnect my network cable and with the tools already installed repeat all three checks. To check what would happen to the identity I need Azure.

A normal deployment what-if is not aware of which resources are managed by the stack so it cannot tell me if the stack would delete or detach one of them. Instead I use [stack what-if][21].

One thing that caught my attention was the requirement to give a name to the result. This is different from a normal what-if as it creates an Azure resource `Microsoft.Resources/deploymentStacksWhatIfResults` which is linked to the stack via `properties.deploymentStackResourceId`. This leads to some interesting implications:

- The result is kept for the retention period you specify and can be shown, listed and deleted.
- The result is not deleted when the stack is updated or deleted. I verified this by deleting my stack and seeing that all eight results I created against it were still present.
- Up to 800 results can be stored in a scope.
- The stack does not need to exist yet. In this case the what-if will report the stack as new.

### Create the result

```powershell
$subscriptionId = az account show --query id --output tsv
$stackId = "/subscriptions/$subscriptionId/resourceGroups/rg-bicep-testing/providers/Microsoft.Resources/deploymentStacks/stack-storage"

az stack-whatif group create `
  --name 'whatif-local-001' `
  --resource-group 'rg-bicep-testing' `
  --stack-id $stackId `
  --template-file 'infra/main.bicep' `
  --parameters 'infra/main.bicepparam' `
  --action-on-unmanage 'deleteResources' `
  --deny-settings-mode 'denyDelete' `
  --retention-interval 'PT3H'
```

In the above command, `--stack-id` is the ID of `stack-storage`.
The name of the result is given by `--name` which in this case is `whatif-local-001`. This is the name I will use to read the result.

The parameters file is given by `--parameters` which is the `.bicepparam` file.
The examples I have seen so far only use a JSON parameter file. I have looked at the source of Azure CLI 2.94.1, and `az stack-whatif` uses the same code as `az stack group create` to prepare the template and parameters. This code creates a `.bicepparam` file using the Bicep CLI. When using a `.bicepparam` file, the `--template-file` has to be a `.bicep` file.

This is the output before the stack was created (without the legend of the symbols at the top):

```text
Changes to Stack /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Resources/deploymentStacks/stack-storage:
+ DenySettings.Mode: "DenyDelete"
+ DenySettings.ApplyToChildScopes: "False"

Changes to Managed Resources:

Azure
  + /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing [2023-01-31]
    ~ Management Status: "notManaged" => "managed"
    ~ Deny Status: "none" => "denyDelete"
    + location: "westeurope"
  + /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name> [2023-05-01]
    ~ Management Status: "notManaged" => "managed"
    ~ Deny Status: "none" => "denyDelete"
    + kind: "StorageV2"
    + location: "westeurope"
    + sku: {
        "name": "Standard_LRS"
      }
    + properties: {
        "allowBlobPublicAccess": false
      }

Diagnostics (1):

INFO: [NoStackDeployedYet]
  Message: No noise has been removed from this what-if result because the associated deployment stack has not been deployed yet. Deploy the deployment stack to generate the noise baseline used for noise removal.
```

> [!WARNING]
> There is a discrepancy between the sources about the retention interval. The Learn article states that it "must be between `PT1H` (one hour) and `PT3H` (three hours)". The Azure CLI reference states "between 1 day and 30 days" and uses `P5D`. The help of Azure CLI 2.94.1 also states this.

I contacted Azure and they accepted `PT4H`, `P1D` and `P5D` and kept the retention interval as specified. `PT30M` and `P31D` were rejected with the following error:

```text
ERROR: {"code": "DeploymentStackInvalidRetentionInterval", "message": "The retention interval '00:30:00' is invalid. It must be between 1 hour and 30 days."}
```

As of 21 December 2026 the retention interval is between one hour and 30 days. I used `PT3H` for this example. I did not wait to see if the result was removed after three hours.

### Read the result

The `create` command displays property changes. When using `show` to inspect someone else's whatif run you can request property changes like this:

```powershell
az stack-whatif group show `
--name 'whatif-local-001' `
--resource-group 'rg-bicep-testing' `
--with-property-changes true
```

Testing the two options against the output of the first change in the end of this article changing `allowPublicAccess` to `true`:

Using `az stack-whatif group show` without the option `--with-property-changes` for a storage account returns:

```text
~ /subscriptions//resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/
= Management Status: "managed"
= Deny Status: "denyDelete"
```

Using the option `--with-property-changes` adds the API version in brackets and the important line:

```text
~ /subscriptions//resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/ [2023-05-01]
= Management Status: "managed"
= Deny Status: "denyDelete"
~ properties.allowBlobPublicAccess: False => True
```

All resources have one of the following change types:

| Change type   | What it means                                                      |
|---------------|--------------------------------------------------------------------|
| `Create`      | The resource does not exist and is created                         |
| `Modify`      | The resource exists and some properties change                     |
| `NoChange`    | The resource exists and is not changed                             |
| `Delete`      | `actionOnUnmanage` deletes: removed from the stack and deleted     |
| `Detach`      | `actionOnUnmanage` detaches: removed from the stack, kept in Azure |
| `Unsupported` | The resource is not supported for what-if evaluation               |

Both `Management Status` and `Deny Status` are available for all resources as seen above.

After you have finished inspecting the whatif result you can remove it with:

```powershell
az stack-whatif group delete --name 'whatif-local-001' --resource-group 'rg-bicep-testing' --yes
```

### Noise reduction

One thing to try is to take a template and do a what-if on the same files right away. There should be no changes. However, there could be differences due to default values being added by the resource provider or different representations of a property.

For stacks deployed or updated on or after 13 August 2026, Azure will maintain a what-if baseline at the time of deployment which will be used to eliminate some of the noise. This is not the same as the snapshot I took and put into source control, and it does not eliminate all the noise.

I experienced both. The initial what-if (before the stack was deployed) gave the diagnostic `NoStackDeployedYet` as shown above. The subsequent what-if on the same files after the deployment only had `=` lines and no diagnostic.

### What is not guaranteed by a what-if

When doing a what-if prior to deploying, I remember the following from Microsoft's [article on deployment gates][10]:

- "A successful what-if request only means the operation completed. An empty change list doesn't prove that all resources were analyzed, and a `Modify` result doesn't establish that the change is nondestructive."
- "What-if is not a plan that is saved and executed by ARM." If anything changes (code, parameters, or target) after the what-if, it will be outdated.
- What-if logs may include sensitive information such as resource properties.

The stack what-if has the same limitations as the deployment what-if. Resources may appear as changed because of expressions that cannot be evaluated (e.g., `reference()`), nondeterministic functions, secure values, unsupported types, or short-circuiting.

Another thing to note is that if you lock the resource group to read-only, then the creation of the what-if result will fail with `ScopeLocked`. You are not asking Azure to modify the storage account, but you are asking it to create a resource.

### Permissions

According to the [stack what-if documentation][21] the following permissions are required for the identity performing the what-if:

- Read permission on the stack and its managed resources.
- `Microsoft.Resources/deploymentStacksWhatIfResults/write` to create the what-if result.
- `Microsoft.Resources/deploymentStacks/manageDenySetting/action` if deny settings are used in the what-if request.

In addition, the [gates article][10] mentions `Microsoft.Resources/deploymentStacksWhatIfResults/whatIf/action`. I looked into the Azure CLI source code to understand why. The `az stack-whatif group create` command first creates the what-if result and then requests it again with the property changes. The second request requires the additional action. The `Verify` step also requires `Microsoft.Resources/deploymentStacksWhatIfResults/delete` to delete the result.

By default, what-if validates that the user has update permission on the resources in the template. With `--validation-level ProviderNoRbac` it validates read permission instead. But it still requires write permission to create the what-if result.

My suggestion for the permissions on the resource group would be:

- **Preview**: Reader and a custom role with the above mentioned permissions for the what-if results and `manageDenySetting/action`.
- **Deployment**: Contributor on the resources and Azure Deployment Stack Owner for the deny assignments.

I used my own account for the commands above. I have not tested `ProviderNoRbac` with the above limited permissions.

## The Azure DevOps pipeline: check, test, preview, approve, deploy

There is no approval defined in the YAML between `Preview` and `Deploy`. I have defined it on the `storage-production` environment. This is the first environment in the pipeline that needs an approval.

![Figure 2: Five stages and an approval which is not in the YAML][06]

### Why not using BicepDeploy@0 for the preview

I initially tried to use `BicepDeploy@0` for both stages, but there were two conflicting answers about the possibility of doing a what-if on a stack with this task:

- In the task description, it says: "Deployment supports: create, validate, whatIf. Deployment Stack supports: create, validate, delete." And the input `validationLevel` is only for `type = deployment`.
- In the gates article, there is an example of `BicepDeploy@0` with `type: deploymentStack` and `operation: whatIf`. It also mentions that in the released version of the task, the validation level is not taken into account for a stack what-if, and it will be executed at the default `provider` level and require write access.

Since I could not test it in a pipeline, I looked at the code. [Version 0.283.0 of the task][26] is using `@azure/bicep-deploy-common` 0.6.7, which was released after [support for stack what-if was added][25] in October 2026. So this matches the gates article.

I ended up using `az stack-whatif` for the preview stage because it allows me to specify `ProviderNoRbac` and to name the result in a way that the approver can easily find it.

### Configuring the approval

To configure the approval in Azure DevOps, [configure the approval][27] prior to running the pipeline:

1. Navigate to **Pipelines** > **Environments** and create an environment called `storage-production`.
2. On the tab **Approvals and checks** click on **+** and then on **Approvals**.
3. Define the approvers, the instructions on where to find the preview and the timeout.

If the approval is not given within the timeout Azure DevOps will skip the stage. Also pay attention to the other timeout.

The YAML below keeps the what-if result for three hours. If you normally do your deployment approvals the next morning you should increase the retention time of the result. If the target has changed in the mean time you should re-run the preview.

### Pipeline

This is the content of the file `azure-pipelines.yml`. Replace `` and the two service connection names. `Preview` and `Verify` are using ``. Only `Deploy` uses `<deployment-service-connection>`, and only after approval.

```yaml
trigger:
  branches:
    include:
      - main

pool:
  vmImage: ubuntu-latest

variables:
  bicepVersion: '0.50.24'
  subscriptionId: <subscription-id>
  resourceGroupName: rg-bicep-testing
  stackName: stack-storage
  whatIfName: whatif-$(Build.BuildId)

stages:
  - stage: Checks
    displayName: Local checks
    jobs:
      - job: Lint
        steps:
          - bash: |
              set -euo pipefail
              curl -Lo bicep "https://github.com/Azure/bicep/releases/download/v$(bicepVersion)/bicep-linux-x64"
              chmod +x bicep
              sudo mv bicep /usr/local/bin/bicep
              bicep --version
            displayName: Install the Bicep CLI

          - bash: |
              set -euo pipefail
              bicep lint --pattern './infra/**/*.bicep'
              bicep lint --pattern './infra/**/*.bicepparam'
            displayName: Lint Bicep and parameter files

          - bash: |
              set -euo pipefail
              bicep snapshot infra/main.bicepparam \
                --mode validate \
                --subscription-id 00000000-0000-0000-0000-000000000001 \
                --resource-group test-rg \
                --location eastus
            displayName: Validate the snapshot baseline

  - stage: Tests
    displayName: Unit tests
    dependsOn: Checks
    jobs:
      - job: Test
        steps:
          - task: UseDotNet@2
            displayName: Install the .NET 10 SDK
            inputs:
              packageType: sdk
              version: 10.x

          - script: dotnet test ./tests/Infra.Tests
            displayName: Run the infrastructure tests

  - stage: Preview
    displayName: Stack what-if
    dependsOn: Tests
    jobs:
      - job: WhatIf
        steps:
          - task: AzureCLI@2
            displayName: Create the what-if result
            inputs:
              azureSubscription: <preview-service-connection>
              scriptType: bash
              scriptLocation: inlineScript
              inlineScript: |
                set -euo pipefail
                stackId="/subscriptions/$(subscriptionId)/resourceGroups/$(resourceGroupName)/providers/Microsoft.Resources/deploymentStacks/$(stackName)"

                az stack-whatif group create \
                  --name "$(whatIfName)" \
                  --resource-group "$(resourceGroupName)" \
                  --stack-id "$stackId" \
                  --template-file infra/main.bicep \
                  --parameters infra/main.bicepparam \
                  --action-on-unmanage deleteResources \
                  --deny-settings-mode denyDelete \
                  --retention-interval PT3H \
                  --validation-level ProviderNoRbac \
                  --no-color

  - stage: Deploy
    displayName: Deploy the stack
    dependsOn: Preview
    jobs:
      - deployment: Stack
        environment: storage-production
        strategy:
          runOnce:
            deploy:
              steps:
                - checkout: self

                - task: BicepDeploy@0
                  name: deploy
                  displayName: Create or update the stack
                  inputs:
                    azureResourceManagerConnection: <deployment-service-connection>
                    type: deploymentStack
                    operation: create
                    name: $(stackName)
                    scope: resourceGroup
                    subscriptionId: $(subscriptionId)
                    resourceGroupName: $(resourceGroupName)
                    templateFile: infra/main.bicep
                    parametersFile: infra/main.bicepparam
                    actionOnUnmanageResources: delete
                    actionOnUnmanageResourceGroups: detach
                    denySettingsMode: denyDelete
                    bicepVersion: $(bicepVersion)

                - script: echo "Storage account $(deploy.storageAccountId)"
                  displayName: Show the output of the template

  - stage: Verify
    displayName: Verify and clean up
    dependsOn: Deploy
    jobs:
      - job: Verify
        steps:
          - task: AzureCLI@2
            displayName: Show what the stack manages
            inputs:
              azureSubscription: <preview-service-connection>
              scriptType: bash
              scriptLocation: inlineScript
              inlineScript: |
                set -euo pipefail
                az stack group show \
                  --name "$(stackName)" \
                  --resource-group "$(resourceGroupName)" \
                  --query "resources[].{resource:id, status:status, denyStatus:denyStatus}" \
                  --output table

                az stack-whatif group delete \
                  --name "$(whatIfName)" \
                  --resource-group "$(resourceGroupName)" \
                  --yes
```

[The pipeline that tests, previews and deploys](files/azure-pipelines.yml)

For my local run I used `az stack group create` with the same stack settings instead of `BicepDeploy@0`. I also did the verify and what if steps locally. Below is the output from the deployment.

### Things to verify prior to running

- **Stack configuration.** The CLI command `deleteResources` has the following configurations in the task: `actionOnUnmanageResources: delete` and `actionOnUnmanageResourceGroups: detach`. They are configured with `denyDelete`. If not, there might be a mismatch where one approves detachment and another deploys deletion.
- **Output is based on the build.** The approver will look for `whatif-` in the output of the stage `Preview` and will be able to fetch it by that name if kept.
- **Task comes bundled with Bicep CLI.** It won’t deploy the separate Bicep CLI to previous tasks even when you specify `bicepVersion` for the task. That’s why the first stage has to install it. Make sure they have the same version.
- **More permissions required for deny settings.** Besides having Contributor permission, to support anything other than `none` mode, the deployment principal should also have `Microsoft.Resources/deploymentStacks/manageDenySetting/action` like Azure Deployment Stack Owner.
- **Column `id` doesn't exist.** When querying for table data, Azure CLI does not include a column named `id`; hence, in the stage `Verify`, the column is referred to as `resource`. Initially, I had used `id:id,` and the resulting table contained just the status and deny status columns. After changing it to `resource`, post my deployment, the table looked like this:

  ```text
  Resource                                                                                                                                      Status    DenyStatus
  --------------------------------------------------------------------------------------------------------------------------------------------  --------  ------------
  /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing  managed   denyDelete
  /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name>           managed   denyDelete
  ```

- **Template outputs are step output variables.** Outputs defined in the template are available as output variables of the step i.e., `$(stepName.outputName)`
- **Do not enable bypassStackOutOfSyncError.** Microsoft: "Don't use this switch by default."
- **Same content as reviewed.** Same version, parameters, compiler version and target and not latest from a branch.

Read about how to do deployments without Azure DevOps or Azure CLI here [Native Bicep deployments using Bicep's CLI][07]

## Two modifications tested against all checks

After deploying the stack and checking in the baseline, I made two modifications separately. I manually executed all the checks to see what would happen if those were part of a pipeline and a failure occurred.

### Modify a property

1. In `infra/main.bicepparam`, modify `allowPublicAccess` to `true`.
2. **Lint** check still passes. File is valid.
3. **Snapshot baseline** check fails. Below is the output I received from Bicep CLI 0.50.24 with an exit code of 1:

   ```text
   Snapshot validation failed. Expected no changes, but found the following:

   Scope: /subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg

     ~ Microsoft.Storage/storageAccounts/<storage-account-name>
       ~ properties.allowBlobPublicAccess: false => true
   ```

4. **The unit test** `Storage_disallows_public_blob_access` is failing. Even if I modify the baseline to allow this change the test is still failing.
5. **The stack what-if** shows `Modify` for the current storage account. See the last line:

   ```text
   Changes to Managed Resources:

   Azure
     = /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing [2023-01-31]
       = Management Status: "managed"
       = Deny Status: "denyDelete"
     ~ /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name> [2023-05-01]
       = Management Status: "managed"
       = Deny Status: "denyDelete"
       ~ properties.allowBlobPublicAccess: False => True
   ```

### Removing a managed resource

1. Change `allowPublicAccess` to `false` and delete the `identity` resource from `infra/main.bicep`.
2. **Lint** is still passing.
3. **Both unit tests are passing**. Storage account is unchanged.
4. **Snapshot validation is failing**. This is the resource that is not present in the prediction:

   ```text
   Snapshot validation failed. Expected no changes, but found the following:

   Scope: /subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg

     - Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing

         id:         "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing"
         type:       "Microsoft.ManagedIdentity/userAssignedIdentities"
         name:       "id-bicep-testing"
         apiVersion: "2023-01-31"
         location:   "eastus"
   ```

5. If you intended to remove the identity then check the diff and re-generate the baseline and commit it with the change. Else restore the identity.
6. **The stack what-if** shows the identity as `Delete` since the preview uses `deleteResources`. It would show `Detach` with `detachAll`.

   I tried both. Using `deleteResources` the identity showed up with a `-` and a list of resources that would be deleted at the end:

   ```text
   Changes to Managed Resources:

   Azure
     - /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing
       ~ Management Status: "managed" => "notManaged"
       ~ Deny Status: "denyDelete" => "none"
     = /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name> [2023-05-01]
       = Management Status: "managed"
       = Deny Status: "denyDelete"

   Deleting - Resources Marked for Deletion 1 total:

   Azure
     - /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing
   ```

   Using `detachAll` the same identity showed up with a `v` for `Detach` and there was no list at the end:

   ```text
   Changes to Managed Resources:

   Azure
     v /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing
       ~ Management Status: "managed" => "notManaged"
       ~ Deny Status: "denyDelete" => "none"
     = /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name> [2023-05-01]
       = Management Status: "managed"
       = Deny Status: "denyDelete"
   ```

7. Make sure you understand which of the above you are seeing before you approve. If you were expecting the identity to remain in Azure and see `Resources Marked for Deletion` then you should reject the deployment.
8. Once the deployment is approved `Verify` will show the resources that are managed by the stack. The identity will not be present in either case.

This part is quite subtle. If you are interested in checking if the identity is still there then you cannot do so by inspecting the stack after the deployment. You need to inspect the identity itself.

## What each check is able to verify

| Check             | The question it answers                                      | The question it leaves open                                   |
|-------------------|--------------------------------------------------------------|---------------------------------------------------------------|
| Lint              | Does it compile, and does it follow the rules set to error?  | Does it say what I mean?                                      |
| Unit assertions   | Does the prediction follow the rules I wrote down?           | What about everything I wrote no rule for? What is in Azure?  |
| Snapshot baseline | Does the prediction differ from what was reviewed?           | Is the difference wrong? Will it deploy?                      |
| Stack what-if     | What would this update create, modify, detach or delete?     | Was everything analyzed? Will the deployment succeed?         |
| Approval          | Does a person accept this commit, target and preview?        | Is the preview still current at the moment of the deployment? |
| Deployment        | Did Azure Resource Manager complete the update of the stack? | Does the application work?                                    |
| Verification      | Does the stack manage what I expect, with the deny status?   | Does the data plane behave? Deny settings do not reach it.    |

If I had to choose an additional check on top of `bicep lint` then I would go for the snapshot baseline. It is generally available, requires only the Bicep CLI, and I found the single case where I did not have a test.

I would also consider using the experimental framework (at a fixed version) to enforce some rules even if the baseline is updated. For example, public blob access.

For the approval check, I would like to have the stack what-if. From the pull request, I can see that you removed the identity from the file, but I would like to be sure before clicking **Approve** that you did not intend to remove it from Azure too.

---

## Sources

- [Pull request 20574: Add NuGet package for Bicep testing framework][12]
- [Bicep v0.50.24 release notes][09]
- [Azure.Bicep.Testing.Framework package guide][08]
- [Azure CLI release notes][13]
- [Bicep CLI commands][14]
- [Validate Bicep changes and gate deployments][10]
- [Azure Deployment Stacks: Create and deploy with Bicep][15]
- [Known issues for deployment stacks][11]
- [Azure.Bicep.Testing.Framework on NuGet][16]
- [AnthonyCMartin.BicepTesting on NuGet][17]
- [BicepTestHelper.cs in Bicep v0.50.24][18]
- [SnapshotExtensions.cs in Bicep v0.50.24][19]
- [Test Bicep changes with snapshots][20]
- [Deployment Stacks what-if and drift detection][21]
- [az stack-whatif group][22]
- [Azure permissions for Management and governance][23]
- [BicepDeploy@0: Bicep Deploy v0 task][24]
- [Pull request 327 of Azure/bicep-deploy: Add What-If support for deployment stacks][25]
- [package.json of the task BicepDeployV0][26]
- [Pipeline deployment approvals][27]
- [The Ubuntu 24.04 image of the hosted agents][28]

<!-- Link reference definitions -->
[01]: /deploying-bicep-from-azure-devops-with-the-new-bicepdeploy-0-task/
[02]: /getting-started-with-biceps-json-rpc-library-a-practical-guide/
[03]: images/snapshot-evaluation.png
[04]: /how-to-execute-pester-tests-in-parallel-with-pester-6-0/
[05]: /how-to-safely-test-your-iac-functions-and-types-with-bicep-console/
[06]: images/pipeline.png
[07]: /native-bicep-deployments-using-biceps-cli/
[08]: https://github.com/Azure/bicep/blob/v0.50.24/src/Bicep.Testing.Framework/PACKAGE.md
[09]: https://github.com/Azure/bicep/releases/tag/v0.50.24
[10]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/validation-deployment-gates
[11]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deployment-stacks-known-issues
[12]: https://github.com/Azure/bicep/pull/20574
[13]: https://learn.microsoft.com/en-us/cli/azure/release-notes-azure-cli?view=azure-cli-latest
[14]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/bicep-cli
[15]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deployment-stacks
[16]: https://www.nuget.org/packages/Azure.Bicep.Testing.Framework
[17]: https://www.nuget.org/packages/AnthonyCMartin.BicepTesting/
[18]: https://github.com/Azure/bicep/blob/v0.50.24/src/Bicep.Testing.Framework/BicepTestHelper.cs
[19]: https://github.com/Azure/bicep/blob/v0.50.24/src/Bicep.Testing.Framework/SnapshotExtensions.cs
[20]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/snapshots
[21]: https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/deployment-stacks-what-if
[22]: https://learn.microsoft.com/en-us/cli/azure/stack-whatif/group?view=azure-cli-latest
[23]: https://learn.microsoft.com/en-us/azure/role-based-access-control/permissions/management-and-governance
[24]: https://learn.microsoft.com/en-us/azure/devops/pipelines/tasks/reference/bicep-deploy-v0?view=azure-pipelines
[25]: https://github.com/Azure/bicep-deploy/pull/327
[26]: https://github.com/microsoft/azure-pipelines-tasks/blob/master/Tasks/BicepDeployV0/package.json
[27]: https://learn.microsoft.com/en-us/azure/devops/pipelines/process/approvals?view=azure-devops
[28]: https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2404-Readme.md
