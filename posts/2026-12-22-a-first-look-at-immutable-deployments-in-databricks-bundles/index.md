---
title: "A first look at immutable deployments in Databricks bundles"
status: published        # published puts the post on the site
tags: ["Databricks", "Azure"]
custom_excerpt: "See how immutable deployments keep a running Databricks job on the code it started with."
# feature_image: images/cover.png
# featured: true
feature_image: images/cover.jpg
---

Some time ago I blogged about [the direct deployment engine][01] which was introduced to remove the dependency on Terraform from `databricks bundle deploy`. The motivation was simple - I did not have access to the Terraform registry from my build machines.

Now this engine enables another feature. On December 16, 2026, [immutable deployments][02] were released in Public Preview. This is just a single line in `databricks.yml` which allows you to deploy your job code to an immutable folder which will not be touched by the next deployment.

I have experienced the opposite. A job failed during the night, and someone edited the notebook directly in the `.bundle` folder, and the job started passing. The change was not committed to the repo, and the next deployment reverted the change, and we had some trouble figuring out why a job that was fixed was failing again.

Nothing special happened during the night, but since the folder was accessible, it was used. In my regulated environment, this is also a problem since the code that was executed was not the code that was reviewed.

I was curious if it is still possible to modify the deployed code and what would happen if a deployment occurs during a job execution. So I created a workspace and tested both scenarios.

> [!NOTE]
> All the tests described below were done using Databricks CLI 1.32.0 on a newly created Azure Databricks workspace in North Europe. Long IDs in the output have been truncated and my username replaced with `<you>`.

## What changes

Bundles have always deployed their content to a specific folder `.bundle///files` and referenced this folder from the job definition. This folder gets overwritten on each deployment and anyone who has access to modify this folder can also modify it in between deployments.

This is controlled by the `workspace.sync_mode` option which has three possible values:

| Value       | What a deployment does                                                             |
| ----------- | ---------------------------------------------------------------------------------- |
| `overwrite` | Uploads the files to that one folder and replaces the previous ones. The default   |
| `in-place`  | Uploads nothing. Only for a bundle that is deployed from inside the workspace      |
| `immutable` | Uploads the files and artifacts as one snapshot, in a new folder that is read only |

![Figure 1: Where a job finds its code][03]

## What you need

Before trying this out, make sure your workspace meets these prerequisites:

- Databricks CLI 1.23.0 or newer (introduced `workspace.sync_mode`).
- Direct deployment engine. It's been [the only engine][07] since CLI 1.20.0. Bundles containing Terraform state will be migrated automatically on their next deploy.
- [Workspace files][08]. Enabled by default.
- Workspace running on serverless compute. Requires Azure PowerShell and Bicep CLI for provisioning.

The workspace can be created using the Azure Verified Module for Databricks. Create the following file named `main.bicep`:

```bicep
@description('The region of the workspace. It has to support serverless compute.')
param location string = resourceGroup().location

@description('The name of the workspace.')
param workspaceName string = 'dbw-immutable-demo'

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
      purpose: 'immutable-demo'
    }
  }
}

@description('The address of the workspace, for DATABRICKS_HOST.')
output workspaceUrl string = 'https://${workspace.outputs.workspaceUrl}'
```

[The Bicep file for the workspace](files/main.bicep)

And then provision it and log in to the returned workspace:

```powershell
Connect-AzAccount
New-AzResourceGroup -Name 'rg-immutable-demo' -Location 'northeurope'

$deployment = New-AzResourceGroupDeployment -ResourceGroupName 'rg-immutable-demo' -TemplateFile 'main.bicep'
$workspaceUrl = $deployment.Outputs.workspaceUrl.Value

databricks auth login --host $workspaceUrl --profile immutable-demo
$env:DATABRICKS_CONFIG_PROFILE = 'immutable-demo'
```

## Minimalistic bundle

I made the bundle as minimal as possible. Just one job, one notebook and one python script imported by the notebook. Here is the content of the `databricks.yml`:

```yaml
bundle:
  name: nightly-report

workspace:
  sync_mode: immutable

resources:
  jobs:
    nightly_report:
      name: nightly-report
      tasks:
        - task_key: report
          notebook_task:
            notebook_path: ./src/report.py

targets:
  prod:
    mode: production
    default: true
    workspace:
      root_path: /Workspace/Users/${workspace.current_user.userName}/.bundle/${bundle.name}/${bundle.target}
```

[The bundle](files/databricks.yml)

The notebook `src/report.py` delays importing the helper module by four minutes. Why? To answer the second question:

```python
# Databricks notebook source
import time

print("The run started with version 1 of the notebook")
time.sleep(240)

# COMMAND ----------

from message import VERSION  # imported four minutes into the run

dbutils.notebook.exit(f"notebook version 1, helper version {VERSION}")
```

[The notebook of the job](files/src/report.py)

The helper `src/message.py` is one line:

```python
VERSION = 1
```

Now deploy it:

```powershell
databricks bundle deploy
```

```text
Bundle "nightly-report" path: /Workspace/Users/<you>/.bundle/nightly-report/prod
Created internal_immutable_snapshots.immutable
Created jobs.nightly_report
Files: 0 uploaded, 0 deleted
Resources: 2 created, 0 changed, 0 deleted, 0 unchanged
```

There are two new things. First there is now a resource for snapshots. Second nothing was uploaded. [The code of the CLI][15] uploads the bundle as a zip file into the snapshot api.

To see which folder contains the files you can run:

```powershell
$jobId = (databricks bundle summary --output json | ConvertFrom-Json).resources.jobs.nightly_report.id
(databricks jobs get $jobId --output json | ConvertFrom-Json).settings.tasks[0].notebook_task.notebook_path
```

```text
/Workspace/Users/7402363e…/.snapshots/91b4413e…/adba72b0…-01a29e19…/snapshot/files/src/report
```

This is obviously not my folder. Let's have a closer look on what we see here:

| Part                  | What it is                                                                     |
| --------------------- | ------------------------------------------------------------------------------ |
| `7402363e…`           | An ID that is not mine. The documentation calls it `<asp-id>`                  |
| `.snapshots`          | The hidden folder that holds every snapshot                                    |
| `91b4413e…`           | The bundle. [A hash of its state path][15], so one per bundle and target       |
| `adba72b0…-01a29e19…` | This deployment. A hash of the content, and an ID that makes the folder unique |

In contrast to my local directory `.bundle/nightly-report/prod`, which only contains the subdirectory `state`. No longer a `files` folder.

Also visible in the job definition itself. It has a lock and a line **Immutable Declarative Automation Bundle deployment** before the list of tasks. Also notice how the notebook path points to the snapshot folder. Here is a screenshot taken after running the command at the end of this post, hence showing the path used in the most recent deployment:

![Figure 2: The job with the mark of an immutable deployment][16]

## Try to change it

There is a need to update the helper in production quickly. So I tried to do that. I replaced a file, I added a file, and I removed a file:

```powershell
$files = '/Workspace/Users/7402363e…/.snapshots/91b4413e…/adba72b0…-01a29e19…/snapshot/files/src'

databricks workspace import "$files/message.py" --file hotfix.py --format AUTO --overwrite
databricks workspace import "$files/extra.py" --file hotfix.py --format AUTO
databricks workspace delete "$files/message.py"
```

```text
Error: Missing required permissions [Edit] on node with ID '4342602016661699'
Error: Missing required permissions [Manage] on node with ID '4342602016661697'
Error: <you> does not have Manage permissions on 4342602016661699. Please contact the owner or an administrator for access.
```

Three times no. And interestingly, [the documentation][02] mentions that workspace admins should be able to modify the files inside the snapshot folder. Since I created this workspace, I am an admin of it, but it didn’t work through the API.

Also not possible through the editor. The notebook of the snapshot in the workspace is treated like any other notebook, but the changes were not accepted. Here is the first snapshot, which still has the three-minute wait that I used initially (I increased it to four for the next test):

![Figure 3: The notebook in the first snapshot][17]

## Deploy during execution

This is what I wanted to try. I duplicated the bundle using `sync_mode: overwrite`, deployed both and executed both jobs. After almost two minutes of execution I updated the notebook and the helper to version 2 in both bundles and redeployed.

For the immutable bundle the result of the deployment was:

```text
Recreated internal_immutable_snapshots.immutable
Updated jobs.nightly_report
Files: 0 uploaded, 0 deleted
Resources: 1 created, 1 changed, 0 deleted, 0 unchanged
```

So there is a new snapshot and the job references it. Now waiting for the two running jobs to finish:

| Bundle      | What the run returned                  |
| ----------- | -------------------------------------- |
| `overwrite` | `notebook version 1, helper version 2` |
| `immutable` | `notebook version 1, helper version 1` |

![Figure 4: A deploy while the job runs][04]

First line is the issue. The job was started with the old notebook and after four minutes it imported the new helper without anyone reviewing or testing that. In my example it is a number. In reality it could be a function with a new parameter.

The second row is what I would expect. The run uses the snapshot it had and the next run will use the new one.

### Another task, retry and fix

A single notebook task is just a simple example. There can be several tasks in a job and they can fail. Therefore I created another bundle with two tasks. The second task failed on the first try with one retry. During execution of the first task I deployed version 2 and after the run I fixed the second task:

| What ran                     | When                       | What it returned                       |
| ---------------------------- | -------------------------- | -------------------------------------- |
| Task `first`                 | Busy during the deployment | `notebook version 1, helper version 1` |
| Task `second`, first attempt | Started after it           | Failed intentionally using version 1   |
| Task `second`, the retry     | A minute later             | `notebook version 1, helper version 1` |
| Task `second`, repaired      | After the run was done     | `notebook version 2, helper version 2` |

As you can see a run always uses the snapshot it started with. This is also true for a task which starts after the deployment and for a retry.

For a repair the state of the job at the time of the repair is used. As described in the help of `databricks jobs repair-run` tasks "use the current job and task settings". So this is the only case where I would have to care about a deployment.

I didn't test a wheel but according to [the tests of the CLI][12] the wheel is part of the snapshot (in `artifacts/.internal`) and the job environment refers to it.

## Break the glass

![Figure 5: Break the glass][18]

There are cases where immediate action is needed in production and snapshots provide an escape route for that. I couldn't find this in the documentation but it is present in [the tests of the CLI][12] as a method to mark a snapshot as modified and make it writable:

```powershell
$body = @{ snapshot_content_path = '/Workspace/Users/7402363e…/.snapshots/91b4413e…/d1dff8dd…-01a29e1c…/snapshot' } | ConvertTo-Json -Compress
databricks api post '/api/2.0/snapshots:breakGlass' --json $body
```

```json
{
  "status": {
    "snapshot_content_path": "/Workspace/Users/7402363e…/.snapshots/91b4413e…/d1dff8dd…-01a29e1c…/snapshot",
    "dirty": true,
    "permissions": [
      "SNAPSHOT_PERMISSION_CAN_BREAK_GLASS"
    ]
  }
}
```

With this command the same `workspace import` command worked and the helper in production reported `VERSION = 99`. From this point on the snapshot is marked as `dirty` and the bundle is aware of that:

```powershell
databricks bundle deploy
```

```text
Error: the last deployment was modified in the workspace. Changes might be overwritten by this deployment. To confirm it, use the --force flag
```

Also happens for `databricks bundle plan`. This is actually nicer than the solution. Now there will be an error on the next execution of the pipeline and someone needs to make a choice about the modification. That is done with `--force`:

```powershell
databricks bundle deploy --force
```

```text
Recreated internal_immutable_snapshots.immutable
Updated jobs.nightly_report
Files: 0 uploaded, 0 deleted
Resources: 1 created, 1 changed, 0 deleted, 0 unchanged
```

Job is now deployed to new snapshot with repository contents. The manual change is still in the previous folder.

> [!WARNING]
> The break glass call is not documented so it might change. The users who can use it are defined at deployment time. From [the source of the CLI][15] it is the user doing the deployment and anyone with `CAN_MANAGE` in the top level `permissions` of the bundle.

## Things to be aware of when using this feature

- **It is a preview.** Previously, this feature was called `experimental.immutable_folder`. [Since CLI 1.23.0][10], it is deprecated and will give a warning.
- **There is a limit.** The maximum size of a deployment is [10 MB and 1000 files][02]. The CLI will warn if the number of files exceeds this limit.
- **Snapshots are kept.** After the tests, my bundle folder contained four snapshots corresponding to each deployment that made changes. I also tested destroying a bundle. With `databricks bundle destroy`, the job and the `.bundle` folder were deleted, but the snapshot remained.
- **Snapshot includes permissions.** The deployer identity and all users in the top-level `permissions` can access the snapshot. As shown in the [tests of the CLI][12], changing the permissions results in a new snapshot even if no file has changed.
- **Reverting is easy.** I reverted my test bundle to `overwrite`. On the next deployment, the files were uploaded again to `.bundle`, and the job was pointing to it.
- **Code is not accessible**. If someone opens `.bundle///files` to check what is being deployed, they will not find anything. The job is the new way to access the code.

## Cleanup

```powershell
databricks bundle destroy

Remove-AzResourceGroup -Name 'rg-immutable-demo' -ForceDeletionType 'Microsoft.Databricks/workspaces'
```

If `-ForceDeletionType` is not used, the access connector and storage account of the workspace [will remain][14] in the former managed resource group.

## Conclusion

What I wanted was a read-only folder. What I got is a deployment with an identity. Each deployment is associated with a single snapshot from the first task to the last retry and manual changes require a call which will leave a trace.

I would not enable this for all production bundles right away since it is a preview and old snapshots will accumulate. But I would enable it for the next new bundle. It is just one line to enable and one line to revert.

Have you ever had a deployment change one of your jobs during execution? And have you found out about it on the same day?

---

## Sources

- [Immutable deployments in the configuration reference of bundles][02]
- [Release note of December 16, 2026: immutable deployments are in Public Preview][05]
- [The same section in the Databricks documentation for AWS][06]
- [Migrate to the direct deployment engine][07]
- [What are workspace files?][08]
- [Databricks CLI v1.23.0, the release that added `workspace.sync_mode`][09]
- [Pull request 7183 of the CLI: the setting `workspace.sync_mode`][10]
- [Pull request 6774 of the CLI: refuse to deploy onto a modified snapshot][11]
- [The acceptance tests of the CLI for immutable deployments][12]
- [The snapshot code of the CLI at v1.32.0][15]
- [Azure Verified Module for an Azure Databricks workspace][13]
- [Delete a workspace and force delete its catalog][14]

<!-- Link reference definitions -->
[01]: /no-more-terraform-workarounds-direct-dab-deployment-finally-lands-in-databricks-cli/
[02]: https://learn.microsoft.com/azure/databricks/dev-tools/bundles/reference#immutable-deployments
[03]: images/sync-modes.png
[04]: images/deploy-during-run.png
[05]: https://learn.microsoft.com/azure/databricks/release-notes/product/2026/december#immutable-deployments-for-declarative-automation-bundles-are-now-in-public-preview
[06]: https://docs.databricks.com/aws/en/dev-tools/bundles/reference#immutable-deployments
[07]: https://learn.microsoft.com/azure/databricks/dev-tools/bundles/direct
[08]: https://learn.microsoft.com/azure/databricks/files/workspace
[09]: https://github.com/databricks/cli/releases/tag/v1.23.0
[10]: https://github.com/databricks/cli/pull/7183
[11]: https://github.com/databricks/cli/pull/6774
[12]: https://github.com/databricks/cli/tree/v1.32.0/acceptance/bundle/deploy/immutable
[13]: https://github.com/Azure/bicep-registry-modules/tree/main/avm/res/databricks/workspace
[14]: https://learn.microsoft.com/azure/databricks/admin/workspace/delete-workspace#force-delete-the-workspace-catalog
[15]: https://github.com/databricks/cli/tree/v1.32.0/bundle/deploy/snapshot
[16]: images/screenshot-1-job-task.png
[17]: images/screenshot-2-read-only.png
[18]: images/break-the-glass.jpg
