---
title: "How to test Bicep and deploy it with deployment stacks"
status: draft            # published puts the post on the site
tags: ["Bicep", "Azure DevOps", "Azure", ".NET"]
custom_excerpt: "Anthony Martin's experimental Bicep testing framework shipped with Bicep v0.50.24. Here is where it fits: unit tests, snapshot baselines, a stack what-if, an approval and a deployment stack with BicepDeploy@0, on one storage account."       # shown in lists instead of the first words of the post
# feature_image: images/cover.png
# featured: true
feature_image: images/cover.jpg
---

Even if the Bicep file will compile and pass the linter there are actions which can be taken such as enabling public blob access or removing a resource from the deployment.

On 21 November 2026 Anthony Martin merged pull request 20574 to the Bicep repository which introduces `Azure.Bicep.Testing.Framework`, a .NET library to enable unit testing of the predicted resources from a Bicep file without having to deploy. On 15 December 2026 it shipped with Bicep v0.50.24, and the package is on NuGet since that day.

Important notes:

This is an experimental and not officially supported package. More on this later.

The framework is used as part of a larger process described in this article using a single storage account as an example.

In this article you will learn how to:

- Understand how a valid Bicep file can result in an unintended change.
- How to use a deployment stack and the options of detach vs delete.
- How to create an MSTest test against a snapshot of a storage account and force it to fail.
- How to compare a snapshot against a baseline in source control.
- How to do a stack what-if of a stack update and what information it provides.
- How to use all of this in an Azure DevOps pipeline with approval and `BicepDeploy@0`.

> [!NOTE]
> I ran the tests and the snapshot commands on my own machine, Windows 11 with .NET SDK 10.0.303 and Bicep CLI 0.50.24. The stack what-ifs and the deployment of the stack I ran from the same machine with Azure CLI 2.94.1, in a resource group of my own subscription that I deleted afterwards. The output below is what I got, with the names of my subscription and storage account replaced by placeholders. The pipeline I have not run end to end in Azure DevOps. Where I checked a part of it in another way, I say how. The sources are at the end of the article.

## Prerequisites

- The .NET 10 SDK. The package targets .NET 10.
- The standalone Bicep CLI, version 0.41.2 or later for the `snapshot` command. I pin 0.50.24, the latest release at the time of writing.
- Azure CLI 2.89.0 or later. Deployment stacks work from 2.61.0, but `az stack-whatif` only came with 2.89.0, in August 2026. My own machine still had 2.83.0, which does not know the command at all. The Microsoft-hosted `ubuntu-latest` image had 2.93.0 when I checked, so the pipeline below has it.
- An Azure DevOps project with two Azure Resource Manager service connections, and a resource group. I use `rg-bicep-testing` for the resource group and `stack-storage` for the stack in every command.

## Why valid Bicep can still describe an unintended change

Start simple. A spell checker tells you that every word in a letter is spelled right. It does not tell you that the letter says the wrong thing.

`bicep lint` is the spell checker. It reports compile errors, checks parameter values against their template and runs the linter rules. It returns exit code 1 only when a diagnostic has the error level, so a warning does not fail the step.

Now the concrete case. This line is valid, and it passes the linter in both of its forms:

```bicep
param allowPublicAccess = true
```

It is up to you to decide if `true` is what you intended. Same thing happens when you remove a resource from the file: the file is smaller and still valid.

The difference is that a letter is just read while a Bicep file is applied to something that already exists in Azure and therefore can be used to create, modify or remove resources.

Therefore there are four questions that need to be answered by separate checks:

1. Does it compile? The linter.
2. Does it say what I mean? Unit tests.
3. Did it change from what was approved? A snapshot baseline.
4. What will it do to what exists? A stack what-if.

## Deployment stacks: managed resources, detach or delete, and deny settings

A deployment stack is a resource of the type `Microsoft.Resources/deploymentStacks` that manages a group of resources as one unit. The template that you provide to the stack determines the resources that it will manage.

Imagine a guest list at the door. The stack maintains the guest list. If you remove someone from the guest list then either the person remains in the building but is no longer on the guest list or the person is kicked out.

These are the two possibilities of `actionOnUnmanage`:

| Value             | What happens to a resource that is no longer in the template |
| ----------------- | ------------------------------------------------------------ |
| `detachAll`       | It stays in Azure, and the stack stops tracking it           |
| `deleteResources` | It is deleted. Resource groups are detached                  |
| `deleteAll`       | It is deleted, and so are managed resource groups            |

These are obtained from Microsoft's article on deployment stacks. By default, a stack detaches and does not delete.

In the example if I remove the storage account from the template in `detachAll` then the storage account and its data will remain but unmanaged. In `deleteResources` the storage account will be removed on the next update of the stack.

Deny settings act as a bouncer. There are different modes, `none`, `denyDelete` and `denyWriteAndDelete`, that prevent other principals from removing or modifying the resources managed by the stack.

Where the analogy fails:

- Deny settings apply to control plane operations only, not the data plane. `denyDelete` on the storage account does not stop anyone with data access from deleting blobs.
- They apply to resources the template creates explicitly, not to implicitly created ones.
- By default they do not protect child resources that the stack does not manage. `--deny-settings-apply-to-child-scopes` changes that.
- Deleting the resource group bypasses the deny assignments of a stack at resource group scope, and deletes the stack and its resources.
- Moving a managed resource to another resource group removes its protection.
- You can exclude five principals at most, and a sixth does not return an error. Exclude a group instead.

There are two built in roles. Azure Deployment Stack Contributor can manage stacks but cannot create or delete deny assignments. Azure Deployment Stack Owner can.

In my post on [deploying Bicep from Azure DevOps with the new BicepDeploy@0 task][01] I advised to start with `detach`, so the resources stay alive when they drop out of the template. I still think that is the right first step for a stack that takes over resources that already exist. In this article I use `deleteResources` on purpose: I want the preview to show a delete before anybody approves it. The resource that goes in the sample holds no data, so nothing is lost when it does.

## The sample: one storage account, one parameter file

This is taken from the example in the package guide of the framework.

I have added a parameter for the name, a second resource and an output. The second resource is needed to have something to remove later. I went with a user-assigned managed identity: it costs nothing and has no data in it.

Here is the structure:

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

1. Save this as `infra/main.bicep`:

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

2. Save this as `infra/main.bicepparam`:

   ```bicep
   using 'main.bicep'

   param storageAccountName = '<storage-account-name>'
   param allowPublicAccess = false
   ```

Both files compile and pass the linter without a single warning on Bicep CLI 0.50.24. A storage account name has to be unique in all of Azure, so replace `<storage-account-name>` with a name of your own, here and in the test below.

## Anthony Martin's testing framework, and how snapshot evaluation works

First the status, since a merged pull request is not a package yet.

- **Merged and released.** The pull request was merged into `main` on 21 November 2026. Bicep v0.50.24, released on 15 December 2026, is the first release that contains it.
- **On NuGet.** `Azure.Bicep.Testing.Framework` 0.50.24 is on NuGet since 15 December 2026, so the `dotnet add package Azure.Bicep.Testing.Framework` from the guide works now.
- **Experimental and unsupported.** The guide says: "Experimental and not officially supported. This package is maintained in the Bicep repository, but provides no support SLA or compatibility guarantees. Its API and snapshot behavior may change, including breaking changes, in any release." It adds that "a stable-looking version number does not imply a stable or supported API."
- **Not the same as `AnthonyCMartin.BicepTesting`.** That package is on NuGet, is an independent project and has a different API. This article is not about that one.
- **Tested in part.** The pull request reports 62 passing tests for the framework and 31 for the RPC client, and says: "Full solution build/test suite not run." Those are the author's results, not mine.

The first draft of this article told you to build the framework from a clone of the Bicep repository, because on 12 December the package was not there yet. Three days later it was. I ran the tests in this article against the package from NuGet.

Then what it does. The framework wraps the snapshot operation of the Bicep CLI's JSON-RPC interface. For those who are new to JSON-RPC in Bicep see my article in [Getting Started with Bicep's JSON-RPC Library][02]. The framework is built on the same RPC client I wrote about there, and it carries the same kind of warning: no support, and breaking changes may come with any release.

It is like a dress rehearsal of a play. It is played out completely but using substitutes like a fake subscription id, a fake resource group, some location etc. No audience, no deployment.

So in this case the substitutes are subscription `00000000-0000-0000-0000-000000000001`, resource group `test-rg` and location `eastus`. So `resourceGroup().location` turns into `eastus` and the id of the storage account turns into a real resource id which can be used by tests.

Here is what happens during one invocation as `BicepTestHelper.GetSnapshot` is defined:

1. The helper asks the factory for a client, for the CLI version or the CLI path you configured. It disposes the client when the call ends.
2. It sends the full path of the `.bicepparam` file with the stand-in values to the CLI.
3. The CLI compiles and evaluates the file, and returns predicted resources, diagnostics and outputs.
4. A resource with a parseable ARM ID becomes an `ArmSnapshotResource`, with `Id`, `Type` and `Name`. Anything else stays a generic `SnapshotResource`.

![Figure 1: How a test gets its snapshot][03]

Errors thrown are compilation, transport and malformed response errors. Evaluation diagnostics are given back as string hence the first assertion in a test is on `Diagnostics`.

What is different from the actual play: the substitutes are not Azure. As stated in the guide "These are predictions, not live resource-provider responses." Any value which is available only at runtime remains as an expression e.g. `[parameters('name')]` and if no substitutes are provided then the cli will use placeholders. Also there is no information about existing resources in the stage, so the framework doesn't look at live resources.

There are two other important points mentioned in the guide to keep in mind while writing tests:

- Snapshot evaluation needs CLI 0.36.1 or later. `ManagementGroupId` needs 0.47.16, and `ConfigPath` needs 0.48.0.
- The default factories download the configured CLI to `~/.bicep/bin`, which can need network access. `ExistingCliPath` uses a CLI that is already there.

## A complete MSTest example, with a test that fails on purpose

### Get the framework

The framework is a package now, so one command in the test project is enough:

```powershell
dotnet add package Azure.Bicep.Testing.Framework --version 0.50.24
```

It brings `Azure.Bicep.RpcClient` 0.50.24 along as a dependency, which has `PooledBicepClientFactory`.

I used the package with .NET SDK 10.0.303. It restored and built at the first try, without a clone of the Bicep repository anywhere on my machine.

### The test project

1. Save this as `tests/Infra.Tests/Infra.Tests.csproj`. The Bicep files are linked into the output folder, so the test finds them next to its own assembly:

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

   MSTest 4.5.1 is the version the Bicep repository itself pins at the moment. This is the project file I ran the tests with, as it is.

2. Save this as `tests/Infra.Tests/StorageTests.cs`. It follows the example of the guide, with the names of this article:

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

3. Run the tests:

   ```powershell
   dotnet test ./tests/Infra.Tests
   ```

   Both tests pass. My first run took 10 seconds, because it also downloaded the Bicep CLI. The runs after it took 2:

   ```text
   Passed!  - Failed:     0, Passed:     2, Skipped:     0, Total:     2, Duration: 10 s - Infra.Tests.dll (net10.0)
   ```

Some observations on the above code:

- `BicepVersion = "0.50.24"` pins the CLI, so the test gives the same answer on every machine. The first run downloads it to `~/.bicep/bin`.
- The caller owns the factory. Dispose a pooled factory at the end of the test or the fixture. In a larger suite, one factory for the whole class avoids starting a CLI for every test.
- `GetArmResourceOfType` ignores case in the type. The pointer, `/properties/allowBlobPublicAccess`, is a case-sensitive RFC 6901 JSON Pointer.
- `snapshot.Outputs` holds the outputs by name, as JSON values. `storageAccountId` is in there.

### Make it fail on purpose

If a test has never failed then it may not be possible to fail it.

1. In `infra/main.bicepparam`, set the parameter to `true`:

   ```bicep
   param allowPublicAccess = true
   ```

2. Run the tests again:

   ```powershell
   dotnet test ./tests/Infra.Tests
   ```

   `Storage_disallows_public_blob_access` fails on `Assert.IsFalse`, and the other test passes. This is the output I got, with the stack trace shortened:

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

   I like that MSTest 4 prints the expression itself. You see which property failed without opening the test.

3. Set the parameter back to `false`.

Different kind of failure occurs due to typo in pointers than values and it's useful to know this when debugging failing tests. These are from `SnapshotExtensions.cs`:

| What is wrong                                          | What you get                |
| ------------------------------------------------------ | --------------------------- |
| The path does not exist, `/properties/allowBlobPublic` | `KeyNotFoundException`      |
| The pointer does not start with `/`                    | `ArgumentException`         |
| The value has another JSON type, a string for a bool   | `InvalidOperationException` |
| The value is JSON null, with a `Required` accessor     | `JsonException`             |
| The value is wrong                                     | A failed assertion          |

Only the last point relates to your infrastructure. The rest relate to your test.

**My opinion.** On this blog I have mostly written about Pester, for example in [How to execute Pester tests in parallel with Pester 6.0][04]. For a team that mostly writes PowerShell, C# is one more language in the repository and one more SDK on the agent. What you get for it is a typed snapshot, accessors that fail loudly on a wrong pointer, and one Bicep CLI process for a whole test class. If the team only wants to know that something changed, the snapshot baseline in the next section does that without any .NET at all. If it wants rules, I would rather take these C# tests than parse the snapshot JSON in Pester myself.

## Snapshot baselines, and how they differ from unit assertions

Unit test for a rule that I came up with.

Baseline detects all changes (including the ones that I didn't think of).

This is a separate feature of the Bicep CLI, generally available since version 0.41.2 and not part of the framework. They both have the same evaluation.

1. Write the baseline, with the same stand-ins as the tests:

   ```powershell
   bicep snapshot infra/main.bicepparam `
     --mode overwrite `
     --subscription-id 00000000-0000-0000-0000-000000000001 `
     --resource-group test-rg `
     --location eastus
   ```

   The command writes `main.snapshot.json` next to the parameter file.

2. Read the file, and commit it with the code. It is the expected result for this set of inputs.

   Mine looks like this. The stand-ins are in every ID, and the identity is in it too, although no test mentions it:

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

3. Validate against it, here and in the pipeline:

   ```powershell
   bicep snapshot infra/main.bicepparam `
     --mode validate `
     --subscription-id 00000000-0000-0000-0000-000000000001 `
     --resource-group test-rg `
     --location eastus
   ```

   Validate mode compares in memory, does not overwrite the baseline, and returns exit code 1 when the resources differ or the baseline is missing. Against a file that did not change, it printed nothing for me and returned 0.

Rules for a useful baseline from Microsoft's article on snapshots:

- **The same context and the same CLI version on both sides.** Another subscription ID is a difference, with no change in the code.
- **Do not overwrite a failing baseline automatically.** That "removes the opportunity to catch unintended changes."
- **No secrets in the inputs.** A snapshot file can hold evaluated values of your parameters.
- **A red check is not a verdict.** A failing validate "means the result differs from the baseline, not that the new configuration is necessarily invalid."

What is not covered by a green snapshot check: "A passing snapshot check doesn't prove a deployment will succeed, detect drift in Azure, or verify resource-provider behavior."

For testing expressions and functions without even having to write them into a file, see [How to safely test your IaC functions and types with Bicep console][05].

## Deployment-stack what-if: a result you keep, not an answer you get

First three checks are file based. This one is Azure based.

What-if of a regular deployment is an operation where you execute it and get the predicted changes but there is no storing. Stack what-if is different. It creates a resource of the type `Microsoft.Resources/deploymentStacksWhatIfResults` which you provide. The connection to the stack is through its `properties.deploymentStackResourceId` not its name.

Which leads to:

- The result stays for the retention interval you set, and you can show, list and delete it.
- It is not deleted when the stack is updated or deleted. I checked: after I deleted my stack, all eight results I had made against it were still there.
- A scope can hold up to 800 results.
- The stack does not have to exist yet. Then the what-if reports the stack itself as new.

Regular deployment what-if is not a stack preview. It doesn't know about the resources managed by the stack and therefore can't predict detachment or deletion.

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

The command requires two names as it deals with two resources: `--stack-id` is the stack to evaluate against, and `--name` is the new result.

`--parameters` takes the `.bicepparam` file. The examples I found only pass a JSON parameter file, so I read the source of Azure CLI 2.94.1. `az stack-whatif` prepares the template and the parameters with the same code as `az stack group create`, and that code builds a `.bicepparam` file with the Bicep CLI. With a `.bicepparam` file, `--template-file` has to be a `.bicep` file.

This is what I got before the stack existed, without the legend of symbols at the top:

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
> The sources disagree on the retention interval. The Learn article says it "must be between `PT1H` (one hour) and `PT3H` (three hours)". The Azure CLI reference says "between 1 day and 30 days" and uses `P5D`, and the help of Azure CLI 2.94.1 still says so.

So I asked Azure. `PT4H`, `P1D` and `P5D` were all accepted, and the result kept the interval as I gave it. `PT30M` and `P31D` were refused with the same error:

```text
ERROR: {"code": "DeploymentStackInvalidRetentionInterval", "message": "The retention interval '00:30:00' is invalid. It must be between 1 hour and 30 days."}
```

On 21 December 2026 the service took anything from one hour to 30 days, so neither source is quite right. I keep `PT3H`, which fits both. Whether a result really disappears after its interval I did not wait to see.

### Read the result

On creation of the result the output contains the changes per property. On retrieval later on you only get the changes per resource, unless you ask for more:

```powershell
az stack-whatif group show `
  --name 'whatif-local-001' `
  --resource-group 'rg-bicep-testing' `
  --with-property-changes true
```

I tried both on the result of the first change at the end of this article, where `allowPublicAccess` goes to `true`. Without `--with-property-changes` the storage account showed only this:

```text
  ~ /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name>
    = Management Status: "managed"
    = Deny Status: "denyDelete"
```

With it, the API version came back in brackets, and so did the line that matters:

```text
  ~ /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name> [2023-05-01]
    = Management Status: "managed"
    = Deny Status: "denyDelete"
    ~ properties.allowBlobPublicAccess: False => True
```

Every resource has one of these change types:

| Change type   | What it means                                                         |
| ------------- | --------------------------------------------------------------------- |
| `Create`      | The resource does not exist and is created                            |
| `Modify`      | The resource exists and some properties change                        |
| `NoChange`    | The resource exists and is not changed                                |
| `Delete`      | `actionOnUnmanage` deletes: removed from the stack and deleted        |
| `Detach`      | `actionOnUnmanage` detaches: removed from the stack, kept in Azure    |
| `Unsupported` | The resource is not supported for what-if evaluation                  |

`Management Status` and `Deny Status` are present for all resources as shown in the example above.

Remove the result if not needed anymore:

```powershell
az stack-whatif group delete --name 'whatif-local-001' --resource-group 'rg-bicep-testing' --yes
```

### Noise reduction

What-if is comparing the template against the current state and a resource provider does additions and normalizations after a deployment. Not all differences are real changes. Stacks take care of this: when you deploy or update a stack, Azure keeps the what-if of that moment as a baseline and subsequent what-if will not contain any properties that haven't changed since then.

This baseline is only available for stacks that were created or updated on or after 13 August 2026. And it still doesn't cover all false differences.

I saw both sides of it. My first result, before the stack existed, ended with the diagnostic `NoStackDeployedYet` that you can see above. After the deployment, a what-if of the same files showed only `=` lines and no diagnostic.

### What a preview does not promise

Successful preview does not mean successful or safe deployment. As Microsoft says in the article about validation and deployment gates:

- "A successful what-if request only means the operation completed. An empty change list doesn't prove that all resources were analyzed, and a `Modify` result doesn't establish that the change is nondestructive."
- "What-if isn't a saved execution plan that ARM later applies." When the code, the parameters or the live target change after the review, the preview is stale.
- What-if logs can contain resource properties and sensitive values.

Stack what-if also shares the limits of the deployment what-if. Expressions it can't evaluate, like `reference()`, nondeterministic functions and secure values, can show up as changes, and unsupported types or short-circuiting can leave resources out.

Another interesting case with storage account is that a read-only lock on the resource group results in creating a what-if result fail with `ScopeLocked` (like update or delete of the stack).

### Permissions

The user who will run the what-if is defined via the what-if article:

- Read on the stack and on the resources it manages.
- `Microsoft.Resources/deploymentStacksWhatIfResults/write`, to create the result.
- `Microsoft.Resources/deploymentStacks/manageDenySetting/action`, when the request uses deny settings.

As well as in the gates article where it mentions `Microsoft.Resources/deploymentStacksWhatIfResults/whatIf/action`. The Azure CLI needs that one too: in its source, `az stack-whatif group create` first creates the result and then asks for it again with the property changes, which is that action. To delete a result, as the stage `Verify` below does, the identity also needs `Microsoft.Resources/deploymentStacksWhatIfResults/delete`.

Out of the box the what-if will verify that the current user can update all resources specified in the template. `--validation-level ProviderNoRbac` checks read permissions instead.

No built-in role has exactly these actions, so this is what I would give the two identities. The preview identity gets Reader on the resource group, and a custom role with the four `deploymentStacksWhatIfResults` actions above and `manageDenySetting/action`. The deployment identity gets Contributor and Azure Deployment Stack Owner on the resource group: Contributor for the resources, and the Owner role for the deny assignments. I have not tried `ProviderNoRbac` with a read-only identity yet, so for that part you have the promise of the documentation and not mine.

## The Azure DevOps pipeline: checks, tests, preview, approval, deployment

There are five steps in the pipeline. There is no approval step and it's not mentioned in the file.

![Figure 2: Five stages, and an approval that is not in the YAML][06]

### Why the preview is not done with BicepDeploy@0

My setup uses `BicepDeploy@0` for deploying and Azure CLI for doing what-if. Here's how they differ:

- The task reference says: "Deployment supports: create, validate, whatIf. Deployment Stack supports: create, validate, delete." Its `validationLevel` input is only for `type = deployment`.
- The gates article shows `BicepDeploy@0` with `type: deploymentStack` and `operation: whatIf`. It adds that released versions of the task ignore the validation level for a stack what-if, so it runs at the default `provider` level and needs write access.

According to task reference I should be using: `az stack-whatif` which is supported, provides `--validation-level` and allows me to provide a custom output name.

I could not settle this with a run, so I read the source. The task is built on the package `@azure/bicep-deploy-common`, which accepts `whatIf` for a stack since October 2026. The task in the repository of Azure Pipelines, version 0.283.0, uses version 0.6.7 of that package, which came after the change. So the gates article is right that it works, and the task reference is behind. I still preview with the Azure CLI, for the validation level and for the name of the result.

Task documentation can be found here: [Deploying Bicep from Azure DevOps with the new BicepDeploy@0 task][01]

### Set up the approval

Approvals and checks are not defined in the YAML file. These are configured against a resource like an environment from the UI and block progress of a pipeline up until a step that requires said resource.

1. Go to **Pipelines** > **Environments** and create an environment named `storage-production`.
2. Open the tab **Approvals and checks**, select **+**, and then **Approvals**.
3. Add the approvers, write in the instructions where to find the preview, and set a timeout.

If the approval is not provided within the time limit then the stage is marked as skipped.

### The pipeline

Create this file as `azure-pipelines.yml`. Where `<preview-service-connection>` refers to the service connection used by the what-if identity and `<deployment-service-connection>` to that used by the deployment identity. It is recommended to use two separate identities: one that reads and previews, and one that applies and is only used after approval.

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

I have not run this pipeline end to end yet. The Azure CLI commands of the stages `Preview` and `Verify` I did run, from my own machine and with my own account instead of two identities. I deployed the stack with `az stack group create` and the same settings, instead of `BicepDeploy@0`. The three open points of my first draft are settled, too. The download address of the pinned CLI answers with the file: I checked it for v0.50.24. `dotnet test` needs no clone of the Bicep repository anymore, because the package comes from NuGet. And the preview identity can only delete the what-if result in the stage `Verify` with `Microsoft.Resources/deploymentStacksWhatIfResults/delete`, see the permissions above.

Some notes on it:

- **The same settings in the preview and in the deployment.** `actionOnUnmanage` and the deny settings change the result of a what-if, so they have to match. The CLI says `deleteResources` and the task says `actionOnUnmanageResources: delete`. `deleteResources` deletes resources and detaches resource groups, so I set `actionOnUnmanageResourceGroups: detach` on the task as well, and the two say the same. Why `deleteResources` and not `detachAll` is in my note in the section about deployment stacks.
- **The result is named after the build.** The approver finds `whatif-<build id>` in the log of the stage `Preview`, and can retrieve it by that name as long as it is retained.
- **The task brings its own Bicep CLI.** Setting `bicepVersion` on the task does not install the standalone CLI for earlier script steps, which is why the first stage installs one. Use the same version in both.
- **Deny settings need more than Contributor.** With a mode other than `none`, the deployment identity needs `Microsoft.Resources/deploymentStacks/manageDenySetting/action`, for example through the role Azure Deployment Stack Owner.
- **`id` is not a column name.** In table output the Azure CLI leaves out a column that is called `id`, so the query in the stage `Verify` calls it `resource`. My first version said `id:id`, and the table showed only the status and the deny status. With `resource`, after my deployment, it showed this:

  ```text
  Resource                                                                                                                                      Status    DenyStatus
  --------------------------------------------------------------------------------------------------------------------------------------------  --------  ------------
  /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-bicep-testing  managed   denyDelete
  /subscriptions/<subscription-id>/resourceGroups/rg-bicep-testing/providers/Microsoft.Storage/storageAccounts/<storage-account-name>           managed   denyDelete
  ```

- **Outputs become variables.** The outputs of the template are output variables of the step, `$(stepName.outputName)`.
- **`bypassStackOutOfSyncError` stays off.** Microsoft: "Don't use this switch by default."
- **Deploy what was reviewed.** The same revision, parameters, compiler version and target, and not a newer branch tip.

If you want to avoid having both Azure DevOps and Azure CLI altogether check out [Native Bicep deployments using Bicep's CLI][07].

## Two changes, followed through every check

Stack is deployed and baseline is checked-in. Two PRs now.

### Change a property

1. In `infra/main.bicepparam`, set `allowPublicAccess` to `true`.
2. **Lint** stays green. The file is valid.
3. **The snapshot baseline** goes red. This is the output I got from Bicep CLI 0.50.24, with exit code 1:

   ```text
   Snapshot validation failed. Expected no changes, but found the following:

   Scope: /subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/test-rg

     ~ Microsoft.Storage/storageAccounts/<storage-account-name>
       ~ properties.allowBlobPublicAccess: false => true
   ```

4. **The unit test** `Storage_disallows_public_blob_access` goes red, when the stage is reached. In the pipeline above it is not: the baseline fails first.
5. Suppose somebody overwrites the baseline and removes the test, and both are approved in review. Then the **stack what-if** shows the storage account as `Modify`, with the property going from `false` to `true`, and the approver sees it before the stage `Deploy` starts.

   This is what I got, without the legend of symbols:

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

Baseline indicates some changes. Tests indicate that these changes violate a policy. What-if shows what happens if applied to the existing account.

### Remove a managed resource

1. Remove the resource `identity` from `infra/main.bicep`.
2. **Lint** stays green.
3. **The unit tests** stay green. No test mentions the identity. That is the weakness of assertions: they check what you thought of. I tried it: both tests passed.
4. **The snapshot baseline** goes red, because a resource is gone from the predicted resources. This is the output I got:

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

5. You review it, overwrite the baseline and commit it with the change.
6. **The stack what-if** reports the identity as `Delete`, because the preview runs with `deleteResources`. With `detachAll` it would report `Detach`.

   I ran both. With `deleteResources` the identity got a `-`, and a list of what would be deleted at the end:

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

   With `detachAll` the same identity got a `v`, for `Detach`, and the list at the end was gone:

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

7. The approver reads that line before anything is removed, and approves or rejects.
8. After the deployment, the stage `Verify` lists what the stack manages. The identity is no longer in it.

Step 6 is known only to what-if. Both tests and baseline don't know about existence of a stack and what it does with a resource it doesn't manage anymore.

## What each check can and cannot tell us

| Check             | The question it answers                                      | The question it leaves open                                        |
| ----------------- | ------------------------------------------------------------ | ------------------------------------------------------------------ |
| Lint              | Does it compile, and does it follow the rules set to error?  | Does it say what I mean?                                           |
| Unit assertions   | Does the prediction follow the rules I wrote down?           | What about everything I wrote no rule for? What is in Azure?       |
| Snapshot baseline | Does the prediction differ from what was reviewed?           | Is the difference wrong? Will it deploy?                           |
| Stack what-if     | What would this update create, modify, detach or delete?     | Was everything analyzed? Will the deployment succeed?              |
| Approval          | Does a person accept this commit, target and preview?        | Is the preview still current at the moment of the deployment?      |
| Deployment        | Did Azure Resource Manager complete the update of the stack? | Does the application work?                                         |
| Verification      | Does the stack manage what I expect, with the deny status?   | Does the data plane behave? Deny settings do not reach it.         |

None of rows alone answer all these questions hence the need for all of them and their ordering (cheap file reading tasks followed by one requiring access to Azure then finally manual).

One more note on the framework itself: it's experimental and unsupported. In my first draft I wrote that it needed at least a Bicep release that includes it and a package on NuGet before I would put it in a production pipeline, so the build would not have to clone anything. Since v0.50.24 it has both.

**My opinion.** I would put the snapshot baseline in a team pipeline today: it is generally available and needs nothing but the Bicep CLI. The framework I would add next to it, with a pinned version, for the few rules that must never break, such as public blob access. Experimental means that an upgrade can break the tests, not the infrastructure, and a pinned version only changes when you change it. What I would not do is make the framework the only check.

## Next steps

- Read the [package guide][08] of the framework, and the [release notes of Bicep v0.50.24][09] that shipped it.
- Read Microsoft's article on [validation and deployment gates][10] for the same steps with an ordinary deployment.
- Read the [known issues for deployment stacks][11] before you turn on deny settings.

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

---

## Notes for the writer, to remove before publishing

### Five title suggestions

1. How to test Bicep and deploy it with deployment stacks
2. From unit test to deployment stack: a Bicep change, checked four times
3. Testing Bicep before anyone presses approve
4. Valid Bicep, wrong change: unit tests, snapshots and stack what-if in Azure DevOps
5. A first look at Azure.Bicep.Testing.Framework, and where it fits in a pipeline

### Full outline

1. Why valid Bicep can still describe an unintended change: spell check analogy, the storage account, where the analogy stops, the four questions.
2. Deployment stacks: managed resources, `detachAll` against `deleteResources` and `deleteAll`, deny settings, their limits and the built-in roles.
3. The sample: `infra/main.bicep` with a storage account and a managed identity, `infra/main.bicepparam`.
4. The testing framework: status first (merged, released in v0.50.24, on NuGet, experimental, not `AnthonyCMartin.BicepTesting`), then how a snapshot is evaluated, dress rehearsal analogy, figure 1.
5. The MSTest example: the package, project file, two tests, the deliberate failure, the table of exceptions.
6. Snapshot baselines: overwrite, validate, the rules, the difference with an assertion.
7. Stack what-if: the retained result resource, create, show, delete, change types, noise reduction, what a preview does not promise, permissions, the retention conflict.
8. The pipeline: why the preview uses the Azure CLI, the approval on the environment, the YAML, the notes, figure 2.
9. Two changes: a property, and a removed managed resource.
10. What each check can and cannot tell us: the table, the status of the framework again.

### Other points

- `feature_image_alt`, a proposal only: "A storage account passing through four checks before a deployment stack". The words are yours.
- Decide whether the cover is the title alone or uses an export of one of the draw.io diagrams.
- The tests and the snapshot commands ran on this machine against the NuGet package. The stack what-ifs, the deployment with `az stack group create` and the commands of the stage `Verify` ran from this machine on 21 December 2026, in `rg-bicep-testing` in your own subscription, which is deleted again. The pipeline itself, `BicepDeploy@0` and `--validation-level ProviderNoRbac` did not run.
- The output in the post has `<subscription-id>` and `<storage-account-name>` where the real values were.
- `PT3H` against the approval: an approval in Azure DevOps can wait far longer than three hours, so the result `whatif-<build id>` may be gone before the approver opens it. A longer interval in the pipeline, up to `P30D`, would avoid that. Your call.
- The stage `Verify` had `id:id` in its query, which shows no resource column in table output. I changed it to `resource:id` and added a note: check that you agree.
- I did not publish, commit or push, and did not touch the live site.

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
