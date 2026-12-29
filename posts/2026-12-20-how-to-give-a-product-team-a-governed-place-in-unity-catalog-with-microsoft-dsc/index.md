---
title: "How to give a product team a governed place in Unity Catalog with Microsoft DSC"
status: draft            # published puts the post on the site
tags: ["Databricks", "Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "One configuration document that takes a product team from a storage container to a catalog they can work in."
feature_image: images/cover.jpg
---

This is part two of a series of three about running Azure Databricks as a platform team with [`dsc-databricks`][01]:

1. [The guardrails of the account and the workspace][03]
2. A governed place in Unity Catalog for a product team (this post)
3. [A working first day for the user][04]

![Figure 1: Where we are in the series: the guardrails stand, now the catalog][18]

In [my post about ABAC][02] I created a schema with a SQL file and four groups with a `foreach` loop around the Databricks CLI. It worked, and that is all I can say for it. A loop does not tell me what is there now. It does not tell me what would change either, and it certainly does not notice that somebody granted `ALL PRIVILEGES` to a colleague on a Friday afternoon.

That is the reason I keep adding Unity Catalog resources to `dsc-databricks`. In this part the platform team gives the sales team a place to work: a container, a catalog, two schemas, a volume and the grants. All of it lives in one file, and you can preview every change before it happens.

## What the product team asks for

The request from a product team is always the same sentence: "we need somewhere to put our data". What they mean is this:

| They say                       | The platform team hears                                            |
|--------------------------------|--------------------------------------------------------------------|
| Somewhere to put our data      | A catalog with its own storage, so their data is not in our bucket |
| A place for the raw files      | A schema and a volume that only the engineers can write to         |
| Something the analysts can use | A second schema where analysts can read and nothing else           |
| Other teams should find it     | `BROWSE` for everybody, which shows the metadata and not the data  |

Unity Catalog builds this from a chain of objects that each need the one before it. The [documentation of the project][09] explains the chain in detail. This is the short version:

1. An **access connector** in Azure has a managed identity that may read and write the storage account.
2. A **storage credential** tells Unity Catalog about that identity.
3. An **external location** connects a storage URL to the credential.
4. A **catalog** keeps its managed data below that URL.
5. **Schemas**, **volumes** and **grants** come last.

Bicep takes care of the first step, because that is Azure. The other four are Databricks, and that is where Microsoft DSC comes in.

## Prerequisites

You need the following to follow along:

- The workspace and the two account groups from [part one][03]: `sales-engineers` and `sales-analysts`.
- The Microsoft DSC engine version 3.2 or later and `dsc-databricks`. Part one shows the installation.
- Azure PowerShell (the Az module) and the Bicep CLI.
- The `CREATE STORAGE CREDENTIAL`, `CREATE EXTERNAL LOCATION` and `CREATE CATALOG` privileges on the metastore. A metastore admin has them. So does a workspace admin of a workspace that was [enabled for Unity Catalog automatically][07].
- The Owner or User Access Administrator role on the resource group, because the template assigns a role.

> [!IMPORTANT]
> The groups have to be account groups. A [workspace-local group][12] cannot receive a privilege in Unity Catalog, and the grant fails.

## The storage, with Azure Verified Modules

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

Three lines in this template deserve a second look:

- `enableHierarchicalNamespace` makes it Azure Data Lake Storage. Unity Catalog [requires that][07].
- `allowSharedKeyAccess: false` leaves the managed identity as the only way in. Nobody can copy an account key into a notebook.
- `networkAcls` is there because version 0.33.4 of the module closes the firewall when you leave it out. That is the right default for production. In a demo it means that a serverless warehouse cannot reach the data until you [give the access connector trusted access][08] and configure the network for serverless compute. I open it here so the post stays about Unity Catalog. Do not copy that line to production.

Deploy it to the resource group of part one, and write the two outputs to a parameters file for DSC:

```powershell
$deployment = New-AzResourceGroupDeployment -ResourceGroupName 'rg-platform-demo' -TemplateFile 'storage.bicep' -storageAccountName 'stsalesdemo001'

@{
    parameters = @{
        accessConnectorId = $deployment.Outputs.accessConnectorId.Value
        storageUrl        = $deployment.Outputs.storageUrl.Value
    }
} | ConvertTo-Json | Set-Content -Path 'catalog.parameters.json'
```

This file is the handover between the two worlds. Bicep knows the resource ID of the connector, and DSC needs it.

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

It is long, and that is fine with me. Every block is one object, and a reviewer reads it from top to bottom in the order in which Unity Catalog needs it. A few choices are worth explaining.

**The catalog gets its own `storage_root`.** The data of the sales team lands in the container of the sales team. On a metastore without default storage you have to set it anyway. Set it deliberately, because it [cannot be changed later][09].

**The grants go to groups, on the schema.** Databricks [recommends both][11]. A table that an engineer creates tomorrow in `curated` is readable by the analysts without a new grant, because a privilege on a schema is [inherited by everything in it][15].

**Nobody gets a privilege on the catalog except the right to enter it.** `USE_CATALOG` and `USE_SCHEMA` are [usage privileges][15]. They let you in and give you nothing by themselves. The analysts have `USE_CATALOG` on `sales` and still cannot read a single table in `raw`.

**`BROWSE` goes to `account users`.** Everybody can find the catalog and see which tables it has. Nobody can read a row because of it. That is how a team from the other side of the company finds out that the data exists, and whom to ask.

The names of the privileges are the ones of the [REST API][10], with an underscore: `USE_CATALOG` and not `USE CATALOG`.

## Preview first

I never apply a document like this without looking at what it is going to do. Every resource of `dsc-databricks` can [predict its own result][14], so the preview does not create anything:

```powershell
dsc config --parameters-file catalog.parameters.json set --what-if --file catalog.dsc.config.yaml
```

The result has an entry for every resource, with the state before and the state it would have after. For the catalog it has this shape:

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

I left the timings out. `_exist: false` in `beforeState` is how a resource says that something is not there yet. The values that only the server knows, such as `metastore_id`, stay empty in a prediction. The engine cannot invent them and neither can I.

There is one limit you should know. A preview reads the workspace as it is now. The catalog is not there yet, so the prediction for the schema is made without it. It tells you what the schema would look like. It cannot tell you that the storage credential is going to be refused. The first real run is still the first real run.

## Apply it

Take the `--what-if` away:

```powershell
dsc config --parameters-file catalog.parameters.json set --file catalog.dsc.config.yaml
```

The engine sorts the resources by their `dependsOn` and creates them one after the other. For me that took 38 seconds for all twelve. Run the same command a second time and nothing happens. There is no state file that remembers what the first run did. Every resource asks Databricks what is there, compares it with the document and does only what is missing.

That also means there is nothing to import. If your catalog already exists, write it down as it is and the first run changes nothing.

## What the user sees

This is the part that the product team notices. Nobody on that team ever opens the YAML.

**An engineer** in `sales-engineers` opens Catalog Explorer and sees `sales` with `raw` and `curated`. This works:

```sql
CREATE TABLE sales.raw.orders (order_id INT, customer_id INT, amount DECIMAL(10, 2));
```

Files go into the volume at `/Volumes/sales/raw/landing/`. The engineer never sees a storage account name, an access key or a mount point. I tried the other door too. My own Azure account, the one that deployed the storage account, is not allowed to list the container. A file that I put in the volume arrived there anyway, through the managed identity. Trying to create a third schema fails, because `CREATE_SCHEMA` is not in the document. A new schema is a pull request to the platform team, and I think that is the right size for that decision.

**An analyst** in `sales-analysts` sees the same catalog. A `SELECT` on a table in `curated` works. A `SELECT` on `sales.raw.orders` ends in a permission error, although the table is visible in the tree.

**Everybody else** finds `sales` in the search, with its tables and their columns, and cannot open a single one.

The third one is the one people forget. A catalog that nobody can find gets rebuilt by the team next door.

## Notice what somebody changed

Three weeks later somebody is in a hurry and grants `MODIFY` on `curated` to the analysts, by hand. Ask the same document whether the workspace still matches:

```powershell
dsc config --parameters-file catalog.parameters.json test --file catalog.dsc.config.yaml
```

I did exactly that to see what happens. Eleven entries come back in the desired state, and this one does not:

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

The order of the privileges does not matter, the extra one does. The next `set` took the `MODIFY` away again.

Put the `test` in a scheduled pipeline and you have drift detection without a state file. Put the `set --what-if` on a pull request and the reviewer sees the change in access before approving it.

## What will bite you

None of these are bugs. They follow from how the resources work, and I would rather you read them here than find them in production.

**A grant owns everything that principal has on that object.** One `Grant` is the complete set of privileges of one principal on one securable. A privilege that somebody gave to `sales-analysts` on `sales.curated` outside the document is removed at the next `set`. That is what I want from a tool like this, but it surprises people. Privileges of other principals and [inherited privileges][13] are left alone.

**Taking a block out of the document removes nothing.** DSC only touches what the document names. To remove something you keep the block and add `_exist: false`. I prefer it this way. A catalog should not disappear because somebody tidied up a file.

**Deleting a catalog deletes what is in it.** The `Catalog` resource removes with force, schemas and tables included. The preview shows it, so look at the preview.

**Some properties are set once.** `storage_root` of a catalog or a schema and `volume_type` of a volume cannot change after creation. `test` reports the difference and `set` does not correct it. Moving data is not something a configuration tool should do behind your back.

**External locations cannot overlap.** A URL inside an existing external location is refused. One location for the root of the container is enough for this team.

**An export has a limit.** `dsc resource export` gives you the grants on catalogs, external locations and credentials. The grants on schemas and tables are [not exported][16], because that means walking every schema of the metastore.

**The catalog is open to every workspace of the metastore.** That is the default of Unity Catalog. Binding a catalog to one workspace is called [workspace binding][17], and there is no resource for it yet.

## Cleanup

Remove the catalog first, then the location and the credential, then the Azure resources. Deleting the catalog removes its schemas, its volume and the data in them:

```powershell
dsc resource delete --resource LibreDsc.Databricks/Catalog --input '{"name":"sales"}'
dsc resource delete --resource LibreDsc.Databricks/ExternalLocation --input '{"name":"sales-root"}'
dsc resource delete --resource LibreDsc.Databricks/StorageCredential --input '{"name":"sales-storage"}'
```

The storage account and the access connector are in the resource group of part one. Keep them when you continue with [part three][04].

## What is next

The sales team has a place for its data now, and nobody had to click for it. They still cannot run a single query, because they have no compute. [Part three][04] gives them a compute policy, a SQL warehouse, a secret scope and a Git folder, and looks at the workspace through the eyes of somebody who logs in for the first time.

How does a new team get its catalog where you work? A ticket, a script or a pull request?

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
