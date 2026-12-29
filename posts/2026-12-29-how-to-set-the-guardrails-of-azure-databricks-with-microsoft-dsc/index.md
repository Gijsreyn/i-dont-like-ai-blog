---
title: "How to set the guardrails of Azure Databricks as a platform team with Microsoft DSC"
status: draft            # published puts the post on the site
tags: ["Databricks", "Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "Groups, workspace access and security settings of an Azure Databricks account as two documents you can preview."
feature_image: images/cover.jpg
---

On January 22, 2026, I [submitted a PR][01] to the Databricks CLI. It added one new command, `databricks dsc`, to allow managing a workspace with Microsoft Desired State Configuration (DSC). The PR was closed within a few hours. The feedback was pretty fair: declarative config should either be bundles or Terraform. If you really care about DSC, make it its own CLI.

So I made one. It's called [`dsc-databricks`][02]. For 0.7.0, I rewrote all the resources to use the new [Databricks SDK for Go](https://github.com/databricks/databricks-sdk-go). For 0.8.,0 I added everything this series needed (spoiler).

Rewrites are a great time to ask yourself what you're even doing. Here's what I did: I took the seat of a platform team and wrote three posts working from the outside in:

1. The account and workspace guardrails (this post)
2. [A product team's governed space in Unity Catalog][03]
3. [A new user's productive first day][04]

![Figure 1: Where we are in the series: start with guardrails][24]

And I finished each of them by describing what a user would see. If nobody knows you have a guardrail until they hit it, you only have half a guardrail.

I also discovered what I was missing while writing this series. At the account level, there was only one resource: users. The platform team also needs groups, attaching a workspace to those groups, and configuring the account. These four resources are all new in 0.8.0.

## Two levels and two types of admin

There are two levels in Azure Databricks. Most problems happen when you forget which level you're at:

| Level     | Actors                                         | Decisions made at this level                                                |
|-----------|------------------------------------------------|-----------------------------------------------------------------------------|
| Account   | A few people, account admins                   | Users and groups, which workspace users have access to, account config      |
| Workspace | Many people, workspace admins to get work done | What's available in the workspace (tokens, downloads, compute, permissions) |

Databricks suggests [restricting account admins to a small group of people][05] and getting your day-to-day work done as a workspace admin. This post contains two documents because of the difference between account admins and workspace admins. The first document is deployed by account admins (rarely). The second document is deployed either by workspace admins or by pipelines (a lot).

## Prerequisites

- An Azure subscription where you can create a new resource group.
- Account admin permissions in Azure Databricks and your account ID (located in the [account console][06] under your name in the top right corner).
- PowerShell 7, Azure PowerShell (the Az module), the Bicep CLI, and the Databricks CLI.
- `dsc-databricks` 0.8.0 or newer. Installation instructions are below.
- A region with [serverless compute][07] (needed for part three).

## Install the engine and the resources

`dsc-databricks` is a single executable that contains all the resources. To deploy these resources, the Microsoft DSC engine parses a document and determines the order in which each resource needs to be deployed. It then calls your `dsc-databricks` executable to do the work. For our purposes, you need both the engine and `dsc-databricks`. To use this preview, you must install the [version 3.2 or greater][08] DSC engine:

```powershell
Install-PSResource -Name PSDSC -Repository PSGallery
Install-DscExe -IncludePrerelease

winget install --exact --id LibreDsc.DscDatabricks
```

Resource manifests are little JSON files that the engine uses to find resources. They're created by the executable. To let the engine know where these manifests are, add:

```powershell
dsc-databricks manifest --out-dir C:\dsc-resources\databricks
$env:DSC_RESOURCE_PATH = 'C:\dsc-resources\databricks'

dsc resource list 'LibreDsc.Databricks/*'
```

There will be 26 resources, so you'll have to rerun `manifest` after every upgrade to ensure the manifests are owned by the executable.

> [!WARNING]
> Don't rely on searching `PATH` for manifests; use `DSC_RESOURCE_PATH` instead. If you use additional DSC resources, you'll need to include paths to their folders as well (remember to use a semicolon on Windows).

## The workspace (with an Azure Verified Module)

This series needs a workspace. Create one and save it in a file called `main.bicep`. This one uses the [Azure Verified Module for Databricks][09]:

```bicep
@description('The region of the workspace. It has to support serverless compute.')
param location string = resourceGroup().location

@description('The name of the workspace.')
param workspaceName string = 'dbw-platform-demo'

module workspace 'br/public:avm/res/databricks/workspace:0.12.1' = {
  name: 'workspace'
  params: {
    name: workspaceName
    location: location
    skuName: 'premium'
    disablePublicIp: true
    defaultCatalog: {
      initialType: 'UnityCatalog'
    }
    tags: {
      purpose: 'platform-demo'
    }
  }
}

@description('The address of the workspace, for DATABRICKS_HOST.')
output workspaceUrl string = 'https://${workspace.outputs.workspaceUrl}'

@description('The numeric ID of the workspace in the Databricks account, for the workspace assignment.')
output workspaceId string = workspace.outputs.workspaceResourceId
```

Ignore the second output. Note how weirdly named it is in the module. The `workspaceResourceId` is the ID that Databricks assigns to the workspace (i.e. the number at the end of the workspace address). It's _not_ the resource ID that Azure assigns to it (as [these module outputs][25] would lead you to believe). Databricks needs this ID to tell which workspace a group belongs to.

Create the workspace. Be sure to keep both outputs:

```powershell
Connect-AzAccount
New-AzResourceGroup -Name 'rg-platform-demo' -Location 'northeurope'

$deployment = New-AzResourceGroupDeployment -ResourceGroupName 'rg-platform-demo' -TemplateFile 'main.bicep'
$workspaceUrl = $deployment.Outputs.workspaceUrl.Value

@{ parameters = @{ workspaceId = [long] $deployment.Outputs.workspaceId.Value } } |
    ConvertTo-Json | Set-Content -Path 'account.parameters.json'
```

## Sign in twice

Resources sign in using the Databricks SDK. If you want to do it on your local machine, the easiest way is to use a profile for the Databricks CLI. You need to create one profile for each level:

```powershell
databricks auth login --host https://accounts.azuredatabricks.net --account-id <account-id> --profile platform-account
databricks auth login --host $workspaceUrl --profile platform-demo
```

`DATABRICKS_CONFIG_PROFILE` controls which profile a doc is applied to. I set it right before running any commands in this post because I'm prone to accidentally applying the wrong doc to the wrong level.

## The account document

Save this as `account.dsc.config.yaml`:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
parameters:
  workspaceId:
    type: int
resources:
  - name: platform admins
    type: LibreDsc.Databricks/AccountGroup
    properties:
      display_name: platform-admins

  - name: sales engineers
    type: LibreDsc.Databricks/AccountGroup
    properties:
      display_name: sales-engineers

  - name: sales analysts
    type: LibreDsc.Databricks/AccountGroup
    properties:
      display_name: sales-analysts

  - name: platform admins run the workspace
    type: LibreDsc.Databricks/WorkspaceAssignment
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/AccountGroup', 'platform admins')]"
    properties:
      workspace_id: "[parameters('workspaceId')]"
      group_name: platform-admins
      permissions: [ADMIN]

  - name: sales engineers work in the workspace
    type: LibreDsc.Databricks/WorkspaceAssignment
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/AccountGroup', 'sales engineers')]"
    properties:
      workspace_id: "[parameters('workspaceId')]"
      group_name: sales-engineers
      permissions: [USER]

  - name: sales analysts work in the workspace
    type: LibreDsc.Databricks/WorkspaceAssignment
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/AccountGroup', 'sales analysts')]"
    properties:
      workspace_id: "[parameters('workspaceId')]"
      group_name: sales-analysts
      permissions: [USER]

  - name: partner powered AI features are on
    type: LibreDsc.Databricks/AccountSetting
    properties:
      setting_name: llm_proxy_partner_powered
      value: "true"

  - name: a workspace cannot decide otherwise
    type: LibreDsc.Databricks/AccountSetting
    properties:
      setting_name: llm_proxy_partner_powered_enforce
      value: "true"
```

![Figure 2: One document for the groups, their way into the workspace and the settings of the account][27]

Three things happen in this document.

**These are account groups.** Groups you define within a workspace are [workspace-local groups][10]. You can't give them anything via Unity Catalog. Since we're assigning privileges to these groups in part two, the groups have to live in the account.

If you're reading this document, groups probably live in Microsoft Entra ID. If you created your account after August 1, 2025, you have [automatic identity management][11] enabled by default, meaning you can use an Entra ID group as-is. In that case, you should remove the three `AccountGroup` blocks and leave assignments as is. The demo creates these groups to be self-contained. To experience part two as a user, log into the account console and add yourself to `sales-engineers` under **User management**.

**Groups gain access to a workspace via assignments.** It's possible for an account group to live for a while and its members not be able to access any workspaces. An `WorkspaceAssignment` resource links an account group and a workspace. You can assign either `USER` or `ADMIN` access. As of September 14, 2026, Databricks chooses a principal's entitlements [when they are added][12]. We're not using this resource to specify entitlements, only access levels. So the groups are given the same entitlements as the workspace granted its users: access to the workspace and access to Databricks SQL.

**All these settings are account-wide decisions.** The values are all strings, even if they're yes or no:

| Setting                             | This document decides                                    |
|-------------------------------------|----------------------------------------------------------|
| `llm_proxy_partner_powered`         | [Partner AI features are available][14]                  |
| `llm_proxy_partner_powered_enforce` | An account value takes precedence over a workspace value |

Note how these are both policy decisions. You don't want your data run through a partner's model? Put `"false"` in these two blocks in a file somebody approved.

The [resource's reference][15] contains a list of the six settings the resource understands. Databricks uses the same list of settings in the [Settings API keys reference][16].

You won't find one setting I wished were in this document. `restrict_workspace_admins` is one of the account's settings. When I tried setting it, my account replied with `Setting restrict_workspace_admins cannot be modified by you`. Though you can set it on each workspace individually, so look for it in the second document.

## Preview first before executing

Try what you want to do first without --what-if:

```powershell
$env:DATABRICKS_CONFIG_PROFILE = 'platform-account'

dsc config --parameters-file account.parameters.json set --what-if --file account.dsc.config.yaml
```

Nothing will be generated. Notice that for each resource, there is both the existing state and the future state. For a group, that looks like:

```yaml
metadata:
  Microsoft.DSC:
    executionType: whatIf
results:
- name: sales engineers
  type: LibreDsc.Databricks/AccountGroup
  result:
    beforeState:
      _exist: false
      display_name: sales-engineers
    afterState:
      _exist: true
      display_name: sales-engineers
    changedProperties:
    - display_name
- name: sales engineers work in the workspace
  type: LibreDsc.Databricks/WorkspaceAssignment
  result:
    beforeState:
      _exist: false
      group_name: sales-engineers
      workspace_id: 1234567890123456
    afterState:
      _exist: true
      group_name: sales-engineers
      permissions:
      - USER
      workspace_id: 1234567890123456
    changedProperties:
    - group_name
    - permissions
    - workspace_id
```

Note I don't include timings. A resource uses `_exist: false` to indicate something doesn't exist. For groups there's no `id` in `afterState`, because the account assigns one when you create the group. Notice that I don't include a `principal_id` when predicting what will happen if you assign that group. I specifically designed it this way: you should be able to read and understand a doc that creates and assigns a group all at once, even if the group doesn't exist yet.

The interesting part about a setting is that settings always exist. `beforeState` tells you what the account currently insists on and `changedProperties` will have `value` when your document says something different. In my account, both of those properties already had the same value my document did, so I have empty `changedProperties`s for them.

If the what-if shows you what you expect, remove the --what-if:

```powershell
dsc config --parameters-file account.parameters.json set --file account.dsc.config.yaml
```

Do this twice. The second time will do nothing, because each resource checks with the account to see what exists. Nothing could possibly be wrong in your state file.

Why is the first time so slow? The account doesn't include the group in the second (because you just created it), so it can't make an assignment until it knows about the group. Took me about a minute for three groups.

## The workspace document

Moving up a level. Save this to `workspace.dsc.config.yaml`:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: workspace admins cannot take over the work of others
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: restrict_workspace_admins
      value: RESTRICT_TOKENS_AND_JOB_RUN_AS

  - name: a token lives sixty days at most
    type: LibreDsc.Databricks/WorkspaceConf
    properties:
      key: maxTokenLifetimeDays
      value: "60"

  - name: notebook results stay in the workspace
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: enable_results_downloading
      value: "false"

  - name: query results stay in the workspace
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: sql_results_download
      value: "false"

  - name: result tables are not copied to the clipboard
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: enable_notebook_table_clipboard
      value: "false"

  - name: notebooks are not exported
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: enable_export_notebook
      value: "false"
```

Why two resources? Because there are a couple of APIs for settings in Databricks. There's `WorkspaceConf`, an old one (just a list of keys). And there's `WorkspaceSetting`, the new Settings API. Only the [old one][18] has a token lifetime. It's not [part of the new one's list][16].

The one I wouldn't miss? **Restricting the workspace admins**. Otherwise, a workspace admin can change who owns a job to anyone and execute it as someone who doesn't have their own permissions. By restricting it, the workspace admin can only make themselves the owner and can't [execute a job as someone else][13]. You can only change this if you're an account admin and in the workspace.

**Token lifetime** has news. Databricks is [reducing the default lifetime for personal access tokens][17]. If you don't set a token lifetime, Databricks will set it to 14 days starting December 17, 2026, for new accounts and March 15, 2027, for existing accounts. So at most, tokens will only be valid for one year starting March 15, 2027. You're limited by `maxTokenLifetimeDays` to less than that in your own workspace (Databricks [recommends you set this lower than 90 days][18]). I'm setting mine to 60. Note that this will only impact new tokens. Existing ones retain their creation date.

**Those four switches** are four of the six [data exfiltration safeguards][19] Databricks provides for the workspace UI: download notebook output, download query output, copy output table, and export notebook. The other two concern files in volumes and MLflow artifacts. Mine don't prevent someone who wants to exfiltrate data. They just prevent the unconsidered data exfiltration: exporting to Excel.

Be honest with yourself. If you have a team of analysts living in Excel, this list is too restrictive. Fine. I'm not saying these settings are right. I'm saying if you want to know what your workspace's settings are, they're here. There's even a little comment describing what they do.

Preview and apply the changes using the workspace's profile:

```powershell
$env:DATABRICKS_CONFIG_PROFILE = 'platform-demo'

dsc config set --what-if --file workspace.dsc.config.yaml
dsc config set --file workspace.dsc.config.yaml
```

> [!IMPORTANT]
> I've omitted a couple of juicy settings. Both `automatic_cluster_update` and `enhanced_security_monitoring` consist of one line in this file. Both cause the workspace to consume the [Enhanced Security and Compliance add-on][20], which you'll be charged for. Only enable them if you want to, not because some blog post included them in a list.

## What the user sees

Nothing. When it works, the account doc is invisible. A `sales-engineers` member visits the URL to this workspace and checks in. A member in no groups tries and fails; that's the right answer.

Here are some subtle traces of the workspace doc:

- Results in notebook cells don't have a download link in their menus (nor do results in the SQL editor).
- Tables in results can't be copied to the clipboard.
- Notebook menus don't have an export option.
- New access tokens in **Settings** > **Developer** > **Access tokens** can only be 60 days long.

Workspace admins see something else. They can change themselves to be the owner of any job (and only themselves).

Note that you should announce this change before you make it. Users expect to be able to download things on Tuesdays. Otherwise, there will be a ticket. And they'll be right.

## Just make sure it does

Someone makes one click in a portal and changes some property. You can easily learn:

```powershell
dsc config test --file workspace.dsc.config.yaml
```

Every item is returned with `inDesiredState`. If it's `false`, it lists which property was different. Just fire this command off each night in a pipeline, and Wednesday morning you know what got changed on Tuesday. A subsequent `set` will fix things.

Note also that `set` returns an exit code of 0 if something is different. So if you only run `set` in a pipeline, it will always stay green. Tell it to fail if the result doesn't match:

```powershell
$test = dsc config test --output-format json --file workspace.dsc.config.yaml | ConvertFrom-Json
$drift = @($test.results | Where-Object { -not $_.result.inDesiredState })
if ($drift) { throw "Changed by hand: $($drift.name -join ', ')" }
```

## When to stop

Better to tell you now than halfway through.

- **You don't get rid of blocks by deleting them.** In DSC, only things that you give names to get touched. To delete a group, you simply add `_exist: false` to its block. You can't delete a setting. You just assign it a value.
- **There's a delay with some settings.** Some settings don't get to running compute until you restart (e.g. [`disable_legacy_dbfs`][26]). Some reads lag writes. When I increased the token lifetime, Databricks continued to return the old value for 45 seconds or so. Then it started flipping back and forth. It would be wrong to check for drift immediately after applying something. The same is true of new groups, just longer. For several minutes after the first apply, when I checked my account, it sometimes said a group existed and sometimes not.
- **Not everything's a resource.** You can't do these things yet: associate a metastore with a workspace, configure network connectivity, add IP access lists, create budgets, or set your account's Personal Compute setting. See the [list of resources][21] to know what exists.
- **You can't assign entitlements to groups.** Remember the assignment above.
- **Existing workspaces have history.** Since October 8, 2026, new workspaces will be [sans legacy features][22]. Older workspaces may include DBFS and the Hive metastore. Settings like `disable_legacy_access` and `disable_legacy_dbfs` are properties of a `WorkspaceSetting`. You don't want to migrate these properties in a demo.

So if you've got Databricks described in Terraform and you're happy with that, don't bother. I created all this assuming you already had your configuration in Microsoft DSC and the only thing missing was Databricks.

## Cleanup

If you proceed to [part two][03], leave all the resources alone. If you want to get rid of things, delete the groups and then the resource group. Remember, the workspace's settings are part of the workspace:

```powershell
$env:DATABRICKS_CONFIG_PROFILE = 'platform-account'

foreach ($group in 'platform-admins', 'sales-engineers', 'sales-analysts') {
    dsc resource delete --resource LibreDsc.Databricks/AccountGroup --input (@{ display_name = $group } | ConvertTo-Json -Compress)
}

Remove-AzResourceGroup -Name 'rg-platform-demo' -ForceDeletionType 'Microsoft.Databricks/workspaces'
```

The two account settings are left unchanged. If the preview tells you they changed, set them back to the `beforeState`. (That's how you set one to `false` if `beforeState` had a `true` in it):

```powershell
dsc resource set --resource LibreDsc.Databricks/AccountSetting --input (@{ setting_name = 'llm_proxy_partner_powered'; value = 'false' } | ConvertTo-Json -Compress)
```

If you don't specify `-ForceDeletionType`, the [managed resource group won't get deleted][23] and you'll continue paying for the storage account.

## What is next

Your account knows who the sales team is. They have access to your workspace. Your workspace has rules. The team doesn't have any data yet. In [part two][03] you give the sales team a catalog with their own storage, create two schemas, and apply grants—all with one document.

Where are your workspaces' settings currently stored? In a file? In someone's head who's clicking stuff?

<!-- Link reference definitions -->
[01]: https://github.com/databricks/cli/pull/4349
[02]: https://libredsc.github.io/dsc-databricks/
[03]: /how-to-give-a-product-team-a-governed-place-in-unity-catalog-with-microsoft-dsc/
[04]: /how-to-give-a-databricks-user-a-working-first-day-with-microsoft-dsc/
[05]: https://learn.microsoft.com/azure/databricks/admin/users-groups/best-practices
[06]: https://accounts.azuredatabricks.net
[07]: https://learn.microsoft.com/azure/databricks/resources/feature-region-support#serverless-availability
[08]: https://libredsc.github.io/dsc-databricks/getting-started/
[09]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/databricks/workspace
[10]: https://learn.microsoft.com/azure/databricks/admin/users-groups/groups#group-sources
[11]: https://learn.microsoft.com/azure/databricks/admin/users-groups/automatic-identity-management/
[12]: https://learn.microsoft.com/azure/databricks/security/auth/system-group-entitlements-migration
[13]: https://learn.microsoft.com/azure/databricks/admin/workspace-settings/restrict-workspace-admins
[14]: https://learn.microsoft.com/azure/databricks/databricks-ai/partner-powered
[15]: https://libredsc.github.io/dsc-databricks/reference/resources/account-setting/
[16]: https://learn.microsoft.com/azure/databricks/admin/workspace-settings/settings-api
[17]: https://learn.microsoft.com/azure/databricks/release-notes/whats-coming
[18]: https://learn.microsoft.com/azure/databricks/admin/access-control/tokens
[19]: https://learn.microsoft.com/azure/databricks/security/network/data-exfiltration-protection/architecture
[20]: https://learn.microsoft.com/azure/databricks/security/privacy/enhanced-security-compliance
[21]: https://libredsc.github.io/dsc-databricks/reference/
[22]: https://learn.microsoft.com/azure/databricks/admin/account-settings/legacy-features
[23]: https://learn.microsoft.com/azure/databricks/admin/workspace/delete-workspace#force-delete-the-workspace-catalog
[24]: images/series-map.jpg
[25]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/databricks/workspace#outputs
[26]: https://learn.microsoft.com/azure/databricks/dbfs/disable-dbfs-root-mounts
[27]: images/account-document.jpg
