---
title: "How to give a product team a governed place in Unity Catalog with Microsoft DSC"
status: published           # published puts the post on the site
tags: ["Databricks", "Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "One configuration document that takes a product team from a storage container to a catalog they can work in."
feature_image: images/cover.jpg
---

Part 2 of 3 in this series on using Azure Databricks as a platform team with [`dsc-databricks`][01]:

1. [The guardrails of the account and the workspace][03]
2. A governed place in Unity Catalog for a product team (this post)
3. [A working first day for the user][04]

![Figure 1: Where we are in the series: the guardrails are up, now the catalog][18]

When I wrote [my post about ABAC][02], I used a SQL file to create a schema and then used a `foreach` loop around the Databricks CLI to make four groups. I got it working. But that's all I can say about that. I don't know what's there now using a loop. I don't know what the next run is going to change. And if someone gave a colleague `ALL PRIVILEGES` on a Friday afternoon, a loop definitely wouldn't notice.

So I keep adding Unity Catalog resources to `dsc-databricks`. In this installment, the platform team creates a space for the sales team. That's a container, a catalog, two schemas, a volume, and all the grants. The container comes from Bicep. Everything else is in one file, and you get to see what you're going to do before you do it.

## What the product team needs

When a product team approaches you, they all say the same thing. "We need a place to put our data." By that they mean:

| They say                                  | What the platform team hears                                                                |
|-------------------------------------------|---------------------------------------------------------------------------------------------|
| A place to put our data                   | We need a catalog with separate storage so our data isn't in your bucket                    |
| We need a location for the raw files      | We need a schema and volume only the engineers can write to                                 |
| We need something the analysts can access | We need another schema so the analysts can read (and do nothing else)                       |
| We need others to be able to see it       | Everyone should have `BROWSE` permission. That way they see the metadata (and not the data) |

Unity Catalog lets you provide all of this by creating a series of objects that depend on each other. The [documentation of the project][09] has all the details. This is the short version:

1. An **access connector** in Azure has a managed identity that can read and write to your storage account.
2. A **storage credential** tells Unity Catalog about this managed identity.
3. An **external location** associates a storage URL with a credential.
4. A **catalog** stores its managed data under this URL.
5. Finally, you have **schemas**, **volumes** and **grants**.

Bicep covers the first step, because it's Azure. All the steps after that are Databricks, and that's where Microsoft DSC comes into play.

![Figure 2: Every object needs the one before it][21]

## Prerequisites

To follow along, you'll need:

- The workspace and two account groups from [part one][03] (`sales-engineers` and `sales-analysts`).
- Microsoft DSC engine v3.2+ and `dsc-databricks`. Check [part one][03] for instructions on how to install it.
- Azure PowerShell (the Az module) and the Bicep CLI.
- Permissions to `CREATE STORAGE CREDENTIAL`, `CREATE EXTERNAL LOCATION`, and `CREATE CATALOG`. Metastore admins have these permissions. So do workspace admins in workspaces that were [automatically enabled for Unity Catalog][19].
- The Owner or User Access Administrator role on the resource group. This is needed because our template assigns a role.

> [!IMPORTANT]
> All groups you grant privileges to must be account groups. Unity Catalog cannot grant privileges to [workspace-local groups][12], so the grant will fail.

## The storage (again with AVM)

Save this as `storage.bicep`. It uses the Azure Verified Modules for the [access connector][05] and the [storage account][06]:

```bicep
@description('The region of the storage account. Use the region of the workspace.')
param location string = resourceGroup().location

@description('The name of the storage account. It has to be unique in Azure.')
param storageAccountName string

@description('The name of the access connector, whose managed identity Unity Catalog uses.')
param accessConnectorName string = 'dbac-sales'

module accessConnector 'br/public:avm/res/databricks/access-connector:0.4.3' = {
  name: 'access-connector'
  params: {
    name: accessConnectorName
    location: location
    managedIdentities: {
      systemAssigned: true
    }
  }
}

module storage 'br/public:avm/res/storage/storage-account:0.33.4' = {
  name: 'storage'
  params: {
    name: storageAccountName
    location: location
    skuName: 'Standard_LRS'
    enableHierarchicalNamespace: true
    allowSharedKeyAccess: false
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: 'Allow'
    }
    blobServices: {
      containers: [
        {
          name: 'sales'
        }
      ]
    }
    roleAssignments: [
      {
        principalId: accessConnector.outputs.systemAssignedMIPrincipalId!
        roleDefinitionIdOrName: 'Storage Blob Data Contributor'
        principalType: 'ServicePrincipal'
      }
    ]
  }
}

@description('The value for access_connector_id in the storage credential.')
output accessConnectorId string = accessConnector.outputs.resourceId

@description('The value for url in the external location.')
output storageUrl string = 'abfss://sales@${storage.outputs.name}.dfs.${environment().suffixes.storage}/'
```

These are three things to note about this template:

- `enableHierarchicalNamespace` turns this into Azure Data Lake Storage. You have to do this if you want to use [Unity Catalog][07].
- `allowSharedKeyAccess: false` means account keys don't work, so no one can copy one into a notebook. You only get in with a role on the data, and this template gives that role to the managed identity and no one else.
- `networkAcls` is there only because module version 0.33.4 [closes the firewall by default][20] if you don't include it. That's the correct behavior for a production environment. For a demo, though, it means a serverless warehouse won't be able to access the data until you [grant the access connector trusted access][08] and set up your network for serverless compute. I open the firewall here so this post stays about Unity Catalog and not about networking. In production, leave `networkAcls` out and do those two things instead.

Deploy this into the resource group you created in part one and output the two pieces to a parameters file you'll use with DSC:

```powershell
$deployment = New-AzResourceGroupDeployment -ResourceGroupName 'rg-platform-demo' -TemplateFile 'storage.bicep' -storageAccountName 'stsalesdemo001'

@{
    parameters = @{
        accessConnectorId = $deployment.Outputs.accessConnectorId.Value
        storageUrl        = $deployment.Outputs.storageUrl.Value
    }
} | ConvertTo-Json | Set-Content -Path 'catalog.parameters.json'
```

Open `catalog.parameters.json` and you'll see this, with your own subscription ID in it:

```json
{
  "parameters": {
    "accessConnectorId": "/subscriptions/<subscription-id>/resourceGroups/rg-platform-demo/providers/Microsoft.Databricks/accessConnectors/dbac-sales",
    "storageUrl": "abfss://sales@stsalesdemo001.dfs.core.windows.net/"
  }
}
```

That file represents the connection between our two worlds. Bicep knows the ID of the connector, and DSC needs it.

If you'd rather write the file by hand, DSC also takes YAML. Save it as `catalog.parameters.yaml` and use that name in the commands below:

```yaml
parameters:
  accessConnectorId: /subscriptions/<subscription-id>/resourceGroups/rg-platform-demo/providers/Microsoft.Databricks/accessConnectors/dbac-sales
  storageUrl: abfss://sales@stsalesdemo001.dfs.core.windows.net/
```

## The catalog as one document

Now the part I like. Save this as `catalog.dsc.config.yaml`:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
parameters:
  accessConnectorId:
    type: string
  storageUrl:
    type: string
resources:
  - name: storage credential
    type: LibreDsc.Databricks/StorageCredential
    properties:
      name: sales-storage
      comment: The managed identity of the access connector dbac-sales
      azure_managed_identity:
        access_connector_id: "[parameters('accessConnectorId')]"

  - name: external location
    type: LibreDsc.Databricks/ExternalLocation
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/StorageCredential', 'storage credential')]"
    properties:
      name: sales-root
      url: "[parameters('storageUrl')]"
      credential_name: sales-storage
      comment: The container that holds everything of the sales catalog

  - name: catalog
    type: LibreDsc.Databricks/Catalog
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/ExternalLocation', 'external location')]"
    properties:
      name: sales
      comment: The data of the sales product team
      storage_root: "[concat(parameters('storageUrl'), 'catalog')]"

  - name: raw schema
    type: LibreDsc.Databricks/Schema
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Catalog', 'catalog')]"
    properties:
      name: raw
      catalog_name: sales
      comment: Data as it arrives. Only the engineers work here.

  - name: curated schema
    type: LibreDsc.Databricks/Schema
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Catalog', 'catalog')]"
    properties:
      name: curated
      catalog_name: sales
      comment: Tables that are ready for analysts

  - name: landing volume
    type: LibreDsc.Databricks/Volume
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Schema', 'raw schema')]"
    properties:
      name: landing
      catalog_name: sales
      schema_name: raw
      volume_type: MANAGED
      comment: Files that wait to be loaded

  - name: everybody finds the catalog
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Catalog', 'catalog')]"
    properties:
      securable_type: catalog
      full_name: sales
      principal: account users
      privileges: [BROWSE]

  - name: engineers enter the catalog
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Catalog', 'catalog')]"
    properties:
      securable_type: catalog
      full_name: sales
      principal: sales-engineers
      privileges: [USE_CATALOG]

  - name: engineers build in raw
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Schema', 'raw schema')]"
    properties:
      securable_type: schema
      full_name: sales.raw
      principal: sales-engineers
      privileges: [USE_SCHEMA, CREATE_TABLE, SELECT, MODIFY, READ_VOLUME, WRITE_VOLUME]

  - name: engineers build in curated
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Schema', 'curated schema')]"
    properties:
      securable_type: schema
      full_name: sales.curated
      principal: sales-engineers
      privileges: [USE_SCHEMA, CREATE_TABLE, SELECT, MODIFY]

  - name: analysts enter the catalog
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Catalog', 'catalog')]"
    properties:
      securable_type: catalog
      full_name: sales
      principal: sales-analysts
      privileges: [USE_CATALOG]

  - name: analysts read curated
    type: LibreDsc.Databricks/Grant
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/Schema', 'curated schema')]"
    properties:
      securable_type: schema
      full_name: sales.curated
      principal: sales-analysts
      privileges: [USE_SCHEMA, SELECT]
```

Long? Fine by me. Each block is a single object, and you read them from top to bottom in the order Unity Catalog needs them. Let me explain some decisions.

**Catalogs have their own `storage_root`.** The sales team's data goes in the sales team's container. You have to pick one when there's no default storage on your metastore. So do it intentionally, because you [can't change it later][09].

**The grants on data go to groups, on the schema.** Databricks [suggests building on inheritance][11]. Say an engineer creates a table in the `curated` schema tomorrow. The analysts can read it without any additional grants, because privileges on schemas [cascade to all descendants][15].

**On the catalog itself, the two teams only get `USE_CATALOG`.** `USE_CATALOG` and `USE_SCHEMA` are [usage privileges][15]. They let you in, and that's it. They don't let you read anything. The analysts have `USE_CATALOG` on `sales` and they still can't read any tables in `raw`.

**Everyone can `BROWSE` the catalog.** That's the grant to `account users`. You can see all the tables in a catalog. You can't read any rows, though. This is how someone in another part of the company knows the data exists and who to ask for it.

The names of these privileges are the ones the REST API uses, with an underscore where SQL and the [privileges reference][10] have a space. So it's `USE_CATALOG` instead of `USE CATALOG`.

## Look at it first

You wouldn't want to run a document like this without knowing what it was going to do. You don't have to, because every resource in `dsc-databricks` [can predict its own result][14]. This command doesn't create anything:

```powershell
dsc config --parameters-file catalog.parameters.json set --what-if --file catalog.dsc.config.yaml
```

The result has an entry for every resource. You get both the before and after state for each one. Here's what it looks like for the catalog:

```yaml
metadata:
  Microsoft.DSC:
    executionType: whatIf
results:
- name: catalog
  type: LibreDsc.Databricks/Catalog
  result:
    beforeState:
      _exist: false
      name: sales
    afterState:
      _exist: true
      name: sales
      comment: The data of the sales product team
      storage_root: abfss://sales@stsalesdemo001.dfs.core.windows.net/catalog
    changedProperties:
    - comment
    - name
    - storage_root
```

I stripped out all the timings. Things that don't exist yet have `_exist: false` in `beforeState`. Fields that only the server knows, like `metastore_id`, stay empty in a prediction. There's nothing the engine can do to generate them, and I certainly wouldn't be able to.

Note there's just one gotcha you have to watch out for. A preview shows what your resources would look like. It can't tell you whether Databricks is going to accept them. If you aren't allowed to create the storage credential, for example, the preview still looks fine. You only find that out on the first real run.

## Run it

Just drop the `--what-if`:

```powershell
dsc config --parameters-file catalog.parameters.json set --file catalog.dsc.config.yaml
```

The engine orders the resources according to `dependsOn` and builds them one by one. That took 38 seconds for all twelve resources. If you run it again, nothing happens. There's no state file saying what you did last time. Each resource simply queries Databricks for what currently exists and, based on the results, only changes what's different.

That also means there's nothing to import. If your catalog already exists, write it down the way it is now and the first run of `dsc` does absolutely nothing.

## What users see

This is the part the product team cares about. No one on that team ever reads the YAML.

**Sales engineers** in `sales-engineers` look at Catalog Explorer and see `sales` with `raw` and `curated`. This works for them:

```sql
CREATE TABLE sales.raw.orders (order_id INT, customer_id INT, amount DECIMAL(10, 2));
```

Files go into `/Volumes/sales/raw/landing/`. The engineer never sees a storage account name, access key, or even a mount point. I tried that door too. My Azure account (which deployed the storage account) isn't authorized to list the container. The test file I put in the volume got there anyway (via the managed identity). If you try to make another schema, you get an error because `CREATE_SCHEMA` isn't in the doc. If you want a new schema, you have to submit a PR to the platform team. I think that's about the right threshold for making decisions like that.

**Sales analysts** in `sales-analysts` see the same catalog. A `SELECT` from a table under `curated` succeeds. A `SELECT` from `sales.raw.orders` will get a permission denied, even though they can see that table in the tree.

**Everyone else** searches for `sales`. They see all the tables and columns. They can't open any of them.

The third group is the one people forget. If nobody could find this catalog, a different team might just build the same thing again.

![Figure 3: One catalog, three ways to see it][22]

## Find out what somebody changed

Three weeks later, someone's rushing and manually gives analysts `MODIFY` on `curated`. Check whether the workspace still matches the document:

```powershell
dsc config --parameters-file catalog.parameters.json test --file catalog.dsc.config.yaml
```

Yup, I actually just did this to see what would happen. All but this entry are in the desired state:

```yaml
- name: analysts read curated
  type: LibreDsc.Databricks/Grant
  result:
    desiredState:
      securable_type: schema
      full_name: sales.curated
      principal: sales-analysts
      privileges:
      - USE_SCHEMA
      - SELECT
    actualState:
      _exist: true
      full_name: sales.curated
      principal: sales-analysts
      privileges:
      - MODIFY
      - SELECT
      - USE_SCHEMA
      securable_type: schema
    inDesiredState: false
    differingProperties:
    - privileges
```

The order of the privileges doesn't matter. The extra `MODIFY` does, and the next time I ran `set`, it removed it.

![Figure 4: One privilege that isn't in the document][23]

If you put your `test` in a cron job, you have drift detection with no state file. If you put your `set --what-if` behind a PR, the reviewer will see your change to permissions before they approve the PR.

## What will bite you

None of these are bugs. They're just how the resources work. Better you discover them here rather than in production.

**A grant encompasses all the privileges of that principal on that object.** A single `Grant` represents all the privileges a principal has on a securable. If someone granted `sales-analysts` all sorts of privileges on `sales.curated` outside the document, those go away when you do the next `set`. This is what I want a resource like this to do, but people get surprised. Privileges of other principals or [inherited privileges][13] are untouched. That also means `test` doesn't notice when someone gives `ALL PRIVILEGES` to a colleague the document doesn't mention.

**Removing a block from the document removes nothing.** DSC only modifies what you mention in the document. If you want to remove something, you've got to keep the block and set `_exist: false`. I like that. You shouldn't lose your catalog just because someone cleaned up a file.

**Removing a catalog removes its contents.** When you remove a `Catalog`, it is with force. Schemas and tables go away too. The preview shows you that the catalog goes, but not what's in it.

**Some properties are final.** You can't change the `storage_root` for a catalog or schema or the `volume_type` for a volume once they're set. `test` points out differences and `set` doesn't attempt to fix them. You don't want a configuration tool doing things behind your back like moving data.

**You can't create overlapping external locations.** A URL will be rejected if it falls inside the boundaries of an existing external location. For purposes of this team, it makes sense to have one external location per container root.

**Exports are limited.** `dsc resource export` can tell you what grants exist on catalogs, external locations, and credentials. Grants on schemas and tables are [not exported][16] because doing so would require walking all the schemas in your metastore.

**The catalog is open to all workspaces in the metastore.** This is how Unity Catalog behaves by default. If you only want to give access to one workspace (called [workspace binding][17]), you have to do that outside the document. There's no corresponding resource yet.

## Cleanup

If you proceed to [part three][04], leave everything alone. You'll need the catalog there. If you want to get rid of things, first delete the catalog. Then delete the location and credential. When you delete the catalog it deletes schemas, the volume, and all the data in schemas:

```powershell
dsc resource delete --resource LibreDsc.Databricks/Catalog --input '{"name":"sales"}'
dsc resource delete --resource LibreDsc.Databricks/ExternalLocation --input '{"name":"sales-root"}'
dsc resource delete --resource LibreDsc.Databricks/StorageCredential --input '{"name":"sales-storage"}'
```

Both the storage account and access connector live in the resource group created in [part one][03]. They go away when you delete that resource group.

## What's next

The sales team has a home for their data and no one had to click! There's just one problem. They still can't run a query. No compute. [Part three][04] provides them with a compute policy, a SQL warehouse, a secret scope and a Git folder. It also takes you through a new user's experience exploring the workspace.

How do you get a new team's catalog set up where you work? With a ticket? A script? A pull request?

<!-- Link reference definitions -->
[01]: https://libredsc.github.io/dsc-databricks/
[02]: /how-to-roll-out-abac-on-databricks-views-as-a-platform-team/
[03]: /how-to-set-the-guardrails-of-azure-databricks-with-microsoft-dsc/
[04]: /how-to-give-a-databricks-user-a-working-first-day-with-microsoft-dsc/
[05]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/databricks/access-connector
[06]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/storage/storage-account
[07]: https://learn.microsoft.com/azure/databricks/getting-started/starter-journey/access-your-data/cloud-object-storage/azure
[08]: https://learn.microsoft.com/azure/databricks/connect/unity-catalog/cloud-storage/azure-managed-identities
[09]: https://libredsc.github.io/dsc-databricks/explanation/about-unity-catalog-dependencies/
[10]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/access-control/privileges-reference
[11]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/best-practices#privilege-assignment
[12]: https://learn.microsoft.com/azure/databricks/admin/users-groups/groups#group-sources
[13]: https://libredsc.github.io/dsc-databricks/reference/resources/grant/
[14]: https://libredsc.github.io/dsc-databricks/how-to/preview-changes-with-what-if/
[15]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/access-control/permissions-concepts
[16]: https://libredsc.github.io/dsc-databricks/how-to/export-resources/
[17]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/access-control/workspace-catalog-binding
[18]: images/series-map.jpg
[19]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/manage-privileges/admin-privileges#workspace-admins-auto
[20]: https://github.com/Azure/bicep-registry-modules/blob/avm/res/storage/storage-account/0.33.4/avm/res/storage/storage-account/main.bicep#L511-L515
[21]: images/storage-chain.jpg
[22]: images/three-views.jpg
[23]: images/extra-privilege.jpg
