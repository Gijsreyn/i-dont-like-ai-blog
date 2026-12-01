---
title: "The Local Configuration Manager is coming home for Christmas"
status: draft            # published puts the post on the site
tags: ["Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "Microsoft DSC dropped the Local Configuration Manager, and the community project OpenDSC brought it back. This post shows what's familiar and what's new, then moves the pull server to Azure Container Apps."
feature_image: images/cover.jpg
---

Ho ho ho, This December is a bad time to run PowerShell DSC. The pull server's certificate will expire between Christmas and New Year (not really of course). The guy who set up that IIS server left two years ago. And you are on call.

The Local Configuration Manager (LCM) and the pull server were the core components for PowerShell DSC. Microsoft DSC doesn't have either of them.

OpenDSC, a community project, brings back the Local Configuration Manager (LCM) for Microsoft DSC. It was built on the new engine and runs on more than Windows. I will show you what's left of the old model and what's new in this post. Then we'll move the pull server to Azure Container Apps and register a Windows Server node. So there's no more server to patch!

But first, there are a couple of things you should know. OpenDSC is not a Microsoft product. And it's not v1.0 yet. I'm a contributor to OpenDSC. And the Azure lab in this post creates the server from a branch in my fork.

You'll learn:

- What the LCM did and why it was dropped from Microsoft DSC
- What Microsoft thinks should replace it
- How OpenDSC brings the LCM and the pull server back
- How to run the pull server on Azure Container Apps with Bicep. And register a node without opening an inbound port.

If you came for the lab only, jump to [Moving the pull server to Azure Container Apps](#moving-the-pull-server-to-azure-container-apps).

## The ghost of pull servers past

You ran one. So I won't take too long. Since 2013, Windows PowerShell 4.0, a Windows node had an [LCM][01]. It pulled configurations from a server or got them via push. It checked the node every 15 minutes by default. And asked the pull server for new ones every 30 minutes. It applied the configuration, reported on drift or corrected it, depending on the mode: `ApplyOnly`, `ApplyAndMonitor` or `ApplyAndAutoCorrect`. It downloaded the modules required for the configuration. It reported back. It rebooted the node if a resource needed that.

![Figure 1: Local Configuration Manager represent][23]

You set all this up via a meta-configuration. Many of you have probably typed this block more than once:

```powershell
[DSCLocalConfigurationManager()]
configuration PullClient
{
    Node localhost
    {
        Settings
        {
            RefreshMode                    = 'Pull'
            ConfigurationMode              = 'ApplyAndAutoCorrect'
            ConfigurationModeFrequencyMins = 15
            RebootNodeIfNeeded             = $true
        }

        ConfigurationRepositoryWeb PullServer
        {
            ServerURL          = 'https://pull.example.com:8080/PSDSCPullServer.svc'
            RegistrationKey    = '<registration key>'
            ConfigurationNames = @('WebServer')
        }

        ReportServerWeb ReportServer
        {
            ServerURL       = 'https://pull.example.com:8080/PSDSCPullServer.svc'
            RegistrationKey = '<registration key>'
        }
    }
}
```

Remember this, because it'll be back later with its replacement.

The other half was the [pull server][02]. And that half came with some chores:

- You built your own Windows Server with IIS and the `DSC-Service` feature.
- You requested, bound and renewed a certificate.
- You had a database. The built-in one was good for up to 500 nodes. SQL Server for up to 3,500.
- You had MOF compiled configurations. And a checksum file next to it. And zipped modules with exactly the right name.
- You had to patch, back up and monitor.

The pull server is still a supported feature in Windows Server. But there are no plans for new features according to its documentation. Azure Automation State Configuration, the hosted version, will be [retired on September 30, 2027][03]. So the LCM's old home is up for sale.

> [!NOTE]
> Windows Server 2028 deprecates Windows PowerShell 5.1, the version that PowerShell DSC runs in. A deprecated
> feature still ships and is supported, but it's no longer developed and might be removed in a later release.
> Windows Server 2028 is in preview, so these plans can still change. See
> [Features removed or no longer developed in Windows Server][16].

## Why the LCM didn't make the leap to Microsoft DSC

Microsoft DSC is just one command. You pass it a YAML or JSON document. It calls resources. It returns JSON. It exits. It's pretty simple. In fact, it's described in two sentences in the [overview][04]. DSC doesn't have a local configuration manager. And it's invoked as a command. It doesn't run as a service.

Microsoft hasn't officially documented why. But it's been said many times in community calls and demos on YouTube. They left the orchestration to other tools. That was a deliberate choice. The engine of DSC, the actual executable, is just a simple tool. But it follows a strong contract. Here's my take on the reasons behind it, after following the project's issue tracker since 2024.

1. **It couldn't travel.** The Windows LCM was built with WMI and MOF. Linux had a different implementation. And macOS didn't have one at all. Microsoft DSC is a single binary that runs on all three. It doesn't use PowerShell. So there was no way to take the agent that grew up in Windows with it.
2. **It did too many things.** Delivery, scheduling, enforcement, downloading modules, reporting, reboots. All of it in one component. If you wanted to do one of those things differently, you had to work around the LCM.
3. **It had state.** The node had pending, current and previous configurations. All in MOF files. The new engine doesn't have state. It returns the result to whoever called it.
4. **Someone else already owns the schedule.** Most organizations have a pipeline, a management agent or a scheduler. It's a second agent with its own timer. It's competing with that.

All the LCM's jobs are covered in different ways:

| The LCM's job                          | In Microsoft DSC                                         |
| -------------------------------------- | -------------------------------------------------------- |
| Test and set configuration             | `dsc config test` and `dsc config set`                   |
| Schedule                               | Whoever calls `dsc`                                      |
| Pull configurations from server        | Higher-order tool                                        |
| Download modules required for document | Not in the engine. [Proposed][20] to use an OCI registry |
| Report status                          | JSON returned from `dsc`. Send it where you send it      |
| Reboot node                            | Caller's decision. `dsc` reports a restart is required   |
| Partial configurations                 | `Microsoft.DSC/Include`                                  |
| Wait for other node (`WaitFor*`)       | Removed on purpose                                       |

In my migration course, I have a lesson called [Map LCM features to Microsoft DSC][21]. I go through each LCM setting in that lesson.

I feel like this was a good design choice for a command line tool. And that is why "Where did the LCM go?" is going to be asked again and again. Both in issues, and in the hallway at conferences.

## Bring your own orchestrator: Microsoft's wishlist

The same overview describes DSC as a platform tool, and introduces the term "higher-order tool" for what sits on top. DSC is the tool that handles state. It is the tool on top that decides when to run DSC, with what document, and what to do with the result. The overview lists WinGet, Microsoft Dev Box and Azure Machine Configuration as early partners.

This is the current list, and here is what is missing:

- [WinGet Configuration][05] - runs a document on demand. There is no agent, so there is no drift detection after the fact.
- [Azure Machine Configuration][06] - has an agent, schedule and reporting. Requires Azure/Azure Arc. But PowerShell DSC is still the thing that runs on the bottom.
- A pipeline, or a scheduled task. You can do this today, with the stable release. You have to build delivery and reporting yourself.

Anything that can run a command and read JSON. That is the entire contract. You can write the smallest orchestrator possible in two lines:

```powershell
$result = dsc config test --file baseline.dsc.yaml | ConvertFrom-Json
$result.results | Where-Object { -not $_.result.inDesiredState } | Select-Object name, type
```

Schedule it, send the output to your log repository, and you have drift reporting.

But you don't have the things that the old pair gave you. Assign a configuration to a node, check it on a timer, correct the drift. See the state of the entire fleet in one place. Without requiring Azure.

The DSC project itself is building out delivery over SSH, a registry, signing, plug-ins. I wrote about those [two weeks ago][20]. But none of those run on a timer. I don't expect that to change.

The seat at the table that Microsoft left empty. Someone from the community took it.

## OpenDSC brings LCM home

[OpenDSC][07] was started by Thomas Nieto, a member of the DSC working group. It started as a thought experiment, "to bring back the LCM and pull server" [08]. It's open source, MIT license. Current release is 0.5.1. I [introduced the project][22] in April.

OpenDSC has two components. You might know them already:

- `OpenDsc.Lcm` - service on the node. Runs on Windows, Linux, macOS.
- `OpenDsc.Server` - pull server. One ASP.NET Core application. API for nodes. API for administrators. Web UI.

The LCM wakes up periodically. It does one of two things. If `Monitor` mode, it runs `dsc config test`. Reports if the node is in the desired state. If `Remediate` mode, runs `dsc config test`. If it sees drift, follows up with `dsc config set`.

December. `Monitor` gets added to the list. `Remediate` gets checked twice.

OpenDSC is not a replacement for Microsoft DSC. It is not bringing back PowerShell DSC either. It's a higher-order tool, like the ones listed in the previous section. `dsc` still does every test and every set.

![Figure 1: OpenDSC LCM in pull mode](images/opendsc-pull-mode-diagram.png)

In pull mode, the LCM registers with the server. It provides a registration key. The server returns a node id. After that, it authenticates with a client certificate. Every cycle, it compares the checksum of the assigned configuration with its own. Downloads a new bundle if it's different. Runs `dsc`. Reports the result.

The same caveat I mentioned two weeks ago. OpenDSC is a community project. It's not backed by Microsoft. No support contract. If your organization needs one, the Microsoft-backed option is Azure Machine Configuration.

## What is familiar. What is new

Remember the meta-configuration in the first section? Here is the file that replaces it. The `appsettings.json` of the OpenDSC LCM in pull mode:

```json
{
  "LCM": {
    "ConfigurationSource": "Pull",
    "ConfigurationMode": "Remediate",
    "ConfigurationModeInterval": "00:15:00",
    "PullServer": {
      "ServerUrl": "https://pull.example.com",
      "RegistrationKey": "<key-from-pull-server>",
      "ReportCompliance": true
    }
  }
}
```

No MOF to compile. No `Set-DscLocalConfigurationManager`. The service reloads the file when it changes.

Much of what you knew has an equivalent:

| PowerShell DSC                              | OpenDSC                                                         |
| ------------------------------------------- | --------------------------------------------------------------- |
| Meta-configuration. Compiles to `.meta.mof` | `appsettings.json`. Reloaded without restart                    |
| `RefreshMode`: `Push` or `Pull`             | `ConfigurationSource`: `Local` or `Pull`                        |
| `ApplyAndMonitor`                           | `Monitor`                                                       |
| `ApplyAndAutoCorrect`                       | `Remediate`                                                     |
| `ApplyOnly`                                 | No equivalent. Just run `dsc config set` once yourself          |
| `ConfigurationModeFrequencyMins = 15`       | `ConfigurationModeInterval = "00:15:00"`                        |
| Registration key. Stays valid.              | Registration key. Expires after 7 days (onboarding)             |
| `AgentId`                                   | `NodeId`. Written back to file after registration               |
| `ConfigurationNames` on node                | Assignment on the server                                        |
| MOF, checksum file                          | Versioned bundle of YAML/JSON files, checksum                   |
| Partial configurations                      | Composite configurations                                        |
| Configuration data                          | Parameters. Merged by scope: default, region, environment, node |
| `ReportServerWeb`                           | `ReportCompliance`. Reports page                                |
| Modules, downloaded from pull server        | No equivalent. Resources need to be present on the node already |
| `RebootNodeIfNeeded`                        | No equivalent                                                   |
| IIS, with `DSC-Service` feature             | One ASP.NET Core process. Windows. Linux. Container             |

There are three rows with "No equivalent". I'd rather you read that here than find out in production. In 0.5.1, I didn't find any apply-once mode. No reboot handling. No way to deliver resources needed for a document.

There are things with no row in the left column.

- LCM runs on Linux, macOS.
- Configurations have versions. Draft, publish.
- Web UI. Dashboard, nodes, configurations, parameters, reports.
- Node authentication with mutual TLS. Automation with personal access tokens.
- Grant access to one configuration or one parameter set without giving full access to the server.
- SQLite, PostgreSQL, SQL Server database.

Moving the pull server to Azure Container Apps

The OpenDSC pull server is a single Windows process with its own database and a directory to store uploaded configurations. This makes it a perfect fit for a container platform like Azure Container Apps.

| The old pull server's chores   | On Azure Container Apps                                                  |
| ------------------------------ | ------------------------------------------------------------------------ |
| Request and renew certificates | The ingress managed certificate is used                                  |
| Patch the server               | Rebuild the image                                                        |
| Keep the server running        | The platform restarts the container if it stops                          |
| Collect logs                   | Console output is sent to Log Analytics                                  |
| Back up the database           | A file share is used to store the SQLite database or PostgreSQL database |

A virtual machine is still used for the LCM node because a long-running server in a known state is what an LCM is for.

> [!NOTE]
> All lab files are available in the folder of this post in [my blog repository][14]. Download the folder and open PowerShell in it. `./azure/main.bicep` and `./registry.dsc.config.yaml` will resolve correctly.

### What you'll build

![Figure 2: The OpenDSC pull server on Azure Container Apps with a Windows node](images/opendsc-azure-architecture.png)

This lab creates two Bicep deployments. Both are written with Azure Verified Modules [09]. The first creates a container registry to store the Docker image for the pull server. The second creates the Container Apps environment, the server, a file share for its state, a virtual network and the node.

### Prerequisites

You need the following:

- An Azure subscription and the rights to create a resource group.
- PowerShell 7 with the Az module, signed in with `Connect-AzAccount`.
- The Bicep CLI on your `PATH`.
- Git.
- Docker Desktop with Linux containers enabled.

Note that all resources created in this lab cost money while they exist. At the end of the lab we will remove them.

### What changes behind an ingress

One thing that works differently on Container Apps is the way mutual TLS (mTLS) works. On a single machine, the OpenDSC server itself does the TLS handshake and extracts the node certificate from the connection. On Container Apps, there is a proxy in front of the container that does the TLS handshake for you. The container then receives plain HTTP on the port that it was configured to listen on. The client certificate is passed in a request header named `X-Forwarded-Client-Cert`.

Two settings on the ingress of the Container App allow for mTLS through the proxy. First, the `clientCertificateMode` is set to `accept`. This means that the proxy will ask every client for a certificate but also accepts clients without a certificate. For browsers this is the only sensible setting because browsers do not have a certificate. Second, the setting `Server__ClientCertificateHeader` on the server can be used to specify the name of the request header that contains the client certificate.

![Figure 3: Mutual TLS through the Container Apps ingress](images/opendsc-ingress-mtls.png)

> [!WARNING]
> Only set `Server__ClientCertificateHeader` when the container is behind a proxy that overwrites the header for every request. On Container Apps this is the case. On other platforms this setting can be used to spoof certificates and act as a node.

The LCM can use its own self-signed certificate and present it to the ingress of the Container App. The server will see the same thumbprint as on a direct connection. This lab does not create any certificates.

### Building the server image

OpenDSC does not yet publish a container image for the server. The changes that I had to make to the Dockerfile to make it build and to add the certificate header are in a pull request [10] that is still open as I write this. So for now you can build the image from my branch:

```powershell
git clone --branch fix-dockerfile-up https://github.com/Gijsreyn/opendsc.git
```

> [!TIP]
> Check the [OpenDSC releases][15] first. If the pull request has been merged and released by the time you read this, build from the release instead.

The first template, `registry.bicep`, creates a user-assigned managed identity and a container registry, and gives the identity the `AcrPull` role. Two of its settings undo a default of the AVM module:

```bicep
azureADAuthenticationAsArmPolicyStatus: 'enabled'
roleAssignmentMode: 'LegacyRegistryPermissions'
```

The AVM module rejects Microsoft Entra tokens that were issued for Azure Resource Manager. `Connect-AzContainerRegistry` presents such a token, and so does Container Apps when it pulls an image with a managed identity. Without the first line, the pull fails with `Unauthorized` and the container app never starts. The second line keeps the registry on classic role assignments, because a registry in the newer mode ignores `AcrPull`.

Create a resource group and deploy the registry:

```powershell
$resourceGroup = 'rg-opendsc-lab'
New-AzResourceGroup -Name $resourceGroup -Location 'westeurope'

$registry = New-AzResourceGroupDeployment -ResourceGroupName $resourceGroup -TemplateFile ./azure/registry.bicep
$env:OPENDSC_REGISTRY    = $registry.Outputs.registryLoginServer.Value
$env:OPENDSC_IDENTITY_ID = $registry.Outputs.serverIdentityResourceId.Value
```

Now build the image and push it to the registry. The first build can take a few minutes:

```powershell
$image = "$($registry.Outputs.registryLoginServer.Value)/opendsc-server:lab"

docker build --platform linux/amd64 --file ./opendsc/src/OpenDsc.Server/Dockerfile --tag $image ./opendsc
Connect-AzContainerRegistry -Name $registry.Outputs.registryName.Value
docker push $image
```

### Deploying the platform

The second template, `main.bicep`, deploys the rest of the lab. Most of the resources are created with the AVM modules. Only the settings that were changed in the previous section are described in more detail here.

```bicep
ingressExternal: true
ingressTargetPort: 8080
clientCertificateMode: 'accept'
scaleSettings: {
  minReplicas: 1
  maxReplicas: 1
}
```

This is the ingress of the container app.

```bicep
env: [
  {
    name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED'
    value: 'true'
  }
  {
    name: 'Server__ClientCertificateHeader'
    value: 'X-Forwarded-Client-Cert'
  }
]
```

These are the environment variables of the container. The first one is used to let the server know that the original request was HTTPS. The second one is the header that was described in the previous section.

There are two choices in the template for the lab. The server uses a SQLite database on an Azure Files share. If the share is mounted with the [`nobrl` option][11], it works for a single writer. Hence, there's only one replica in the app. If you need more than one, use PostgreSQL.

The node gets a public IP address, because there's no default outbound access in new virtual networks. The node needs to access GitHub and the pull server. It's the cheapest way for a single lab machine. Only RDP from your own address is allowed in the network security group. No other ports are used in the enrollment. For a fleet, use a NAT gateway on the subnet.

The password for the node and your public address are read from the environment variables in the parameter file. So, they aren't stored in a file.

```powershell
$env:OPENDSC_VM_PASSWORD = '<a strong password for the local administrator>'
$env:OPENDSC_RDP_SOURCE  = "$(Invoke-RestMethod -Uri 'https://api.ipify.org')/32"

$platform  = New-AzResourceGroupDeployment -ResourceGroupName $resourceGroup -TemplateParameterFile ./azure/main.bicepparam
$serverUrl = $platform.Outputs.serverUrl.Value
$vmName    = $platform.Outputs.nodeVmName.Value
$serverUrl
```

The deployment takes about 10 minutes. Go to the URL that's printed in your browser. Check the padlock. It's a certificate that's issued for the Container Apps domain. You and the server didn't do anything to get that.

<!-- Screenshot here: the sign-in page with the padlock and the azurecontainerapps.io address. -->

> [!NOTE]
> You might get asked to select a certificate if you have client certificates installed in your browser. This is because of the `accept` mode. Cancel that. Certificates are only needed for the nodes.

### First sign-in and a registration key

Sign in with `admin` and the password `admin`. The server will ask you to change the password immediately.

A registration key is required to enroll a node. You can create a key in the web UI. It's located under **Settings** > **Registration Keys**. I'll use the API for this. This way the rest of the lab can be done in a single PowerShell session.

```powershell
$session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
Invoke-RestMethod -Uri "$serverUrl/api/v1/auth/login" -Method Post -ContentType 'application/json' `
    -Body '{"username":"admin","password":"<the password you changed it to>"}' -WebSession $session

$key = Invoke-RestMethod -Uri "$serverUrl/api/v1/admin/registration-keys" -Method Post `
    -ContentType 'application/json' -Body '{"description":"Azure lab"}' -WebSession $session
```

The key is valid for 7 days. It's only used for onboarding. Once a node is registered, it's identified by its certificate.

### Bring home a node

Santa needs a chimney. This node doesn't have one. There is no connection to the virtual machine from the internet in the enrollment. [Run Command][12] is used to provide a script to the VM agent. After that, LCM only does outbound calls.

Microsoft DSC is required on the node, because that's the engine the LCM is calling. LCM itself is also required. `Install-OpenDscLcm.ps1` script downloads DSC and LCM from GitHub and installs them.

```powershell
$install = Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptPath ./azure/Install-OpenDscLcm.ps1
$install.Value[0].Message
```

A successful run ends with `dsc: <version>` and `service: OpenDscLcm is Running`. The service is running as `SYSTEM`. It can't use your `PATH`. So, the script adds DSC to the machine `PATH`.

The second script `Register-OpenDscLcm.ps1` is used to write the pull-mode settings you saw earlier. It contains the address of the container app and the registration key.

```powershell
$register = Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptPath ./azure/Register-OpenDscLcm.ps1 `
    -Parameter @{ ServerUrl = $serverUrl; RegistrationKey = $key.key }
$register.Value[0].Message
```

If it prints `Registered with https://... as node <guid>`, then the whole path is successful. The LCM created its certificate and presented it to the ingress. The ingress forwarded the certificate in the header. The server read it from the header, checked the key, and stored the thumbprint. Now, you can see the node on the **Nodes** page.

<!-- Screenshot here: the Nodes page with opendsc-node01 on it. -->

### From naughty to nice

The node is home, but it doesn't have anything to do yet. Let's give it this configuration. It's `registry.dsc.config.yaml` in the lab files.

```yaml
$schema: https://aka.ms/dsc/schemas/v3/bundled/config/document.json
resources:
  - name: Christmas list
    type: Microsoft.Windows/Registry
    properties:
      keyPath: HKLM\Software\Christmas
      valueName: List
      valueData:
        String: Nice
```

Upload it, publish version 1.0.0 and assign it to the node. New configuration starts as a draft. Only the published versions are sent to the node.

```powershell
$configName = 'ChristmasList'
$form = @{
    name       = $configName
    entryPoint = 'registry.dsc.config.yaml'
    files      = Get-Item ./registry.dsc.config.yaml
}

Invoke-RestMethod -Uri "$serverUrl/api/v1/configurations" -Method Post -Form $form -WebSession $session
Invoke-RestMethod -Uri "$serverUrl/api/v1/configurations/$configName/versions/1.0.0/publish" -Method Put -WebSession $session

$nodeId = (Invoke-RestMethod -Uri "$serverUrl/api/v1/nodes" -WebSession $session |
    Where-Object fqdn -like 'opendsc-node01.*').id
Invoke-RestMethod -Uri "$serverUrl/api/v1/nodes/$nodeId/configuration" -Method Put -ContentType 'application/json' `
    -Body (@{ configurationName = $configName } | ConvertTo-Json) -WebSession $session
```

The LCM checks in every 15 minutes. It will download the bundle, run `dsc config test` and report on the next cycle. The node registered in `Monitor` mode. On a fresh server, there's no registry value. So, the first report will put it on the naughty list. Out of desired state. No correction.

<!-- Screenshot here: the report in Monitor mode, not in the desired state. -->

Let's change the node to `Remediate` mode. Run the register script again, but with an extra parameter.

```powershell
Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptPath ./azure/Register-OpenDscLcm.ps1 `
    -Parameter @{ ServerUrl = $serverUrl; RegistrationKey = $key.key; ConfigurationMode = 'Remediate' }
```

The script restarts the service. So, you don't have to wait for the interval. The server identifies the node by its name. So, it keeps the ID and assignment. Now, LCM tests. It finds the drift. It follows up with `dsc config set`. Go to the **Reports** page. The node is in desired state. The report contains the output of `dsc` itself.

<!-- Screenshot here: the report in Remediate mode, in the desired state. -->

This is the `ApplyAndAutoCorrect` from the first section. It runs against a pull server. Nobody needs to patch it.

### When no presents arrive

Sooner or later a node will report a wrong state or no state at all. Look in this order:

1. The Nodes page in the OpenDsc LCM UI contains the LCM status, the assigned configuration, and the last check-in of each node.
2. The Reports page in the OpenDsc LCM UI contains all tests and set the node submitted, as well as the output of the engine.
3. On the node, the LCM writes to the Application event log under the source `OpenDsc.Lcm`.
4. The output of the container in the Azure Log Analytics is what the OpenDsc pull server made of the node's requests.

For the third point, log in to the node and run the following command to get the last 20 events from the Application event log for the source OpenDsc.Lcm.

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'OpenDsc.Lcm' } -MaxEvents 20 |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap
```

Most of the time, either the configuration is not assigned, the version of the configuration was never published, the node is still in `Monitor` mode, a resource the document needs is not installed on the node, the interval has not passed yet, or `ReportCompliance` is set to `false`.

### Taking down the tree

Because the whole lab is in one resource group, you can remove the entire thing, including the registry and the image, with a single command.

```powershell
Remove-AzResourceGroup -Name $resourceGroup -Force -AsJob
```

## The ghost of pull servers yet to come

For production I would change five things. These do not change the shape of what you built though:

- Custom domain with certificate from Key Vault to keep the name of the server if you recreate the app.
- PostgreSQL as database, to be able to run more than 1 replica of the pull server.
- Ingress with limited address ranges for your nodes, or the nodes are in an environment inside a virtual network and connect to the pull server privately.
- CertificateSource set to Platform on nodes that have a certificate from your own PKI.
- NAT Gateway for outbound traffic instead of a public IP address per node.

The production shape of the OpenDSC pull server is shown in Figure 4.

The production shape of the OpenDSC pull server is shown in Figure 4.

Your MOF files and most of your resources will not transfer, but the concepts will. Plan the migration with my course [Migrating from PowerShell DSC to Microsoft DSC][21] which covers this part.

OpenDSC is young. Pin the versions you deploy and read the release notes. Decide up front whether a community project is acceptable for something that runs on every server you own. And remember the three gaps from the comparison table: it doesn't deliver modules, it doesn't handle reboots, and the project doesn't ship a container image yet. Don't decommission a working pull server because of a Christmas post.

The layer on top of OpenDSC will probably get thinner as well. Once `dsc` itself can reach a machine over SSH, fetch from a registry and verify what it fetched, a tool like OpenDSC has less to bring along. I described those pieces in [the post from two weeks ago][20].

## Conclusion

The platform will now take care of the certificate that expires between Christmas and New Year.

Microsoft DSC left the LCM out on purpose, and I still think that was right for the engine. OpenDSC brought it back as a tool on top of that engine. The settings moved from a MOF to a JSON file, the agent learned Linux and macOS, and the pull server became a container that Azure keeps running.

The local lab, the web UI and the full walkthrough of the templates are in [The Microsoft DSC Handbook][13].

What's the chore of your old pull server that you would like to hand over first?

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/powershell/dsc/managing-nodes/metaconfig?view=dsc-1.1
[02]: https://learn.microsoft.com/powershell/dsc/pull-server/pullserver?view=dsc-1.1
[03]: https://learn.microsoft.com/azure/automation/automation-dsc-overview
[04]: https://learn.microsoft.com/powershell/dsc/overview?view=dsc-3.0
[05]: https://learn.microsoft.com/windows/package-manager/configuration/create-v3
[06]: https://learn.microsoft.com/azure/governance/machine-configuration/overview
[07]: https://github.com/opendsc/opendsc
[08]: https://github.com/PowerShell/DSC/issues/210#issuecomment-1738388410
[09]: https://aka.ms/avm
[10]: https://github.com/opendsc/opendsc/pull/163
[11]: https://learn.microsoft.com/azure/storage/files/storage-how-to-use-files-linux#mount-options
[12]: https://learn.microsoft.com/azure/virtual-machines/windows/run-command
[13]: https://leanpub.com/themicrosoftdschandbook
[14]: https://github.com/Gijsreyn/i-dont-like-ai-blog
[15]: https://github.com/opendsc/opendsc/releases
[16]: https://learn.microsoft.com/windows-server/get-started/removed-deprecated-features-windows-server?tabs=ws28-preview#features-no-longer-in-development
[20]: /no-agent-no-pull-server-no-problem-the-pieces-that-make-microsoft-dsc-enterprise-ready/
[21]: /courses/migrating-from-powershell-dsc/
[22]: /why-opendsc-could-become-the-missing-enforcement-layer-for-microsoft-desired-state-configuration/
[23]: images/lcm-representation.png