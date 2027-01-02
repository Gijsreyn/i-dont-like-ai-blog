---
title: "How to give a Databricks user a working first day with Microsoft DSC"
status: published           # published puts the post on the site
tags: ["Databricks", "Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "Compute, a warehouse, secrets and a Git folder: all contained in one configuration document."
feature_image: images/cover.jpg
---

This is part three of a three part series about using [`dsc-databricks`][01] to provision Azure Databricks from a platform team.

1. [The guardrails of the account and the workspace][02]
2. [A governed place in Unity Catalog for a product team][03]
3. Getting the user up and running on day one (this post)

![Figure 1: Where we are in the series: the last stop, the first day of the user][14]

A platform team's success or failure depends on how new hires spend their first hour. I'm sure you know what happens when they don't. The user logs into Databricks. Their workspace is blank. They send a chat message asking which cluster to use. They get three answers back. By lunch they've spun up a cluster with sixteen workers because they could.

Parts one and two set up groups, a workspace with guardrails, and a catalog. Unfortunately the sales team can't even run a query yet. They need everything in this part to make that possible. Plus something platform teams almost never do: log in as the user and see what they see.

## What a first day should include

| The user wants to               | So the platform team gives                             |
|---------------------------------|--------------------------------------------------------|
| Run a notebook                  | A compute policy and permission to use it              |
| Run a query                     | A preselected SQL warehouse                            |
| Forget the catalog name         | Their team's catalog as the default workspace catalog  |
| Call APIs on behalf of the team | A secret scope the user can read from but not write to |
| Look at code                    | A Git folder pointing at the `main` branch             |

I had to add two items above. When I started this series, you couldn't use a compute policy and there was no way to give users permission to do so. `dsc-databricks` can create a compute policy, but not the permission. Now it can. Meet `ClusterPolicyPermission`. We're adding it along with the three account resources listed in part one to 0.8.0.

## Prerequisites

- Everything from [part one][02] and [part two][03]: the workspace, groups `sales-engineers` and `sales-analysts`, catalog `sales`.
- Microsoft DSC version 3.2 or higher, and `dsc-databricks` version 0.8.0 or higher.
- Someone with workspace admin privileges to use it. I'm using the workspace profile defined in part one:

```powershell
$env:DATABRICKS_CONFIG_PROFILE = 'platform-demo'
```

## Unbreakable compute

A [compute policy][04] is a set of constraints on what people can do when they spin up a cluster. To define a policy, you have to fix values, constrain them to a list or range, or remove fields. Here's a compute policy to save to a file called `workday.dsc.config.yaml`. Notice it's the first block in the config file. Everything else in this post is added to this block:

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
parameters:
  crmApiToken:
    type: secureString
resources:
  - name: sales compute policy
    type: LibreDsc.Databricks/ClusterPolicy
    properties:
      name: sales-team-compute
      description: Small clusters for the sales team that stop by themselves
      max_clusters_per_user: 1
      definition: |
        {
          "spark_version": { "type": "fixed", "value": "auto:latest-lts", "hidden": true },
          "data_security_mode": { "type": "fixed", "value": "USER_ISOLATION", "hidden": true },
          "node_type_id": { "type": "allowlist", "values": ["Standard_D4ds_v5", "Standard_D8ds_v5"], "defaultValue": "Standard_D4ds_v5" },
          "autoscale.max_workers": { "type": "range", "maxValue": 4, "defaultValue": 2 },
          "autotermination_minutes": { "type": "fixed", "value": 30, "hidden": true },
          "custom_tags.team": { "type": "fixed", "value": "sales" }
        }

  - name: engineers use the policy
    type: LibreDsc.Databricks/ClusterPolicyPermission
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/ClusterPolicy', 'sales compute policy')]"
    properties:
      policy_name: sales-team-compute
      group_name: sales-engineers
      permission_level: CAN_USE
```

`definition` is not an object; it's a JSON string. That's what the API wants. I put it in a YAML block, so it's easier to read. Each line represents something someone would have to decide at half past five:

- `spark_version` is the most recent long-term support version of Spark. No one chooses a Spark version. No one has an old one.
- `data_security_mode` is the default mode for accessing data. You need either [this one][04] or the other one for Unity Catalog to enforce part two grants.
- `node_type_id` only has two options. Now you only have to choose between two node types instead of one hundred.
- `autoscale.max_workers` terminates the cluster when it has sixteen workers.
- `autotermination_minutes` terminates a cluster that was forgotten about over the weekend.
- `custom_tags.team` adds the team's name to each bill. That's what the [admin cheat sheet][05] from Databricks says to do.

The permissions are just one group and one permission. There's only `CAN_USE` in the compute policy. I didn't add the analysts to this doc, so they won't even notice it's there. I'll give them a warehouse.

![Figure 2: Four workers. No room for a fifth.][15]

## A warehouse and the correct default

In the same doc, append the following blocks:

```yaml
  - name: sales warehouse
    type: LibreDsc.Databricks/SqlWarehouse
    properties:
      name: sales
      cluster_size: 2X-Small
      warehouse_type: PRO
      enable_serverless_compute: true
      auto_stop_mins: 10
      min_num_clusters: 1
      max_num_clusters: 2

  - name: engineers query the warehouse
    type: LibreDsc.Databricks/SqlWarehousePermission
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/SqlWarehouse', 'sales warehouse')]"
    properties:
      warehouse_name: sales
      group_name: sales-engineers
      permission_level: CAN_USE

  - name: analysts query the warehouse
    type: LibreDsc.Databricks/SqlWarehousePermission
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/SqlWarehouse', 'sales warehouse')]"
    properties:
      warehouse_name: sales
      group_name: sales-analysts
      permission_level: CAN_USE

  - name: default catalog
    type: LibreDsc.Databricks/WorkspaceSetting
    properties:
      setting_name: default_namespace
      value: sales
```

`warehouse_type: PRO` and `enable_serverless_compute` are the API's way of saying serverless. If you don't specify the type, the API defaults to serverless, and if you do specify it, it defaults to classic. Databricks [recommends][06] setting both because of that. What better place to set them than in a document?

`default_namespace` is the catalog all objects in the workspace are created in by default. Set this, and you can write `SELECT * FROM curated.orders` instead of `SELECT * FROM sales.orders`. There are two gotchas the [docs][07] mention. If you change `default_namespace`, it breaks any code relying on the old one. And anything currently running will have the old default namespace.

## Something they can read but not write

```yaml
  - name: sales secret scope
    type: LibreDsc.Databricks/SecretScope
    properties:
      scope: sales

  - name: crm api token
    type: LibreDsc.Databricks/Secret
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/SecretScope', 'sales secret scope')]"
    properties:
      scope: sales
      key: crm-api-token
      string_value: "[parameters('crmApiToken').secureString]"

  - name: engineers read the secrets
    type: LibreDsc.Databricks/SecretAcl
    dependsOn:
      - "[resourceId('LibreDsc.Databricks/SecretScope', 'sales secret scope')]"
    properties:
      scope: sales
      principal: sales-engineers
      permission: READ
```

There isn't one. It's a `secureString` parameter you give when you apply. When you commit a file (a document), the secret is part of the history even if you remove the line.

Note the `.secureString` in the expression. The engine stores your secure value in a wrapper. It won't let you assign the secure value to a property expecting something more like a string. You have to use `.secureString` to unwrap it where you need to. Note also how the [tutorial for this project][08] shows you the other part of the deal: a function called `secret()` that takes a vault.

`string_value` is only settable. Databricks will never read this value. It won't appear when you `get` anything, in an export or in a preview. There are two implications for this. Whenever you apply, Databricks will overwrite the value. How can the resource know if it's been updated? Second, every time Databricks does a drift check, it flags this single property as differing. Use `string_value` to mean "cannot be checked". Then forget about trying to figure out who modified it.

![Figure 3: What DSC can set but cannot check][16]

## The code

```yaml
  - name: sales pipelines
    type: LibreDsc.Databricks/Repo
    properties:
      path: /Repos/platform@idontlikeai.dev/sales-pipelines
      url: https://github.com/idontlikeai/sales-pipelines
      provider: gitHub
      branch: main
```

This is the checkout jobs use and is maintained on `main`. Individuals work in their own Git folders. You might want to know:

- There must be a parent folder. A user's folder under `/Repos` is created by Databricks, so I use the folder for the identity that applies the document.
- Git credentials aren't handled by this resource. If you're using a private repo, you'll have to add a credential for that identity in the workspace first.
- Only `branch` is changed after creation. If you set a new `url`, it will delete and re-create your folder.
- Be careful of the branch name. If the branch doesn't exist in the repo, Databricks will create your folder on the default branch, and you'll receive an error.

## Preview and apply

Pass the secret in a file git ignores or from your pipeline's secret store:

```yaml
# workday.parameters.yaml
parameters:
  crmApiToken: <the value>
```

Again same two commands as in other parts. The parameters are for `dsc config` and should appear before `set`:

```powershell
dsc config --parameters-file workday.parameters.yaml set --what-if --file workday.dsc.config.yaml
dsc config --parameters-file workday.parameters.yaml set --file workday.dsc.config.yaml
```

Notice there is no `policy_id` in the preview because Databricks assigns one when you create the policy. We are predicting permissions (but there is no policy or warehouse to predict them against). We're just telling you what you specified. We can't know anything more.

## Two things I couldn't click

I tried to make the document self-contained. Here are two things I couldn't click.

First: what's the default warehouse in a workspace? The one that gets checked when you open the SQL editor? When you create a workspace, you have to specify the warehouse's ID. And you can't have an ID until you have a warehouse. So a workspace admin has to select one in **Settings** > **Compute** after the first apply. Then users can [set their own default][09], which overrides the workspace's.

Second: Personal Compute. You can all take advantage of the [Personal Compute policy][13] unless your account admin changes the policy to **Delegate** in the account console. When it's turned on, you've got a neighbor in your list of policies named 'all' that never stops clusters. We don't have a resource to represent that yet.

I'd rather tell you about two clicks than try to make the document self-contained.

## Day one as the user

Now log in as someone else. That's the review that matters.

**An engineer** goes to **Compute** and clicks **Create compute**. They see one policy, `sales-team-compute`, because Personal Compute has been delegated. They enter a name and choose one of two sizes. They don't get to specify the runtime, access mode, or auto-termination time because all that is determined by the policy. They're only allowed four workers. The cluster shuts itself down after half an hour of idleness. If they try to start another cluster while the original is running, they get an error.

To get a token in a notebook, I:

```python
token = dbutils.secrets.get(scope="sales", key="crm-api-token")
print token  # prints [REDACTED]
```

I get an error if I specify a different scope. These guys have `READ`.

**An analyst** goes to the SQL editor. They see that their default warehouse is `sales`. To show them all the data the warehouse has access to, we return a token when you query without specifying a catalog or sending a chat message with a question:

```sql
SELECT * FROM curated.orders;
```

The analyst has no compute policy and can't start a cluster. They didn't want to.

**Both** read the team's code from the workspace browser, from the branch production is running on.

![Figure 4: Same workspace, different first day][17]

There's no runtime, node type, or catalog selected. That's a platform. They're still available. Someone must have once decided which to use, documented the decision, and had it reviewed.

## So don't change it

The three files in this series live in a repository. Here's all a pipeline does with them:

| Moment          | Command                               | Result                                  |
|-----------------|---------------------------------------|-----------------------------------------------|
| A pull request  | `dsc config set --what-if --file ...` | All the changes for the reviewer           |
| A merge         | `dsc config set --file ...`           | All the changes, or nothing if there aren't any  |
| Every night     | `dsc config test --file ...`          | Whatever someone manually changed since yesterday |

A pipeline has no way to log into a browser. Register a service principal with an OAuth secret that gets picked up by the Databricks SDK inside `dsc-databricks`, from the environment variables `DATABRICKS_HOST`, `DATABRICKS_CLIENT_ID`, and `DATABRICKS_CLIENT_SECRET`. Follow my advice from the [ABAC post][10] and register two service principals, one with read and the other with write access. Pipelines run the files from pull requests before anyone's approved them.

## Things you won't get out of this series

Let me also be clear about what's _not_ here.

- **Jobs, pipelines and notebooks.** These are a project that travels around. [Declarative Automation Bundles][11] exist to describe exactly that. Bundles are what a product team delivers; DSC is what a platform team guarantees.
- **The network.** We don't have any resources to describe private endpoints, network connectivity settings, or IP access lists.
- **Deleting things.** There's no such thing as deleting a block from a document. If you want a block not to exist, you write `_exist: false`.
- **Group entitlements.** When you assign a group to a workspace, they inherit default entitlements. There's currently no way to set entitlements by group.

If you already use Terraform to describe everything, stick to it. I wrote this because all my config is in Microsoft DSC and I want Databricks to be in the same document as the rest of it.

## Cleanup

```powershell
dsc resource delete --resource LibreDsc.Databricks/Repo --input '{"path":"/Repos/platform@idontlikeai.dev/sales-pipelines"}'
dsc resource delete --resource LibreDsc.Databricks/SecretScope --input '{"scope":"sales"}'
dsc resource delete --resource LibreDsc.Databricks/SqlWarehouse --input '{"name":"sales"}'
dsc resource delete --resource LibreDsc.Databricks/ClusterPolicy --input '{"name":"sales-team-compute"}'
```

Removing the scope will delete the scope's secret and access list. Before you delete `sales` in part two's cleanup, make sure to reassign `default_namespace` to the same catalog as your workspace. Finally, delete the resource group as you did in part one.

## Conclusion

This project has three documents and two Bicep files. The first document defines who can access what in a workspace. The second gives a team a home for their data. The third document ensures a colleague's first day is spent working instead of configuring things.

There's nothing novel about this. It's just a list of all the decisions you've probably already made somewhere. Maybe there's a wiki page about it. Maybe someone's head. Maybe you did it in the portal. What I'm describing is writing all those decisions in a format that can preview, deploy, and validate itself.

Doesn't your resource exist? [Open an issue][12] and tell me what you need to configure. Four resources exist solely for this series. If you need a fifth one for your own purposes, I'd be happy to add it.

<!-- Link reference definitions -->
[01]: https://libredsc.github.io/dsc-databricks/
[02]: /how-to-set-the-guardrails-of-azure-databricks-with-microsoft-dsc/
[03]: /how-to-give-a-product-team-a-governed-place-in-unity-catalog-with-microsoft-dsc/
[04]: https://learn.microsoft.com/azure/databricks/admin/clusters/policy-definition
[05]: https://learn.microsoft.com/azure/databricks/cheat-sheet/administration
[06]: https://learn.microsoft.com/azure/databricks/compute/sql-warehouse/warehouse-types#what-are-the-warehouse-type-defaults
[07]: https://learn.microsoft.com/azure/databricks/catalogs/default
[08]: https://libredsc.github.io/dsc-databricks/tutorials/manage-secrets-with-a-configuration/
[09]: https://learn.microsoft.com/azure/databricks/compute/sql-warehouse/create#set-a-user-level-default-warehouse
[10]: /how-to-roll-out-abac-on-databricks-views-as-a-platform-team/
[11]: https://learn.microsoft.com/azure/databricks/dev-tools/bundles/
[12]: https://github.com/LibreDsc/dsc-databricks/issues
[13]: https://learn.microsoft.com/azure/databricks/admin/clusters/personal-compute
[14]: images/series-map.jpg
[15]: images/compute-policy.jpg
[16]: images/write-only-secret.jpg
[17]: images/day-one.jpg
