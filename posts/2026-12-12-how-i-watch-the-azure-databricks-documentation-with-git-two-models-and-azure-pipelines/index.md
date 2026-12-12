---
title: "How I watch the Azure Databricks documentation with git, two models and Azure Pipelines"
status: draft
tags: ["Databricks", "Azure DevOps", "AI"]
custom_excerpt: "A newsletter for the Azure Databricks documentation every week."
feature_image: images/cover.jpg
---

The Azure Databricks documentation contains more than 6,000 pages and several of them are updated daily. Usually these updates are minor but sometimes they can affect the behavior of the platform next month. In this post I give a brief introduction to a project I'm working on which aims to differentiate between the two: the Databricks Watcher - a weekly newsletter containing a list of all the changes in the documentation with a brief description and a link to each change.

This is not available yet. I describe at the end of the post why and when it will be.

## The issue: documentation is evolving without you noticing

Databricks provides plenty of information on what's new. There are release notes for the platform, for the runtimes, for Databricks SQL and for most products. There is also a blog and there are previews directly in the workspace.

But there is still a missing piece and that is the documentation. Changes such as a limit going from 100 to 16 or removal of a statement saying that a feature will be supported for two years or a change in recommendation on a page are not announced. The documentation appears unchanged compared to last week until you see something behaving differently than before.

Release notes don't fill this gap for three main reasons:

- Release notes only contain what Databricks chose to announce. Often a change in a documented limit or default value can only be seen on the page itself.
- Release notes are distributed across multiple pages/feeds so you need to know where to look and you need to check them every week.
- Release notes inform you about existence of something. The important details for your configuration are typically found on the page describing the feature which continues to evolve after the announcement.

Reading through 6,000 pages every week to spot the ten changes that matter is not feasible. A script can do it though.

## Why did I create it ?

Two simple reasons.

First reason is [AzureWatcher](https://azurewatcher.com) which is a newsletter providing similar functionality for the Azure documentation: once a week you receive a table per area showing what has changed and a link to the page. I've been reading it for some time and I was always thinking I'd like to have something similar for Databricks.

The second one is work. There have been some surprises lately. Not big ones but we were surprised by them. And the news was available in the docs for days or weeks prior to us finding it. Databricks has plenty of ways to communicate and we subscribe to all of them. But it still happened. So the conclusion is that the issue is not availability of information but that the relevant information is lost among many irrelevant pieces.

The objective is therefore simple: consume all information, filter out the irrelevant and summarize the rest in a weekly email.

## Weekly summary

A weekly update is a single email and also published on this site. It contains a table for each topic: data engineering, SQL and AI/BI, AI and machine learning, governance, compute, admin and security and developer tools.

Each entry in the table represents a change:

- Product which the change refers to (e.g. Auto Loader, Unity Catalog)
- Type of change in a color box (green for new, yellow for changed behavior or changed limits, red for deprecation or removal of a page)
- Title and one to three sentences describing the change and possible actions required
- If the change is also mentioned in the release notes for that week (the ones which are not are the ones which are not available anywhere else)
- Link to the page where the change was found ("Read more")

At the bottom of the tables there are two small lists (no summaries) of the release notes and blog posts for the week and the new releases of the Databricks tools on GitHub (CLI, SDKs, Terraform provider).

In my first run 36 pages were changed. The watcher retained 27 changes and filtered out 9 as maintenance. In a typical week I would expect a much larger fraction of filtered out changes since most changes in documentation are typos, rephrasing and moving of text.

## How it works

All this is done using some simple PowerShell scripts within Azure pipelines. No database, no server. Models are used when building issues but nowhere else. History is stored in git.

First comes collection which is executed nightly:

![The pipeline collect.yml runs every night, reads Microsoft Learn, RSS feeds and GitHub releases and saves all changes to the branch "data" (images/architecture-collect.png)](images/architecture-collect.png)

There is no public repository for Azure Databricks documentation so the process needs to download the content. This is made easier by:

- Microsoft Learn providing a table of content for each documentation set containing links to all documents (for Azure Databricks about 6,300 pages).
- Ability to get the document as markdown from Microsoft Learn removing all navigation and scripts.

The script `collect.yml` in the pipeline runs every night and downloads all pages (four at a time) saving them as markdown files on a special branch named `data`. For each page it keeps track of the ETag making sure that unchanged pages need just a single query. Whole execution takes roughly twelve minutes.

In parallel it also gets information from RSS feeds and releases of eight github repositories. Finally everything is committed. Each day results in one commit. This is the magic part: **git as database**. Difference between two points in time is given by `git diff` between two commits.

Every week this data is transformed into an issue.

![The pipeline issue.yml runs every sunday morning doing two steps with manual intervention in between. First step creates a draft based on comparing the snapshots, two models do triage and summarization, ghost draft is created waiting for approval and finally published and tagged with the snapshots (images/architecture-issue.png)](images/architecture-issue.png)

Pipeline `issue.yml` executes every sunday morning with two phases separated by a manual step.

**First phase creating a draft:**

1. **Compare**. Get diff of latest version and previous version (last issue). Ignore pure whitespace differences.
2. **Triage**. Small model is used to process the diff of each modified page and decide if it is something a data/platform engineer should care about / be informed about. Also categorise the change into category/product/type. In most cases the process ends here.
3. **Summarize**. Large model is used to generate title and summary for each remaining change. Only the diff of the page is provided to the model. The instruction is to generate summary based on the diff and not based on the model’s knowledge.
4. **Draft**. Create a draft post in Ghost. Not published nor sent.

And then we wait.

I get an email from Azure DevOps and check the draft in Ghost. I can edit it there. Since the summary generated by the model may not be correct all issues need to be reviewed by a human before they are sent.

**The second stage: sending**

Once I have approved the draft it is published on the site and sent to the subscribers of the newsletter. The snapshot that was used to create the issue is tagged in git. On next Sunday the diff will be taken from that tag so that no change is duplicated or missed.

Two models is a trade-off decision. Triage is processing all changed pages so that is where the token consumption will be highest and a small model is sufficient to determine "this is a typo". The large model is only processing the remaining few dozen changes. For my test issue the total input tokens were about 76,000 and output tokens 9,000 which was less than a quarter.

Now the interesting part – the models and how the pipelines can access them.

![The pipeline infra.yml deploys a Bicep file and gives its own workload identity the role to call the models in Microsoft Foundry](images/architecture-infra.png)

The two models are deployed as part of a single Microsoft Foundry resource. There is another pipeline (`infra.yml`) that deploys the resource (from a bicep file) when the file is changed.

No keys at all. Key access to the Foundry resource is disabled. The pipeline authenticates to Azure using workload identity federation via a service connection hence no secrets need to be renewed or stored. And the pipeline that deploys the resource grants its own identity permission to invoke the models and the weekly pipeline is using that identity.

The only secret used in this configuration is the Admin API key of the Ghost site which is a secret variable of the pipeline.

All the functionality is implemented by a few common scripts below the three pipelines.

A pipeline doesn't really do much. Every action invokes a script which is also executed locally for testing purposes.

| Script | What it does | Called by |
| --------------------------- | ----------------------------------------------------------- | ------------- |
| `Invoke-Collect.ps1` | Fetches the pages, the feeds and the releases, and commits | `collect.yml` |
| `New-Issue.ps1` | Compares, calls the models, and writes the issue | `issue.yml` |
| `Publish-IssueDraft.ps1` | Creates the draft post in Ghost | `issue.yml` |
| `Send-Issue.ps1` | Publishes the draft, sends the email, and tags the snapshot | `issue.yml` |
| `Deploy-Infrastructure.ps1` | Deploys the Bicep file and assigns the role | `infra.yml` |

These scripts rely on a single small PowerShell module containing most of the logic. For the Ghost integration it relies on my [Ghost module](https://www.powershellgallery.com/packages/Ghost) described in [this previous post](/how-to-manage-a-ghost-site-with-powershell/).

All Databricks related stuff is put into one settings file and three prompts specifying what documentation set, what feeds, what repositories and what areas should be processed. There is even a watcher for another documentation set on Microsoft Learn which is just a duplicate of this directory.

## On the website

The actual deliverable is the newsletter but the website serves as an archive and displays the latest issue on a dedicated page. The content updates are displayed in a scrollable iframe automatically so users don't have to interact with anything. When moving your mouse cursor over the iframe scrolling will stop. There's also a pause button.

![The changes of an issue scrolling by themselves on the watch page, with a button per topic above them](images/watch-page.gif)

There's also a button per topic above the table. By selecting e.g. "Governance" only these topics' changes remain visible. This feature is obviously beyond scope of an email and therefore unique to the website.

Each issue also has an address and there is an RSS feed if you want that instead of email.

## What it is not

Some important information before signing up:

- **The summaries are generated by AI.** They are derived from the difference of a page. Each issue is reviewed by me before publication. There may be mistakes though. For a reason there is a link to the changed page for each change.
- **This is not intended to replace the release notes.** It mentions the release notes and indicates what changes they contain. But it does not replace them.
- **Only changes that are documented show up here.** If something is not documented then it won't appear in an issue.

## Then why is it not running yet?

Well because on the first day a watcher doesn’t have much to report.

An issue represents the difference between two moments in time. On the first evening of watching I have just one moment with 6,300 pages. From then onwards the differences accumulate nightly.

Thus currently the watcher is in a grace period of two weeks during which it watches every night and I create issues from its output. These issues are sent to a limited audience of test subscribers. During these two weeks I am working on:

- **Refining the triage process.** With each issue there is a list of the rejected changes together with reasons. This is the place where missing changes become visible and thus helps me to calibrate the model.
- **Improving the e-mail presentation** since an issue should look nice when displayed by mail clients, mobile devices and this website (three different renderers).
- **Monitoring costs and run times** in order to avoid unpleasant surprises later on.

Once the grace period expires and the issues are ready for signature by me then registration will open via the Newsletters page on this site.
