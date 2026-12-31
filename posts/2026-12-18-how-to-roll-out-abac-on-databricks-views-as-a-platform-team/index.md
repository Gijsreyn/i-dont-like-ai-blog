---
title: "How to roll out ABAC on Databricks views as a platform team"
status: published            # published puts the post on the site
tags: ["Databricks", "Azure"]
custom_excerpt: "Protect tables and views with the same governed tags and policies, kept as code by the platform team."
feature_image: images/cover.jpg
feature_image_alt: ''
---

Here is a view with two security rules in it:

```sql
CREATE VIEW sales.customer_value AS
SELECT
  c.name,
  CASE WHEN is_account_group_member('pii-readers') THEN c.email ELSE '***' END AS email,
  CASE WHEN is_account_group_member('finance-readers') THEN SUM(o.amount) END AS lifetime_value
FROM sales.customers AS c
JOIN sales.orders AS o ON o.customer_id = c.customer_id
GROUP BY c.name, c.email;
```

That should work. But if someone else builds a similar view on some other group or maybe misspells it, then you have to inspect all the views to know about the emails they see.

If you take out both `CASE` statements from the view (only doing join and sum) then, for example, for customer Anna at the end of this article, you will get:

| Who runs the query                                       | email                  | lifetime_value |
|----------------------------------------------------------|------------------------|----------------|
| Anybody but a data steward, before the view was reviewed | no row at all          | no row at all  |
| An analyst, after the review                             | `a***@idontlikeai.dev` | NULL           |
| A member of `finance-readers`                            | `a***@idontlikeai.dev` | 200.50         |

Not something that needs to be implemented by the product team. The platform team can define three policies simultaneously for all views.

It's attribute-based access control (ABAC) in Unity Catalog. It has been [generally available since April][02] for tables and for views since [December 8, 2026][01]. Below I demonstrate how such a thing could be done by a platform team: from an empty resource group to a pipeline which will handle the policies. And if you want to describe to an auditor what they can see, there are also [queries for that](#questions-that-an-auditor-might-want-to-ask) prior to any Bicep.

## One rule for every view

Instead of `CASE` you will have:

- A **governed tag** to define what a column is. This is a key with a predefined set of values like `pii` with values like `email` and `phone` which is defined once for the entire account.
- A **function** in Unity Catalog to perform the action (masking a value or determining if a row can be seen).
- A **policy** to tie the two together: apply this function to all columns or tables with this tag for these people on this catalog.

![Figure 1: One policy for tables and views][20]

Policy on a catalog applies to all objects in the catalog also future ones. No new syntax for views. The `FOR TABLES` in a policy will refer to tables and views so existing policies apply as well.

What is the reason for tagging a view separately? Masking on a table should protect access via a view as well since [policies are evaluated for the user that runs the query][05] and not for the owner of the view. However, the `lifetime_value` is not present in any table but computed in the view and therefore could not be tagged before.

## Closed until somebody has looked

One problem with this approach is that policies apply to things that are tagged. Therefore anything that is not tagged cannot be protected.

Instead start all objects in the schema of a product team with tag `classification = unverified` and use a policy to block access to all rows of anything with that tag. Then a data steward can tag the columns and upgrade the tag to `verified`. This approach is also described by Databricks in [Secure new tables by default][13].

![Figure 2: From quarantine to readable][22]

If someone misses something they get an empty view and a question instead of a readable view without a question.

## Who does what

Now the task can be separated between those who create the policies and those who know about the tables.

![Figure 3: Who does what][21]

Which translates into permissions:

| Role          | Does                                     | Needs                                                                                      |
|---------------|------------------------------------------|--------------------------------------------------------------------------------------------|
| Platform team | Creates the tags, functions and policies | `CREATE` and `MANAGE` on governed tags and `MANAGE` on catalog                             |
| Product team  | Creates tables and views                 | `CREATE TABLE` and `USE SCHEMA` on their schema                                            |
| Data steward  | Tags the columns and releases the object | `ASSIGN` on governed tags, `APPLY TAG` on objects and use privileges on catalog and schema |
| Analyst       | Queries                                  | `SELECT` on view and use privileges on catalog and schema                                  |

A data steward may remove a mask independently of a policy. Since changing a tag changes the applicable policy then [`ASSIGN` on a governed tag][07] is a security permission. Being owner of a view does not give ability to assign a governed tag to it which prevents a product team from publishing their own work.

Exempt pipelines may also remove masks. They write actual values into the resulting table which will not be tagged.

## Questions that an auditor might want to ask

There is a way to answer "Who sees the real email addresses?" using SQL. The following query finds all columns which have a tag `pii = email` and shows what mask they are covered by and who is exempt from the mask:

```sql
SELECT t.schema_name, t.table_name, t.column_name, p.policy_name,
p.except_principals AS sees_the_real_value
FROM information_schema.column_tags AS t
LEFT JOIN information_schema.abac_policy_definitions AS p
ON p.policy_type = 'COLUMN_MASK'
AND exists(p.governed_tags, g -> g.tag_key = t.tag_name AND g.tag_value = t.tag_value)
WHERE t.tag_name = 'pii' AND t.tag_value = 'email'
ORDER BY t.table_name;
```

For the example in this post, the query returns one row for the view and one for the table:

| schema_name | table_name     | column_name | policy_name | sees_the_real_value |
|-------------|----------------|-------------|-------------|---------------------|
| sales       | customer_value | email       | mask_email  | `["pii-readers"]`   |
| sales       | customers      | email       | mask_email  | `["pii-readers"]`   |

If you see an empty `policy_name` then you found a problem. There is a tag on the column but it is not covered by any mask. If you replace `email` with `phone` after creating such a column you will find one gap that I left in this demo on purpose. The tag permits `phone` but there is no policy covering it.

This query queries policies from a view available in [Public Preview][32]. It only returns policies for objects where you have either `READ METADATA` or `MANAGE` permissions. Otherwise all `policy_name` will be empty. Also note that it only considers tags. For policies with more complex conditions you need to inspect the policy directly.

Four things are missing from this result:

- **Members of the group** - where to find them in Microsoft Entra ID / account console (`pii-readers`)
- **Can anyone query?** No one without `SELECT`. Use `SHOW GRANTS ON VIEW sales.customer_value` to find out.
- **Untagged columns** - they will be invisible. See also the quarantine and the test in the [pipeline](#keeping-it-that-way)
- **Propagation time** - once I took myself out of a group it took four and a half minutes until the data was hidden again.

The way to get “who did what and when” is through the audit log which contains information about [policies and tags][33], and about groups:

```sql
SELECT event_time,
       action_name,
       user_identity.email AS changed_by,
       request_params
FROM   system.access.audit
WHERE  event_date >= CURRENT_DATE() - 30
       AND action_name IN ( 'createEntityTagAssignment',
                            'deleteEntityTagAssignment',
                            'createPolicy',
                                               'deletePolicy',
                            'addPrincipalsToGroup', 'removePrincipalsFromGroup'
                          )
ORDER  BY event_time DESC; 
```

Note that this is not real-time. When I queried this half an hour later, it showed the changes on the group but not the policies I just created within these minutes.

There is a nice but incorrect statement that will not produce the correct output: `SHOW EFFECTIVE POLICIES ON TABLE sales.customer_value` will show all three policies (including quarantine) although the view is released. This is showing possible policies and not whether the tags are matching. Remember that for a view you still use `ON TABLE`.

If you are not building the platform, then you can end here. The next two parts do not require the code: [Two layers, two masks](#two-layers-two-masks) about masking both a table and a view and [Starting with the views you already have](#starting-with-the-views-you-already-have) about migrating your existing views.

## Building it

In this part, we build it from scratch (from an empty resource group) to the pipeline. Prerequisites are: An Azure subscription, an Azure Databricks admin role, PowerShell 7 with `Az` module, Bicep CLI, and Databricks CLI. Also pick a region that has support for [serverless compute][08].

I ran everything up to the pipeline in a new workspace in North Europe using a warehouse with Databricks SQL 2026.48. For the tagging view column, you require [Databricks SQL 2026.47 or Databricks Runtime 19][34] or higher. If you don't have the workspace already, note that features are rolled out gradually, and for some workspaces (for example, compliance security profile) you may need to enable **ABAC on Views** from the [Previews page][04] by an admin.

> [!WARNING]
> Governed tags exist once per account, also when you create them from a demo workspace. If somebody already uses a tag with the key `pii`, making it governed [affects every object that has it][09]. Use a test account, or pick other keys.

I took that advice myself. In the screenshots the tags and the groups start with `abacdemo`, and the code uses the short names.

All of it fits in one repository of the platform team. We go through it in the order in which things depend on each other: the workspace, the tags, the functions and then the policies.

```text
abac-platform/
  main.bicep
  AbacPlatform.psm1
  azure-pipelines.yml
  tags/
    classification.json
    pii.json
    sensitivity.json
  policies/
    hide_confidential_amount.json
    mask_email.json
    quarantine_unverified.json
  sql/
    functions.sql
    schema.sql
    product.sql
    classify.sql
    untagged.sql
```

### The workspace

It starts with a workspace to try this in. `main.bicep` uses the [Azure Verified Module for Databricks][10]:

```bicep
@description('The region of the workspace. It has to support serverless compute.')
param location string = resourceGroup().location

@description('The name of the workspace. Unity Catalog names the catalog of the workspace after it.')
param workspaceName string = 'dbw-abac-demo'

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
      purpose: 'abac-demo'
    }
  }
}

@description('The address of the workspace, for the Databricks CLI.')
output workspaceUrl string = 'https://${workspace.outputs.workspaceUrl}'
```

[The Bicep file for the workspace](abac-platform/main.bicep)

ABAC requires Unity Catalog, which means that the workspace catalog will be of type `UnityCatalog`. The clusters will have [no public IP addresses][19] due to `disablePublicIp`. This value defaults to `false` in version 0.12.1 of the module if not specified. After deploying the resource and logging into the workspace, you can check its contents:

```powershell
Connect-AzAccount
New-AzResourceGroup -Name 'rg-abac-demo' -Location 'northeurope'

$deployment = New-AzResourceGroupDeployment -ResourceGroupName 'rg-abac-demo' -TemplateFile 'main.bicep'
$workspaceUrl = $deployment.Outputs.workspaceUrl.Value

databricks auth login --host $workspaceUrl --profile abac-demo
$env:DATABRICKS_CONFIG_PROFILE = 'abac-demo'
databricks catalogs list
```

You should see a catalog with the name of the workspace (replacing hyphens with underscores). If you receive `No metastore assigned for the current workspace` then you can end here. I had this issue in West Europe where the deployment works fine, but the workspace doesn't have Unity Catalog. My manually created metastore in West Europe does not [attach new workspaces by itself][24]. It would require an account admin to attach the metastore, but that won't create the catalog. For demonstration purposes, it is simpler to choose a region where Databricks creates the metastore.

Once you have the catalog, you can create a small SQL warehouse to execute your queries against. This will automatically terminate after ten minutes if not in use:

```powershell
$catalog = 'dbw_abac_demo'

$warehouse = databricks warehouses create --name abac-demo --cluster-size 2X-Small --max-num-clusters 1 --auto-stop-mins 10 --warehouse-type PRO --enable-serverless-compute --output json | ConvertFrom-Json
$sql = @{ Catalog = $catalog; WarehouseId = $warehouse.id }
```

There are four groups mentioned in the policies which need to be created. In a real scenario these would be provided by Microsoft Entra ID. For this example they are initially empty and you don't want to interact with them yet:

```powershell
databricks auth login --host https://accounts.azuredatabricks.net --account-id --profile abac-account

foreach ($group in 'data-stewards', 'pii-readers', 'finance-readers', 'analysts') {
databricks account groups create --display-name $group --profile abac-account
}
```

Only real analysts will be able to log in once their group is also [assigned to the workspace][11].

### The tags

Bicep stops at the workspace since governed tags and policies are not Azure resources. Neither do the Declarative Automation Bundles of Databricks support these resources in version 1.22.1 of the cli. Terraform supports them, though, so if you are using Terraform, you can use [`databricks_tag_policy`][35] and [`databricks_policy_info`][36].

> [!note]
> This might be coming soon to the bundles. There is a [draft pull request][25] for the Databricks CLI which introduces a `policies` resource. However, as of December 13, 2026, it only supports service policies for the AI Gateway and not the row filters and column masks described in this article. Governed tags are not supported.

If you don't use Terraform, then the Databricks CLI will suffice. Since it uses JSON, which can be inspected in a pull request, you can CREATE a separate file for each tag and policy. The first tag `tags/classification.JSON` defines whether an object has been reviewed:

```JSON
{
"tag_key": "classification",
"description": "whether a data steward has looked at this object",
"values": [{ "name": "unverified" }, { "name": "verified" }]
}
```

The tag `tags/pii.JSON` defines the type of personal data in a column:

```JSON
{
"tag_key": "pii",
"description": "the kind of personal data in this column",
"values": [{ "name": "email" }, { "name": "phone" }]
}
```

The tag `tags/sensitivity.JSON` defines what is sensitive for the business:

```JSON
{
"tag_key": "sensitivity",
"description": "how sensitive this column is for the business",
"values": [{ "name": "internal" }, { "name": "confidential" }]
}
```

These three tags should be sufficient. Every additional tag means another question for the data steward to answer for each column. Also [tags are stored as plain text][37] so avoid putting sensitive information in the tag names or values.

### The functions

The tags define what a column is. How the values in the column are treated is defined by three functions in `sql/functions.sql`:

```sql
CREATE SCHEMA IF NOT EXISTS governance COMMENT 'Functions for the ABAC policies. Owned by the platform team.';

CREATE OR REPLACE FUNCTION governance.hide_every_row()
RETURNS BOOLEAN
RETURN FALSE;

CREATE OR REPLACE FUNCTION governance.mask_email(email STRING)
RETURNS STRING
DETERMINISTIC
RETURN IF(email LIKE '%@%', CONCAT(LEFT(email, 1), '***@', SUBSTRING_INDEX(email, '@', -1)), '***');

CREATE OR REPLACE FUNCTION governance.hide_amount(amount DOUBLE)
RETURNS DOUBLE
DETERMINISTIC
RETURN CAST(NULL AS DOUBLE);
```

[The three functions of the policies](abac-platform/sql/functions.sql)

These functions are placed in a SCHEMA `governance` which is only editable by the platform team. Two things worth noting:

- The function `mask_email` is idempotent. That is, applying the mask twice to `a***@idontlikeai.dev` results in the same mask `a***@idontlikeai.dev`. This will be important [further on](#two-layers-two-masks).
- The function `hide_amount` returns `NULL` instead of `0` to avoid silently reducing all averages.

### The policies

Now using the tags and functions we have the policies to link them together. First policy is for quarantine stored in `policies/quarantine_unverified.json`:

```json
{
  "name": "quarantine_unverified",
  "comment": "Only data stewards read what has not been classified yet",
  "policy_type": "POLICY_TYPE_ROW_FILTER",
  "for_securable_type": "TABLE",
  "to_principals": ["account users"],
  "except_principals": ["data-stewards"],
  "when_condition": "has_tag_value('classification', 'unverified')",
  "row_filter": {
    "function_name": "{catalog}.governance.hide_every_row"
  }
}
```

[The policy that quarantines what is not classified](abac-platform/policies/quarantine_unverified.json)

Note that `for_securable_type` is set to `TABLE` which also covers views. Also note that `{catalog}` is not a Databricks thing. It will be replaced by the function below to allow the same policies to be used on different catalogs (production and development).

Then there are two mask policies. One for masking all columns tagged with pii=email (`policies/mask_email.json`):

```json
{
  "name": "mask_email",
  "comment": "Show the first letter and the domain of an email address",
  "policy_type": "POLICY_TYPE_COLUMN_MASK",
  "for_securable_type": "TABLE",
  "to_principals": ["account users"],
  "except_principals": ["pii-readers"],
  "match_columns": [
    { "condition": "has_tag_value('pii', 'email')", "alias": "email" }
  ],
  "column_mask": {
    "function_name": "{catalog}.governance.mask_email",
    "on_column": "email"
  }
}
```

[The policy that masks an email address](abac-platform/policies/mask_email.json)

And one for masking all confidential amounts (`policies/hide_confidential_amount.json`):

```json
{
  "name": "hide_confidential_amount",
  "comment": "Replace a confidential amount with NULL",
  "policy_type": "POLICY_TYPE_COLUMN_MASK",
  "for_securable_type": "TABLE",
  "to_principals": ["account users"],
  "except_principals": ["finance-readers"],
  "match_columns": [
    { "condition": "has_tag_value('sensitivity', 'confidential')", "alias": "amount" }
  ],
  "column_mask": {
    "function_name": "{catalog}.governance.hide_amount",
    "on_column": "amount"
  }
}
```

[The policy that hides a confidential amount](abac-platform/policies/hide_confidential_amount.json)

### Sending it to Databricks

Until now we just have some files for the tags, functions and policies. There is a little PowerShell module (`AbacPlatform.psm1`) which will upload these files into Databricks creating/updating the needed items:

```powershell
function Invoke-Databricks {
    # The CLI, with its answer as objects. A native command does not throw by itself.
    $answer = databricks @args --output json
    if ($LASTEXITCODE -ne 0) { throw "databricks $($args[0..1] -join ' ') ended with $LASTEXITCODE" }
    if ($answer) { $answer | Out-String | ConvertFrom-Json }
}

function Invoke-DatabricksSql {
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Catalog,
        [Parameter(Mandatory)] [string] $WarehouseId
    )
    # The API takes one statement at a time, so a file is cut at every semicolon that ends a line.
    $statements = (Get-Content -Path $Path -Raw) -split ';[ \t]*(?:\r?\n|$)' | Where-Object { $_.Trim() }
    foreach ($statement in $statements) {
        $body = @{ warehouse_id = $WarehouseId; catalog = $Catalog; statement = $statement.Trim(); wait_timeout = '50s' }
        $run = Invoke-Databricks api post /api/2.0/sql/statements --json ($body | ConvertTo-Json -Compress)
        while ($run.status.state -in 'PENDING', 'RUNNING') {
            Start-Sleep -Seconds 2
            $run = Invoke-Databricks api get "/api/2.0/sql/statements/$($run.statement_id)"
        }
        if ($run.status.state -ne 'SUCCEEDED') { throw "$($run.status.error.message)`n$statement" }

        $columns = $run.manifest.schema.columns.name
        foreach ($row in $run.result.data_array) {
            $record = [ordered]@{}
            for ($i = 0; $i -lt $columns.Count; $i++) { $record[@($columns)[$i]] = $row[$i] }
            [pscustomobject] $record
        }
    }
}

function Sync-GovernedTag {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)] [string] $Path)

    $live = @(Invoke-Databricks tag-policies list-tag-policies)
    foreach ($file in Get-ChildItem -Path $Path -Filter *.json) {
        $tag = Get-Content -Path $file -Raw | ConvertFrom-Json
        $json = $tag | ConvertTo-Json -Depth 5 -Compress
        if ($tag.tag_key -in $live.tag_key) {
            if ($PSCmdlet.ShouldProcess($tag.tag_key, 'Update governed tag')) {
                $null = Invoke-Databricks tag-policies update-tag-policy $tag.tag_key 'description,values' --json $json
            }
        }
        elseif ($PSCmdlet.ShouldProcess($tag.tag_key, 'Create governed tag')) {
            $null = Invoke-Databricks tag-policies create-tag-policy --json $json
        }
    }
}

function Sync-AbacPolicy {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Catalog
    )
    $live = @(Invoke-Databricks policies list-policies CATALOG $Catalog)
    $wanted = foreach ($file in Get-ChildItem -Path $Path -Filter *.json) {
        $json = (Get-Content -Path $file -Raw).Replace('{catalog}', $Catalog)
        $policy = $json | ConvertFrom-Json
        $policy | Add-Member -NotePropertyMembers @{ on_securable_type = 'CATALOG'; on_securable_fullname = $Catalog }
        $json = $policy | ConvertTo-Json -Depth 5 -Compress

        if ($policy.name -in $live.name) {
            if ($PSCmdlet.ShouldProcess($policy.name, "Update policy on $Catalog")) {
                $null = Invoke-Databricks policies update-policy CATALOG $Catalog $policy.name --json $json
            }
        }
        elseif ($PSCmdlet.ShouldProcess($policy.name, "Create policy on $Catalog")) {
            $null = Invoke-Databricks policies create-policy --json $json
        }
        $policy.name
    }
    foreach ($name in $live.name | Where-Object { $_ -and $_ -notin $wanted }) {
        Write-Warning "The policy $name is on $Catalog and not in the repository."
    }
}

Export-ModuleMember -Function Invoke-DatabricksSql, Sync-GovernedTag, Sync-AbacPolicy
```

[The PowerShell module that sends the files to Databricks](abac-platform/AbacPlatform.psm1)

`Invoke-DatabricksSql` uses the [Statement Execution API][12] to execute a SQL file against the warehouse. The rest of the functions uploads the respective json files and supports `-WhatIf`. They should be called in this order (tags -> functions -> policies):

```powershell
Import-Module ./AbacPlatform.psm1

Sync-GovernedTag -Path ./tags
Invoke-DatabricksSql -Path ./sql/functions.sql @sql
Sync-AbacPolicy -Path ./policies -Catalog $catalog
```

This finishes setting up the platform and here's how it looks like. The tags are located in **Catalog** > **Govern** > **Governed Tags**. Go into all three and give `ASSIGN` permission to `data-stewards` via the **Permissions** tab.

![Figure 4: The governed tags of the account][26]

The policies are on the **Policies** tab of the catalog:

![Figure 5: Three policies on the catalog][27]

## A product team moves in arrives

The schema is closed by the platform team. Here is the one tag in `sql/schema.sql`:

```sql
CREATE SCHEMA IF NOT EXISTS sales;

ALTER SCHEMA sales SET TAGS ('classification' = 'unverified');

GRANT USE SCHEMA ON SCHEMA sales TO `analysts`;
```

Tables and views [get a tag from the schema][38] so they will be `unverified` by default. Columns don't get a tag, so they need to be reviewed.

Next, the product team creates the objects. Here is the `sql/product.sql` file (the view from the beginning of this article but without the security):

```sql
CREATE TABLE IF NOT EXISTS sales.customers AS
SELECT * FROM VALUES
  (1, 'Anna', 'anna@idontlikeai.dev'),
  (2, 'Bram', 'bram@idontlikeai.dev'),
  (3, 'Carla', 'carla@idontlikeai.dev')
AS t(customer_id, name, email);

CREATE TABLE IF NOT EXISTS sales.orders AS
SELECT order_id, customer_id, CAST(amount AS DECIMAL(10, 2)) AS amount FROM VALUES
  (101, 1, 120.00),
  (102, 1, 80.50),
  (103, 2, 15.00),
  (104, 3, 990.00)
AS t(order_id, customer_id, amount);

CREATE OR REPLACE VIEW sales.customer_value AS
SELECT c.customer_id, c.name, c.email, SUM(o.amount) AS lifetime_value
FROM sales.customers AS c
JOIN sales.orders AS o ON o.customer_id = c.customer_id
GROUP BY c.customer_id, c.name, c.email;

GRANT SELECT ON VIEW sales.customer_value TO `analysts`;
```

[The tables and the view of the product team](abac-platform/sql/product.sql)

For the demonstration you act as both teams:

```powershell
Invoke-DatabricksSql -Path ./sql/schema.sql @sql
Invoke-DatabricksSql -Path ./sql/product.sql @sql
```

And then go to the SQL editor and execute:

```sql
SELECT * FROM dbw_abac_demo.sales.customer_value;
```

![Figure 6: Your own view and no results][28]

Even though you created the view and you are an admin it is still empty. It doesn’t matter if you are admin or owner. Only the `except_principals` of a policy matters.

## The data steward opens the door

A data steward reviews the tables and the view and adds information about the contents of the columns and opens them. `sql/classify.sql`:

```sql
ALTER TABLE sales.customers ALTER COLUMN email SET TAGS ('pii' = 'email');

ALTER VIEW sales.customer_value ALTER COLUMN email SET TAGS ('pii' = 'email');

ALTER VIEW sales.customer_value ALTER COLUMN lifetime_value SET TAGS ('sensitivity' = 'confidential');

ALTER TABLE sales.customers SET TAGS ('classification' = 'verified');

ALTER TABLE sales.orders SET TAGS ('classification' = 'verified');

ALTER VIEW sales.customer_value SET TAGS ('classification' = 'verified');
```

[The tags of the data steward](abac-platform/sql/classify.sql)

Note the third statement which is new. The column `lifetime_value` is only present in the view and now it gets a tag that can be matched by the policy on the catalog.

The columns are specified first and the `verified` tag last so the view remains closed while someone is working on it. A tag [may take some time][17] to become effective. For actual data the last three statements should be executed separately after reviewing the masks as a data steward.

```powershell
Invoke-DatabricksSql -Path ./sql/classify.sql @sql
```

In Catalog Explorer you can see the tags on the columns of the view:

![Figure 7: Tags on the columns of a view][29]

Execute the same query again. Now there are results with a masked address and without an amount:

![Figure 8: What an analyst sees][30]

Add yourself to `finance-readers` in the account console and wait a few minutes and execute again:

![Figure 9: What finance sees][31]

Nothing changed in the view and no request was made to the product team for another version of the view.

This is not instantaneous. In my case it took a minute and a half until the amounts were visible.

## Two layers, two masks

In the case of just tables, you have one mask per column. But using views, you can have multiple ones. For example, in the demo, `email` is tagged on the table and view, which means it will get masked at both places.

![Figure 10: A query passes every layer][23]

**The mask needs to mask itself**. A masked value goes through the mask again at the next layer, so `mask_email` gives `a***@idontlikeai.dev` for that value too. A mask that returns a hash would give the hash of a hash after the view, and that no longer works in joins.

**Every layer needs to be checked**. When I changed the status of `orders`, the other table under the view, back to `unverified` and kept the view on `verified`, it showed empty results.

**Maximum five**. According to the docs, [a query can be layered up to 5 policies][17]. It seems like this refers to the depth of the query. A table with a policy plus four views above it with their own policies can be queried. The fifth view breaks things. A column masked only via a view is already masked by the table, so the intermediate view does not need tags.

**One mask per column**. If we put both `pii = email` and `sensitivity = confidential` on the same column, then two masks will apply, and the query will fail for anyone matching both. Use a single tag per column.

**Tags are not propagated automatically**. A tag on the column of a table won’t propagate to the column of a view. There is a feature called [tag propagation][18], but it is in Beta and happens after creation of the view. Quarantine time includes this period. Don’t enable tag propagation for `classification`; otherwise, if tables become unmasked, then the view also becomes unmasked.

**Even a verified view can change**. `CREATE OR REPLACE VIEW` [retains tags from existing view][39] since December 2, 2026. And that happened in my workspace too. Thus, even a verified view remains verified, and new columns added to such a view remain accessible till they are tagged. Compliance security profile-enabled workspaces [will see this behavior starting January 5, 2027][40]. Till then, replacing a view may remove tags from it, making it revert to the `unverified` state.

## What went wrong along the way

The first five errors were encountered during development of this. The last three are not caused by me but can be found in the documentation for [removed tags and functions][05] and [materialized views][17]:

| What you see                                         | Why                                                                              | What helps                                                         |
|------------------------------------------------------|----------------------------------------------------------------------------------|--------------------------------------------------------------------|
| `No metastore assigned for the current workspace`    | The metastore of the region does not attach new workspaces                       | Assign it as account admin, or take another region                 |
| The deployment says that the workspace was not found | I deleted it and redeployed it to another region with the same name              | Redeploy later or use different name                               |
| `EXCEEDED_MAX_SECURE_VIEW_CHAIN_DEPTH`               | There are too many views stacked with policies                                   | Drop tags from one of the views in the chain or go direct to table |
| `MULTIPLE_MASKS`                                     | There are two masks which apply to the same column for the same user             | Only one mask per column                                           |
| `CANNOT_DROP_TAGGED_COLUMN`                          | When using `CREATE OR REPLACE VIEW`, there is a tagged column missing            | Use `UNSET TAG ON COLUMN` before                                   |
| `UC_ABAC_UNKNOWN_TAG_POLICY`                         | Some query in the catalog failed because a tag used in a policy has been removed | Restore the tag or modify the policy                               |
| `UC_DEPENDENCY_DOES_NOT_EXIST`                       | Same as above but for a function                                                 | Restore the function                                               |
| Materialized view has masked data                    | The user who refreshed the view is covered by the mask                           | Add that user to `except_principals` and refresh                   |

If you have an empty view and don't know why, check the `classification` tag on the view and all tables underneath.

## Keeping it that way

It's time to stop manually updating something on a Friday afternoon. Here is an `azure-pipelines.yml` file for Azure DevOps doing exactly the same thing:

```yaml
trigger:
  branches:
    include: [main]

pool:
  vmImage: ubuntu-latest

variables:
  catalog: dbw_abac_demo
  warehouseId: <warehouse-id>

steps:
  - bash: curl -fsSL https://raw.githubusercontent.com/databricks/setup-cli/main/install.sh | sudo sh
    displayName: Install the Databricks CLI

  - pwsh: |
      Import-Module ./AbacPlatform.psm1
      $sql = @{ Catalog = '$(catalog)'; WarehouseId = '$(warehouseId)' }
      $review = '$(Build.Reason)' -eq 'PullRequest'

      Sync-GovernedTag -Path ./tags -WhatIf:$review
      if (-not $review) { Invoke-DatabricksSql -Path ./sql/functions.sql @sql }
      Sync-AbacPolicy -Path ./policies -Catalog '$(catalog)' -WhatIf:$review

      $untagged = @(Invoke-DatabricksSql -Path ./sql/untagged.sql @sql)
      if ($untagged) {
          $untagged | Format-Table | Out-String | Write-Host
          throw "$($untagged.Count) column(s) look personal and have no tag."
      }
    displayName: Sync the guardrails
    env:
      DATABRICKS_HOST: https://<your-workspace>.azuredatabricks.net
      DATABRICKS_AUTH_TYPE: azure-devops-oidc
      DATABRICKS_CLIENT_ID: <application-id-of-the-service-principal>
      SYSTEM_ACCESSTOKEN: $(System.AccessToken)
```

[The pipeline for Azure DevOps](abac-platform/azure-pipelines.yml)

Nothing fancy here. Using [workload identity federation][14] the script authenticates as a service principal with the access token provided by Azure DevOps. The service principal has the rights of the platform team as listed in the table above and also `CAN USE` right on the warehouse.

In case of a pull request it will just preview the changes (which requires a [build validation policy][15] in Azure Repos on the branch) and after the merge it will apply all policies as defined in the file. It will also alert on a policy that is missing from the repo but won’t remove it. Thus making who is excluded from masking now a matter of a pull request and the approver’s name.

Finally there is a query that searches for columns that seem to be personal and don’t have a tag. This is done by the following query in `sql/untagged.sql`:

```sql
SELECT c.table_schema, c.table_name, c.column_name
FROM information_schema.columns AS c
LEFT JOIN information_schema.column_tags AS t
  ON  t.schema_name = c.table_schema
  AND t.table_name  = c.table_name
  AND t.column_name = c.column_name
  AND t.tag_name IN ('pii', 'sensitivity')
WHERE c.table_schema NOT IN ('information_schema', 'governance')
  AND c.column_name RLIKE '(?i)(email|phone|iban|salary|birth)'
  AND t.tag_name IS NULL;
```

[The query for personal columns without a tag](abac-platform/sql/untagged.sql)

This is just a hint since the name doesn't say much about the data. A proper solution would be to use [Data Classification][16] which can actually tag based on the data. This would be more suitable when you have a lot of tables.

> [!IMPORTANT]
> The pipeline can modify visibility and the yaml of a pull request is executed before merging. Use pull requests with a pipeline and a service principal that is only read accessible to secure the write accessible one.

## When a policy is the wrong tool

Databricks [compares the three ways][06] to hide a column. Here is what it means from a platform perspective:

|                       | Dynamic view            | Table-level mask or filter   | ABAC policy                 |
|-----------------------|-------------------------|------------------------------|-----------------------------|
| Where the rule lives  | In the SQL of each view | On each table                | On the catalog or schema    |
| A new table or view   | Write the rule again    | Set the mask again           | Covered when it has the tag |
| How to find all rules | Read every view         | Query the information schema | List the policies           |

So if your requirement is “no one outside this group should be able to see an email address,” then you would use the last option. If you only need to apply a rule to a single view (e.g. based on a join) then you could use the first option.

Masking or filtering rows is not enough either. Below are some of the [requirements and limitations][17] of Databricks:

- Masking/filtering doesn't grant access. The user will still need to run `SELECT`
- Tables with masking/policy cannot be accessed by compute lower than Databricks Runtime 16.4 (unless the user is exempted from the policy)
- Policies cannot be applied to metric views. AI Search indexes don't respect policies on tables they are built from.
- Maximum of 20 principals per policy (so use groups). There can be up to 100 policies per catalog.

## Cleanup

There was no mention of any additional costs for using ABAC in [its documentation][03]. However, there is definitely a cost for running the demo. The warehouse during usage and even when idle, and the NAT gateway that Databricks creates in the [managed resource group][19] because of disablePublicIp.

First, clean up the policies (without the tag, they will block all queries):

```powershell
foreach ($policy in 'quarantine_unverified', 'mask_email', 'hide_confidential_amount') {
    databricks policies delete-policy CATALOG $catalog $policy
}

# Only when the demo created these tags. They belong to the whole account.
foreach ($tag in 'classification', 'pii', 'sensitivity') {
    databricks tag-policies delete-tag-policy $tag
}

# The catalog might remain after deleting just the workspace
databricks catalogs delete $catalog --force

Remove-AzResourceGroup -Name 'rg-abac-demo' -ForceDeletionType 'Microsoft.Databricks/workspaces'
```

Note that you need to specify `-ForceDeletionType` otherwise the [managed resource group remains][42] and you will continue to pay for the storage account.

Finally remove the four groups which are added to the account. This has to be done through the account console.

## Starting with the views you already have

The idea behind a demo is that it starts from scratch, but your system doesn’t. Don't apply the quarantine against an existing schema; otherwise, all the reports become useless after a couple of minutes. This is the sequence where reports can continue to work:

1. **Identify views which contain a rule** – the following statement returns such views within a single catalog. Note that it [only sees the text of views that you own][41]. Ask other groups to execute this command also.
2. **Migrate one rule** – e.g. email address. Add column tags and masking rules and remove the `CASE` statements from the views.
3. **Apply quarantine for future schemas**. The next request for a new schema should be blocked.

```sql
SELECT table_schema, table_name
FROM information_schema.views
WHERE view_definition ILIKE '%is_account_group_member%'
   OR view_definition ILIKE '%is_member%'
   OR view_definition ILIKE '%current_user%';
```

Prior to step three, decide on the stewardship and available resources. Rules themselves are simple things. An unmaintained quarantine is nothing but a backlog that will be bypassed eventually.

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/azure/databricks/release-notes/product/2026/december#abac-on-views-is-generally-available
[02]: https://learn.microsoft.com/azure/databricks/release-notes/product/2026/april
[03]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/
[04]: https://learn.microsoft.com/azure/databricks/admin/workspace-settings/manage-previews
[05]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/policy-evaluation
[06]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/abac-vs-rls-cm
[07]: https://learn.microsoft.com/azure/databricks/admin/governed-tags/manage-permissions
[08]: https://learn.microsoft.com/azure/databricks/resources/feature-region-support#serverless-availability
[09]: https://learn.microsoft.com/azure/databricks/admin/governed-tags/manage-governed-tags#govern-existing-tags
[10]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/databricks/workspace
[11]: https://learn.microsoft.com/azure/databricks/admin/users-groups/groups
[12]: https://learn.microsoft.com/azure/databricks/dev-tools/sql-execution-tutorial
[13]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/secure-by-default
[14]: https://learn.microsoft.com/azure/databricks/dev-tools/auth/provider-azure-devops
[15]: https://learn.microsoft.com/azure/devops/repos/git/branch-policies#build-validation
[16]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/data-classification
[17]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/requirements
[18]: https://learn.microsoft.com/azure/databricks/admin/governed-tags/tag-propagation
[19]: https://learn.microsoft.com/azure/databricks/security/network/classic/secure-cluster-connectivity
[20]: images/abac-on-views.png
[21]: images/who-does-what.png
[22]: images/quarantine.png
[23]: images/policy-layers.png
[24]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/manage-metastore
[25]: https://github.com/databricks/cli/pull/8635
[26]: images/screenshot-1-governed-tags.png
[27]: images/screenshot-2-policies.png
[28]: images/screenshot-3-no-rows.png
[29]: images/screenshot-4-tags-on-view.png
[30]: images/screenshot-5-analyst.png
[31]: images/screenshot-6-finance.png
[32]: https://learn.microsoft.com/azure/databricks/sql/language-manual/information-schema/abac_policy_definitions
[33]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/policies#audit-logging
[34]: https://learn.microsoft.com/azure/databricks/sql/language-manual/sql-ref-syntax-ddl-alter-view
[35]: https://github.com/databricks/terraform-provider-databricks/blob/main/docs/resources/tag_policy.md
[36]: https://github.com/databricks/terraform-provider-databricks/blob/main/docs/resources/policy_info.md
[37]: https://learn.microsoft.com/azure/databricks/database-objects/tags
[38]: https://learn.microsoft.com/azure/databricks/data-governance/unity-catalog/abac/core-concepts#governed-tags
[39]: https://learn.microsoft.com/azure/databricks/sql/release-notes/2026#december-2026
[40]: https://learn.microsoft.com/azure/databricks/release-notes/whats-coming
[41]: https://learn.microsoft.com/azure/databricks/sql/language-manual/information-schema/views
[42]: https://learn.microsoft.com/azure/databricks/admin/workspace/delete-workspace#force-delete-the-workspace-catalog
