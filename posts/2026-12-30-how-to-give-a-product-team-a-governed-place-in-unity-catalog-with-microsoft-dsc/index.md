---
title: "How to give a product team a governed place in Unity Catalog with Microsoft DSC"
status: draft            # published puts the post on the site
tags: ["Databricks", "Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "One configuration document that takes a product team from a storage container to a catalog they can work in."
feature_image: images/cover.jpg
---

Part 2 of 3 in this series on using Azure Databricks as a platform team with [`dsc-databricks`][01]:

1. [The guardrails of the account and the workspace][03]
2. A governed place in Unity Catalog for a product team (this post)
3. [A working first day for the user][04]

![Figure 1: Where we are in the series: the guardrails are up, now the catalog][18]

When I wrote [my post about ABAC][02], I used a SQL file to create a schema and then used a `foreach` loop around the Databricks CLI to make four groups. I got it working. But that's all I can say about that. I don't know what's there now using a loop. I don't know what will be different in the future. And definitely a loop doesn't see me giving someone `ALL PRIVILEGES` on a Friday afternoon.

So I keep provisioning resources in `dsc-databricks`. In this installment, the platform team creates a space for the sales team. That's a container, a catalog, two schemas, a volume, and all the grants. It's all in one file, and you get to see what you're going to do before you do it.

## What the product team needs

When a product team approaches you, they all say the same thing. "We need a place to put our data." By that they mean:

| They say                                  | What the platform team hears                                                                |
|-------------------------------------------|---------------------------------------------------------------------------------------------|
| A place to put our data                   | We need a catalog with separate storage so our data isn't in your bucket                    |
| We need a location for the raw files      | We need a schema and volume only the engineers can write to                                 |
| We need something the analysts can access | We need another schema so the analysts can read (and do nothing else)                       |
| We need others to be able to see it       | Everyone should have `BROWSE` permission. That way they see the metadata (and not the data) |

Unity Catalog lets you provide all of this by creating a series of objects that depend on each other. For all the gory details, see [documentation for the project][09]. Here are the cliff notes:

1. An **access connector** in Azure is a managed identity that can read and write to your storage account.
2. A **storage credential** is Unity Catalog's name for this managed identity.
3. An **external location** associates a storage URL with a credential.
4. A **catalog** stores its managed data under this URL.
5. Finally, you have **schemas**, **volumes** and **grants**.

First step: covered because it's Azure. All steps thereafter are Databricks, and that's where Microsoft DSC comes into play.

## Prerequisites

To follow along, you'll need:

- The workspace and two account groups from [part one][03] (`sales-engineers` and `sales-analysts`).
- Microsoft DSC engine v3.2+ and the `dsc-databricks` resource. Check part one for instructions on how to install it.
- Azure PowerShell (the Az module) and the Bicep CLI.
- Permissions to `CREATE STORAGE CREDENTIAL`, `CREATE EXTERNAL LOCATION`, and `CREATE CATALOG`. Metastore admins have these permissions. So do workspace admins in workspaces that were [automatically enabled for Unity Catalog][07].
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
- `allowSharedKeyAccess: false` means no one can get in except the managed identity. You can't just copy an account key into a notebook.
- `networkAcls` is there only because module version 0.33.4 blocks the firewall if you don't include it. That's the correct behavior for a production environment. For a demo, though, it means a serverless warehouse won't be able to access the data until you [grant the access connector trusted access][08] and set up your network for serverless compute. I include network ACLs here so this post doesn't have anything to do with Unity Catalog. Don't add that line to a production environment.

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

That file represents the connection between our two worlds. Bicep knows the ID of the connector; DSC needs to know the ID.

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

Long? Fine by me. Also, everything in each block represents a single object, and a reader must travel from top to bottom of each block to have what they need to understand Unity Catalog. Let me explain some decisions.

**Catalogs have their own `storage_root`.** The sales team's data goes in the sales team's container. You have to pick one when there's no default storage on your metastore. So do it intentionally, because you [can't change it later][09].

**You give grants on schemas.** That's what Databricks [suggests][11]. You create a table tomorrow in the `curated` schema. The analysts can read it without any additional grants, because privileges on schemas [cascade to all descendants][15].

**No one has any privileges on the catalog except the ability to access it.** `USE_CATALOG` and `USE_SCHEMA` are [usage privileges][15]. They just let you access things. They don't grant any additional privileges. The analysts have `USE_CATALOG` on `sales` and they still can't read any tables in `raw`.

**Everyone can `BROWSE` the catalog.** You can see all the tables in a catalog. You can't read any rows, though. This is how someone in another part of the company knows the data exists and who to ask for it.

The names for these privileges match [those in the REST API][10], except with an underscore. So it's `USE_CATALOG` instead of `USE CATALOG`.

## Look at it first

You wouldn't want to run a document like this without knowing what it was going to do. Fortunately you don't have to, because everything in `dsc-databricks` [can self-predict][14]. So to look at this document, just:

```powershell
dsc config --parameters-file catalog.parameters.json set --what-if --file catalog.dsc.config.yaml
```

That's all the resources in your new data structure. You get both the before and after state for each one. Here's what it looks like for the catalog:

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

I stripped out all the timestamps. Things that don't exist look like this in the data structure: they have an `_exist: false` key in `beforeState`. If you're self predicting you can't set unknown fields like `metastore_id`, because there's nothing the engine can do to generate them and I certainly wouldn't be able to.

Note there's just one gotcha you have to watch out for. Self predicting is simply looking at the current state of your workspace. Since the catalog doesn't exist yet there's no way to know whether this schema will be accepted or not. All you're seeing is what the schema would be. The only way to know whether your storage credential will be approved is to try it for the first time.

## Run it

Just drop the `--what-if`:

```powershell
dsc config --parameters-file catalog.parameters.json set --file catalog.dsc.config.yaml
```

The engine orders the resources according to `dependsOn` and builds them one by one. That took 38 seconds for all twelve resources. If you run `dsc` again you get nothing because there is no state file saying what you did last time. Each resource simply queries Databricks for what currently exists and, based on the results, only adds what's necessary.

Which brings me to the final point: there's nothing to import. All you need is the current state of your catalog. If your catalog already exists, document it and the first run of `dsc` does absolutely nothing.

## What users see

Look at all that stuff that people on the product team care about. No one on the product team ever reads the YAML.

**Sales engineers** in `sales-engineers` look at Catalog Explorer and see `sales` with `raw` and `curated`. All good!

```sql
CREATE TABLE sales.raw.orders (order_id INT, customer_id INT, amount DECIMAL(10, 2));
```

Data lands in `/Volumes/sales/raw/landing/`. The engineer never sees a storage account name, access key, or even a mount point. I tried that door too. My Azure account (which deployed the storage account) isn't authorized to list the container. Somehow my test file ended up in the volume (via the managed identity). If you try to make another schema, you get an error because `CREATE_SCHEMA` isn't in the doc. If you want a new schema, you have to submit a PR to the platform team. I think that's about the right threshold for making decisions like that.

**Sales analysts** in `sales-analysts` see the same catalog. A `SELECT` from a table under `curated` succeeds. A `SELECT` from `sales.raw.orders` will get a permission denied, even though that table exists in the tree.

**Everyone else** searches for `sales`. They see all the tables and columns. They can't open any of them.

The third option is the one people forget. A catalog nobody can access gets recreated by a different team.

## Observe mutation

Three weeks later, someone's rushing and manually gives analysts `MODIFY` on `curated`. Query the doc and see if things are still kosher:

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

Notice the privileges are in the wrong order. Notice only one is different. The next time I ran `set`, it removed `MODIFY`.

If you put your `test` in a cron job, you have drift detection with no state file. If you put your `set --what-if` behind a PR, the reviewer will see your change to permissions before they approve the PR.

## What will bite you

None of these are bugs. They're just how the resources work. Better you discover them here rather than in production.

**A grant encompasses all the privileges of that principal on that object.** A single `Grant` represents all the privileges a principal has on a securable. If someone granted `sales-analysts` all sorts of privileges on `sales.curated` outside the document, those go away when you do the next `set`. This is what I want a resource like this to do, but people get surprised. Privileges of other principals or [inherited privileges][13] are untouched.

**A block removed from the document is not removed.** DSC only modifies what you mention in the document. If you want to remove something, you've got to keep the block and set `_exist: false`. I like that. You shouldn't lose your catalog just because someone cleaned up a file.

**Removing a catalog removes its contents.** When you remove a `Catalog`, it is with prejudice. Schemas and tables go away. Check the preview if you don't believe me.

**Some properties are final.** You can't change the `storage_root` for a catalog or schema or the `volume_type` for a volume once they're set. `test` points out differences and `set` doesn't attempt to fix them. You don't want a configuration tool doing things behind your back like moving data.

**You can't create overlapping external locations.** A URL will be rejected if it falls inside the boundaries of an existing external location. For purposes of this team, it makes sense to have one external location per container root.

**Exports are limited.** `dsc resource export` can tell you what grants exist on catalogs, external locations, and credentials. Grants on schemas and tables are [not exported][16] because doing so would require walking all the schemas in your metastore.

**The catalog is visible to all workspaces in the metastore.** This is how Unity Catalog behaves by default. If you only want to give access to one workspace (called [workspace binding][17]), that's something you'll have to do in the future. There's no corresponding resource yet.

## Cleanup

First delete the catalog. Then delete the location and credential. Then delete the Azure resources. When you delete the catalog it deletes schemas, the volume, and all the data in schemas:

```powershell
dsc resource delete --resource LibreDsc.Databricks/Catalog --input '{"name":"sales"}'
dsc resource delete --resource LibreDsc.Databricks/ExternalLocation --input '{"name":"sales-root"}'
dsc resource delete --resource LibreDsc.Databricks/StorageCredential --input '{"name":"sales-storage"}'
```

Both the storage account and access connector live in the resource group created in [part one][01]. You'll want to reuse them in [part three][04].

## What's next

The sales team has a home for their data and no one had to click! There's just one problem. There's still nothing they can query. No compute. [Part three][04] provides them with a compute policy, a SQL warehouse, a secret scope and a folder in Git. It also takes you through a new user's experience exploring the workspace.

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
