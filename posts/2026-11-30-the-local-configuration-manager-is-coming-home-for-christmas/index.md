---
title: "The Local Configuration Manager is coming home for Christmas"
status: draft
tags: ["Microsoft Desired State Configuration v3", "Azure"]
custom_excerpt: "OpenDSC brings back the Local Configuration Manager."
feature_image: images/cover.jpg
feature_image_alt: ''
---

This Christmas, Microsoft Desired State Configuration (DSC) may not be the best solution for you. There is a small risk that the pull server certificates could expire between Christmas and New Year's. The person who set up the pull server initially left the organization two years ago, and now it's your on-call time to fix it.

Historically, DSC was composed of two main components: the pull server and the Local Configuration Manager (LCM). But the current Microsoft implementation of DSC is missing these parts.

In response to this gap, a community-driven initiative titled OpenDSC has emerged. This project has developed an independent LCM implementation that operates utilizing the core Microsoft DSC engine.

The purpose of this post is to demonstrate the differences between OpenDSC and the legacy PowerShell DSC. To do this we will create a pull server in Azure Container Apps and then create a single Windows Server VM to see how it detects and fixes configuration drift.

I need to make a couple of points clear before we go any further. OpenDSC is in pre-release version 1.0. I am a contributor to the project. The lab in this post uses a customized version of OpenDSC to configure the Azure Container App as a pull server.

The following topics will be covered in this guide:

- The historical roles of the LCM and the surviving functionalities within Microsoft DSC
- Practical methods for utilizing these remaining functions
- The fundamental architecture of LCMs and pull servers within the OpenDSC ecosystem
- The process of deploying pull servers via Azure Container Apps

To go directly to the hands-on lab, skip to the [Moving the pull server to Azure Container Apps][46] section.

## The ghost of pull servers past

The LCM has been around since [Windows PowerShell 4.0][24]. In addition to being able to pull configurations from a pull server, it could also push configurations directly to a node. The [configuration documentation for 5.x][01] shows that the LCM runs with a default `ConfigurationModeFrequencyMins` of 15 minutes and `RefreshFrequencyMins` of 30 minutes. The LCM in pull mode will download modules as required, send status reports to the pull server, and even reboot the node if RebootNodeIfNeeded is true.

![Figure 1:The Windows PowerShell Local Configuration Manager][23]

Here's an example of a 5.x meta-configuration:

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

The Pull Server is the second component of the DSC architecture. It can be a Windows Server running the DSC-Service role on IIS. It can also be Azure Automation State Configuration. The Pull Server is responsible for provisioning the server, installing IIS, configuring SSL, creating a backend database (MDB/ESENT or SQL Server), managing the compiled MOF configurations, the checksum files and the ZIP files for modules. It's also responsible for the ongoing maintenance of the pull server such as patching, backups and monitoring.

Microsoft's [performance guidance][02] states that for MDB/ESENT databases the limit is 500 nodes and for SQL Server it's 3,500 nodes. Azure Automation State Configuration is also supported, but it's scheduled for [retirement on September 30, 2027][03]. Microsoft's guidance for customers using Azure Automation State Configuration is to migrate to Azure Machine Configuration.

> [!NOTE]
> Windows PowerShell 5.1 is going to be deprecated in the upcoming Windows Server 2028 release. This means that while it's still included and supported, no new features will be added and it will be removed in a future release. Note that Windows Server 2028 is currently in preview, so plans may change. See [Features removed or no longer developed in Windows Server][16] for more details.

## Why the LCM didn't make the leap to Microsoft DSC

Microsoft DSC today is a single command that runs the resources for a given JSON or YAML input, produces JSON as output and exits. That's it. In the [overview of Microsoft DSC][04] the whole of the LCM is summed up in two sentences.

The [overview][04] states: "The DSC command line tool invokes the specified DSC resources. Higher-order tools invoke the DSC command line tool as part of a larger orchestration process." This means that the LCM is no longer part of Microsoft DSC. It is now an on-demand command line tool rather than a persistent background service.

I've been following the development of Microsoft DSC since 2024. My take on why the LCM was left out of Microsoft DSC is that Microsoft has made a strategic decision to focus on the resources for DSC, and leave the LCM to other tools.

Three factors help explain this strategic shift:

1. **Cross-platform portability.** Microsoft DSC is a platform for state management that is designed to be cross-platform, i.e. it can run on Windows, macOS, and Linux without the need for PowerShell. Microsoft DSC maintains backward compatibility with PowerShell resources [via adapters][04].
1. **Modular ownership.** The old LCM was a monolithic delivery, scheduling, reporting, and enforcement mechanism. `dsc` provides a single command line interface that allows the calling application to verify a document, decide whether to run an application, and send the JSON output to the appropriate reporting mechanism.
1. **Leveraging existing schedulers.** If the organization already uses some form of management agent or CI/CD pipeline to schedule jobs, then the organization can simply use `dsc` as part of that job. However, the organization must then take on the responsibility of the LCM in order to implement the document delivery, scheduling, reporting and enforcement functionality.
1. **Strong JSON Schema contract.** Microsoft DSC gives tools a consistent way to discover and validate resource behavior through JSON Schema.

Also, the following table summarizes the responsibilities of the LCM and how they are handled in Microsoft DSC.

| The LCM's job                          | In Microsoft DSC                                                                                                          |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Test and set configuration             | `dsc config test` and `dsc config set`                                                                                    |
| Schedule                               | Whoever calls `dsc`                                                                                                       |
| Pull configurations from server        | Higher-order tool                                                                                                         |
| Download modules required for document | Provision the required resources separately                                                                               |
| Report status                          | JSON returned from `dsc`. Send it where you send it                                                                       |
| Reboot node                            | Plan reboot handling in the caller                                                                                        |
| Partial configurations                 | [`Microsoft.DSC/Include`][25] can compose documents, but doesn't reproduce the LCM's partial-configuration delivery model |
| Wait for other node (`WaitFor*`)       | Coordinate dependencies between nodes outside `dsc`                                                                       |

My dedicated migration curriculum includes a specific module titled [Map LCM features to Microsoft DSC][21] which provides an in-depth analysis of every LCM configuration setting.

This modular approach is excellent for a command-line utility, but it presents challenges for those accustomed to a persistent node-level service.

## Bring your own orchestrator

The documentation defines DSC as a foundational platform for state management, pointing toward "higher-order tools" that build upon this base. Early examples of these partners include Azure Machine Configuration, Microsoft Dev Box, and WinGet.

These tools serve distinct operational requirements:

- [WinGet Configuration][05] – A one-time machine setup tool using `winget configure` but without persistent monitoring.
- [Azure Machine Configuration][06] - Azure Machine Configuration is a fully managed service from Microsoft to audit and configure Arc-enabled servers and Azure VMs. This is the recommended migration path for Azure Automation users. However, Microsoft DSC is not implemented in Azure Machine Configuration and still uses PowerShell DSC underneath
- Custom Pipelines or Scheduled Tasks – Users can currently implement these using the stable release, though they must independently develop the reporting and delivery mechanisms

For basic documents that do not feature nested resources, executing a [DSC test][26] yields a JSON response sufficient for identifying resources experiencing drift:

```powershell
$result = dsc config test --file baseline.dsc.yaml | ConvertFrom-Json
$result.results | Where-Object { -not $_.result.inDesiredState } | Select-Object name, type
```

While one could schedule this check and export the results to a log repository, this approach lacks the integrated features of the traditional LCM/Pull Server duo, such as automated drift correction on a timer or a centralized dashboard for an entire fleet outside of the Azure ecosystem.

I have [previously discussed proposals][20] regarding signing, registries, and delivery via SSH. However, these concepts do not constitute a formal commitment to a native agent capable of scheduling and reporting.

To fill the void left by Microsoft, the community has stepped forward.

## OpenDSC brings LCM home

[OpenDSC][07] is an open-source project released under the MIT license. I first [covered the project in April][22]. The demonstration in this article utilizes [OpenDSC LCM v0.5.1][15] while the server component is derived from my specific fork of the OpenDSC project.

The OpenDSC architecture consists of two primary parts: the OpenDsc.Server pull server and the OpenDsc.Lcm service residing on the node. The service is compatible with macOS, Linux, and Windows. The pull server itself is an ASP.NET Core application featuring a web-based user interface and APIs for both administrative tasks and node interactions.

The [v0.5.1 worker][27] highlights the functional split. The `Monitor` function executes `dsc config test` and transmits the findings if reporting is active. The `Remediate` function performs the same test but follows up with `dsc config set` if any drift is detected.

It is important to clarify that OpenDSC is neither a replacement for Microsoft DSC nor a revival of PowerShell DSC. It functions as a higher-order tool, similar to WinGet or Azure Machine Configuration, where `dsc` remains the underlying engine for all testing and configuration applications.

![Figure 1: OpenDSC LCM in pull mode](images/opendsc-pull-mode-diagram.png)

In a pull configuration, a node performs [registration][28] using a client certificate and a registration key. Once registered, the node stores a unique ID provided by the server. All subsequent interactions are authenticated via the client certificate, meaning the registration key is only required for the initial handshake.

The OpenDSC project is a community-led effort and as such does not have official Microsoft support. Organizations that require vendor-backed support for this management layer should prioritize evaluating [Azure Machine Configuration][06].

## What is familiar and what is new

In contrast to the legacy meta-configuration, OpenDSC utilizes an `appsettings.json` file for the LCM in pull mode:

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

This system eliminates the need for MOF compilation or the `Set-DscLocalConfigurationManager` command. The [LCM is designed to load this JSON dynamically][29], enabling updates without requiring a service restart.

These are some of the traditional concepts of PowerShell DSC that are mapped to OpenDSC concepts:

| PowerShell DSC                              | OpenDSC                                                                                               |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Meta-configuration. Compiles to `.meta.mof` | `appsettings.json`. Reloaded without restart                                                          |
| `RefreshMode`: `Push` or `Pull`             | `ConfigurationSource`: `Local` or `Pull`                                                              |
| `ApplyAndMonitor`                           | `Monitor` reports drift, but doesn't apply a newly assigned configuration                             |
| `ApplyAndAutoCorrect`                       | `Remediate`                                                                                           |
| `ApplyOnly`                                 | No apply-once mode in the [v0.5.1 worker][27]. `dsc config set` is a one-off command, not a pull mode |
| `ConfigurationModeFrequencyMins = 15`       | `ConfigurationModeInterval = "00:15:00"`                                                              |
| Pull-service registration key               | Enrollment key; [expires after seven days by default][30] unless an expiry is specified               |
| `AgentId`                                   | `NodeId`. Written back to file after registration                                                     |
| `ConfigurationNames` on node                | Assignment on the server                                                                              |
| MOF, checksum file                          | Versioned bundle of YAML/JSON files, checksum                                                         |
| Partial configurations                      | Composite configurations                                                                              |
| Configuration data                          | Parameters [merged by configurable scope precedence][31]                                              |
| `ReportServerWeb`                           | `ReportCompliance`. Reports page                                                                      |
| Modules, downloaded from pull server        | No equivalent. Resources need to be present on the node already                                       |
| `RebootNodeIfNeeded`                        | No equivalent                                                                                         |
| IIS, with `DSC-Service` feature             | One ASP.NET Core process. Windows. Linux. Container                                                   |

It is important to understand the differences between the current PowerShell DSC concepts and OpenDSC before deploying to production. The OpenDSC worker is responsible for downloading configuration bundles and running DSC. It does not install any resources on the node or reboot the node if needed.

The [OpenDSC architecture docs][32] go into more detail, but here are a few other features worth knowing about:

- The LCM application runs on both macOS and Linux
- Configuration states can be either published or draft
- Personal access tokens can be created in the OpenDSC web UI for automation purposes and TLS certificates can be configured for LCM nodes
- Access can be restricted on a per parameter or per configuration basis
- While SQLite was used in the previous versions of OpenDSC, in the current version of OpenDSC it is possible to use SQL Server and PostgreSQL as well

## Moving the pull server to Azure Container Apps

The pull server is implemented as an ASP.NET Core application running as a Linux container in Azure. The TLS termination is done by Azure and the user is responsible for managing the container and its data.

The comparison of a standard pull server with a pull server running on Azure Container Apps is shown in the table below.

| Chore                | Standard pull server                                  | OpenDSC on Azure Container Apps                               |
|----------------------|-------------------------------------------------------|---------------------------------------------------------------|
| The server           | A Windows Server with IIS and the `DSC-Service` role  | A Linux container. Azure runs the host                        |
| TLS                  | You request, bind and renew the certificate           | The ingress of Container Apps terminates TLS                  |
| Database             | MDB/ESENT up to 500 nodes, SQL Server up to 3,500     | SQLite, stored on Azure Files                                 |
| Configurations       | Compiled MOF files, checksum files and zipped modules | Uploaded through the web UI or the API, as draft or published |
| Updates and patching | You patch Windows and IIS                             | You change the ASP.NET Core application and rebuild the image |
| Monitoring           | You set it up yourself                                | Logs are written to Log Analytics                             |
| Instances            | One for every Windows Server you build                | One replica                                                   |

Two rows deserve a closer look. Updating the pull server is no longer a patch night on a Windows Server. You change the ASP.NET Core application, rebuild the Docker image and Container Apps rolls out the new revision. The single replica is a deliberate choice. SQLite on a file share supports only one writer, so the lab keeps exactly one instance running. If you need more, switch the database to SQL Server or PostgreSQL first.

A virtual machine is used to maintain the state of the LCM node. Now, download the [lab files][14] to a directory of your choice and open PowerShell in that directory. The files `registry.dsc.config.yaml` and `azure/main.bicep` are located in that directory.

The OpenDSC LCM version is used in combination with the [Microsoft DSC engine version 3.3.0][34] on the server side.

The final architecture of this lab is shown in Figure 2. It consists of two [Azure Verified Modules][09], creating a container registry for the OpenDSC pull server image and deploying the pull server on Azure Container Apps, a Windows node and the necessary infrastructure.

![Figure 2: The OpenDSC pull server on Azure Container Apps with a Windows node](images/opendsc-azure-architecture.png)

The prerequisites for this lab:

- Azure account with sufficient permissions to create the resources
- PowerShell 7 with `Az` module, connected to Azure using `Connect-AzAccount`
- Bicep CLI in the PATH
- Git
- Docker Desktop with Linux containers enabled

> [!NOTE]
> Create a new resource group for this lab and delete it after you are finished to avoid costs on Azure.

The client certificate handling can be configured in two different ways. The Ingress can be configured to accept client certificates with the setting [`clientCertificateMode: 'accept'`][36] and then the admin can access the OpenDSC web UI without certificate. When client certificate handling is configured on the client side, OpenDSC uses mutual TLS (mTLS). On the server side, the [server forwarding middleware][37] must be configured to process the `Server__ClientCertificateHeader`.

The diagram below shows the interaction of mTLS between the container apps and OpenDSC.

![Figure 3: Mutual TLS through the Container Apps ingress][47]

The LCM creates its own client certificate. The identity of the node is validated by the middleware on the server side by checking the certificate itself. The value of the header's Hash is not used.

The server image is created by modifying a base image to add the server forwarding middleware. I have submitted the modifications as a [pull request][10] to the Dockerfile of the base image. The [version of the base image used in this lab][38] has the following changes: the server is listening on port 8080 and it publishes the net10.0 interface IP. To use the version of OpenDSC of this lab, you can use the following commands to clone the code and prepare it:

```powershell
git clone https://github.com/Gijsreyn/opendsc.git
git -C ./opendsc checkout --detach beb35b352d4a7350de6745e5d1d09699ecdf2d3a
```

 > [!TIP]
 > If you want to use a [newer version of OpenDSC][39], then the modifications of the server forwarding must be incorporated into the new version before you can use it in this lab.

The `registry.bicep` template creates the container registry and the user assigned managed identity with the `AcrPull` permissions. The following properties must be set on the template:

```bicep
azureADAuthenticationAsArmPolicyStatus: 'enabled'
roleAssignmentMode: 'LegacyRegistryPermissions'
```

The `enabled` status for ARM authentication allows managed identities to access images from the registry. This is [required for Container Apps][40]. The `LegacyRegistryPermissions` is required to get the `AcrPull` permissions working properly for retrieving images. Check these settings before you start to build the Docker image.

Run the following PowerShell commands to deploy the registry. This will create the resource group and run the Bicep template.

```powershell
$registry = New-AzResourceGroupDeployment -ResourceGroupName $resourceGroup -TemplateFile .\azure\registry.bicep
```

The deployment output will contain the registry login server details. Use this to configure the `OPENDSC_REGISTRY` and `OPENDSC_IDENTITY_ID` environment variables.

Now, build and upload the image with these commands:

```powershell
docker build -t c7ba9987b6a74d1ebc2804039a14d3f24658cd6a .
docker push c7ba9987b6a74d1ebc2804039a14d3f24658cd6a
$image = "$($registry.Outputs.registryLoginServer.Value)/opendsc-server:lab"
docker build --platform linux/amd64 --file opendsc/src/OpenDsc.Server/Dockerfile -t $image opendsc
Login-AzContainerRegistry -Name $registry.Outputs.registryName.Value
docker pull $image
```

Another Bicep template is used to deploy the rest of the resources, including HTTPS ingress. It defines a single instance of the web app and exposes port 8080.

See [this documentation][41] to understand how to configure HTTP connection rules.

Initially, the web application doesn't allow any external access. To change these permissions, you need to set a new administrator password. For Container Apps to pull the image with its managed identity, the registry must [accept ARM-audience tokens][40]. Add the required environment variables to allow the acceptance of client certificates.

OpenDSC Server uses Azure Files to store configuration bundles and SQLite data. It runs as a single replica. It uses the [`nobrl` mount option][11] to disable byte range locking for SMB. Since this is a lab, we accept the risks of using SQLite on a network filesystem (see [SQLite on Network Filesystems][42]). In production, you would want to use a separate PostgreSQL server and have proper backup/restore for the bundle store.

The template restricts default outbound traffic for the node subnet (see [Default Outbound Access][43]). A public IP is assigned to the VM so it can make specific outbound connections to OpenDSC server and GitHub. RDP access is allowed via Network Security Group for troubleshooting, but the main enrollment will be done via Azure Run Command. Subnet level outbound access would be better than public IPs in a scaled deployment.

The parameters file will pull the VM password and your public IP from environment variables. Set the password securely like this:

```powershell
$env:OPENDSC_RDP_SOURCE  = "$(Invoke-RestMethod -Uri 'https://api.ipify.org')/32"
$env:OPENDSC_VM_PASSWORD = Read-Host 'VM administrator password' -MaskInput

try {
    $platform = New-AzResourceGroupDeployment -ResourceGroupName $resourceGroup `
        -TemplateParameterFile ./azure/main.bicepparam -ErrorAction Stop
} finally {
    Remove-Item Env:\OPENDSC_VM_PASSWORD
}
$serverUrl = $platform.Outputs.serverUrl.Value
$vmName    = $platform.Outputs.nodeVmName.Value
$serverUrl
```

Use the generated URL to access the server. Make sure your browser is using the allowed IP and the Container Apps domain with valid TLS. If you can't access, check the ingress rules and your current public IP.

> [!NOTE]
> If your browser asks you to choose a client certificate because of the `accept` mode, just cancel the prompt. The certificates are only used for node authentication.

### First sign in and registration key

The [database seeder for the server][44] creates a first `admin` user with password `admin`. This user will need to change password on first login. This is a bootstrap account, intended for initial setup only. Secure it immediately. You should only allow access to the administrator IP and the VM IP via ingress allow list.

You need a key to register the node. Usually, you would generate a key in the web UI under Settings > Registration Keys. For this lab, we will use the API to create a key in the PowerShell session.

```powershell
$session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$login = @{
    username = 'admin'
    password = Read-Host 'New OpenDSC administrator password' -MaskInput
} | ConvertTo-Json
try {
    Invoke-RestMethod -Uri "$serverUrl/api/v1/auth/login" -Method Post -ContentType 'application/json' `
        -Body $login -WebSession $session | Out-Null
} finally {
    Remove-Variable login
}

$key = Invoke-RestMethod -Uri "$serverUrl/api/v1/admin/registration-keys" -Method Post `
    -ContentType 'application/json' -Body '{"description":"Azure lab","maxUses":1}' -WebSession $session
```

This key is only configured for single use. It will [expire after 7 days][30] if you don't specify an end date. After registration, the node will use the certificate generated during enrollment to authenticate.

### Bring home a node

To enroll, you need to run the LCM on the node to connect it to the OpenDSC pull server. This is done by running a bootstrap script via [Run Command][12] on the Azure VM agent.

The LCM requires the Microsoft DSC engine. So you need both. The script `Install-OpenDscLcm.ps1` will download and install them from GitHub.

```powershell
$install = Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptPath ./azure/Install-OpenDscLcm.ps1
$install.Value[0].Message
```

This script will add DSC to system PATH and configure the `DscExecutablePath` in OpenDSC LCM service. This will make it work as a background service regardless of user login.

Then, the script `Register-OpenDscLcm.ps1` will configure pull mode on the VM using the server URL and registration key.

```powershell
$register = Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptPath ./azure/Register-OpenDscLcm.ps1 `
    -Parameter @{ ServerUrl = $serverUrl; RegistrationKey = $key.key }
$registration = $register.Value[0].Message
$registration
if ($registration -notmatch '(?m)^Registered with \S+ as node (?<id>[0-9a-f-]{36})\s*$') {
    throw 'No registered node ID in the Run Command output. Check the LCM event log before continuing.'
}
$nodeId = [guid]$Matches['id']
```

This ID is the persistent identifier for the node. It will now show up on the Nodes page in the OpenDSC UI. This is the official enrollment record. Note that only the server endpoint is secured with HTTPS.

### From naughty to nice

We are going to assign a task to the node. This is going to use `registry.dsc.config.yaml` as an example. This uses the [Registry resource][45] which is included in Windows DSC for demo purposes. It's not for production.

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

Now we need to upload, publish (version 1.0.0) and assign to the node. Configurations go through draft to published before they are pushed to the node.

```powershell
$configName = 'ChristmasList'
$form = @{
    name       = $configName
    entryPoint = 'registry.dsc.config.yaml'
    files      = Get-Item ./registry.dsc.config.yaml
}

Invoke-RestMethod -Uri "$serverUrl/api/v1/configurations" -Method Post -Form $form -WebSession $session
Invoke-RestMethod -Uri "$serverUrl/api/v1/configurations/$configName/versions/1.0.0/publish" -Method Put -WebSession $session

Invoke-RestMethod -Uri "$serverUrl/api/v1/nodes/$nodeId/configuration" -Method Put -ContentType 'application/json' `
    -Body (@{ configurationName = $configName } | ConvertTo-Json) -WebSession $session
```

We start the node in `Monitor` mode with a reporting interval of 15 minutes. We need to wait for the report to see the starting state. The report on a new node should say that it is out of desired state. We need to verify that the registry key is missing.

```powershell
$readList = @'
$ErrorActionPreference = 'Stop'
$path = 'HKLM:\Software\Christmas'
$list = if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path).GetValue('List') }
if ($null -eq $list) { 'List is absent' } else { "List=$list" }
'@
(Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptString $readList).Value[0].Message
```

We now want to enforce the configuration. We change the mode to `Remediate`. We do this in place. This means we keep the node ID, certificate, and assignment without needing a new registration key.

```powershell
$changeMode = @'
$ErrorActionPreference = 'Stop'
$path = Join-Path $env:ProgramData 'OpenDSC\LCM\appsettings.json'
$settings = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
$settings.LCM.ConfigurationMode = 'Remediate'
$settings | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding UTF8
Restart-Service -Name OpenDscLcm
'@
Invoke-AzVMRunCommand -ResourceGroupName $resourceGroup -VMName $vmName `
    -CommandId 'RunPowerShellScript' -ScriptString $changeMode
```

Now we need to wait for the next report. Then re-run `$readList`. This should trigger the [worker logic][27] to `set` when it detects drift. We want to see a positive remediation report. We want to see `List=Nice` on the VM. If we don't, we need to dig into the local logs on the node.

### When no presents arrive

If the node isn't reporting or it's reporting the wrong state, what's our troubleshooting checklist?

1. Look at the Nodes page on the pull server. What is the assigned configuration? What was the last check-in time?
2. Look at the Reports page. What data did the node send?
3. Look in the Application event log on the node. Look for `OpenDsc.Lcm` source.
4. Look in Azure Log Analytics for the container output. How did the pull server handle incoming requests from the node?

For step 3 we need to log in to the virtual machine. We can run this command to see the 20 latest events from `OpenDsc.Lcm` in the Application log:

```powershell
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'OpenDsc.Lcm' } -MaxEvents 20 |
    Format-Table TimeCreated, LevelDisplayName, Message -Wrap
```

### Taking down the tree

We've checked that the `$resourceGroup` is the dedicated group for the lab. We remove the group. This removes the registry, image, VM and also the lab data.

```powershell
Remove-AzResourceGroup -Name $resourceGroup -Force -AsJob
```

## The ghost of pull servers yet to come

Here are 5 things I'd start with for a production pilot. Not validated in the lab.

- Custom domain with certificate from Key Vault. (Keep server name if you recreate app.)
- Separate PostgreSQL database before we look at multiple replicas. Test shared bundle access/recovery. Database failover.
- [Private ingress][33]. Where your nodes can reach it. Or narrow list of allowed source ranges.
- CertificateSource: Platform (for nodes that have a suitable certificate already from your PKI). Test enrollment/rotation before rollout.
- Explicit subnet egress. e.g. [NAT Gateway][43] instead of public IP per node.

![Figure 4: Proposed production setup with private ingress, PostgreSQL, shared bundle storage](images/opendsc-production-shape.png)

Now we need to convert our MOF documents to DSC configuration documents. Inventory your existing resources. Don't assume everything will convert or everything needs replacing. Read [the DSC overview][04] to see what can be invoked by the PowerShell adapters. My course [Migrating from PowerShell DSC to Microsoft DSC][21] covers the inventory.

Pin the versions you are deploying. Decide upfront if a community project is good enough for your support requirements. Keep existing pull server until you've proven you can deliver resources you need. Handle reboots. See missing check-ins. Recover data from new server in a pilot. Don't decommission a working pull server because of a Christmas post.

## Conclusion

The HTTPS endpoint for this lab is taken care of by Azure. It can't tell you if your old configurations will run on the new node. That's why you try one first. See what it reports. See what it changes. Decide what chores you're ready to take back.

See [The Microsoft DSC Handbook][13] for the local lab, web UI and full walkthrough of templates.

What chore on your old pull server do you want to hand over first?

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/powershell/dsc/managing-nodes/metaconfig?view=dsc-1.1
[02]: https://learn.microsoft.com/powershell/dsc/pull-server/pullserver?view=dsc-1.1
[03]: https://learn.microsoft.com/azure/automation/automation-dsc-overview
[04]: https://learn.microsoft.com/powershell/dsc/overview?view=dsc-3.0
[05]: https://learn.microsoft.com/windows/package-manager/configuration/create-v3
[06]: https://learn.microsoft.com/azure/governance/machine-configuration/overview
[07]: https://github.com/opendsc/opendsc
[09]: https://aka.ms/avm
[10]: https://github.com/opendsc/opendsc/pull/163
[11]: https://learn.microsoft.com/azure/storage/files/storage-how-to-use-files-linux#mount-options
[12]: https://learn.microsoft.com/azure/virtual-machines/windows/run-command
[13]: https://leanpub.com/themicrosoftdschandbook
[14]: https://github.com/Gijsreyn/i-dont-like-ai-blog/tree/main/posts/2026-11-30-the-local-configuration-manager-is-coming-home-for-christmas
[15]: https://github.com/opendsc/opendsc/releases/tag/v0.5.1
[16]: https://learn.microsoft.com/windows-server/get-started/removed-deprecated-features-windows-server?tabs=ws28-preview#features-no-longer-in-development
[20]: /no-agent-no-pull-server-no-problem-the-pieces-that-make-microsoft-dsc-enterprise-ready/
[21]: /courses/migrating-from-powershell-dsc/
[22]: /why-opendsc-could-become-the-missing-enforcement-layer-for-microsoft-desired-state-configuration/
[23]: images/lcm-representation.png
[24]: https://learn.microsoft.com/powershell/dsc/managing-nodes/metaconfig4?view=dsc-1.1
[25]: https://learn.microsoft.com/powershell/dsc/reference/resources/microsoft/dsc/include/?view=dsc-3.0
[26]: https://learn.microsoft.com/powershell/dsc/reference/cli/config/test?view=dsc-3.0
[27]: https://github.com/opendsc/opendsc/blob/v0.5.1/src/OpenDsc.Lcm/LcmWorker.cs
[28]: https://github.com/opendsc/opendsc/blob/v0.5.1/docs/authentication.md
[29]: https://github.com/opendsc/opendsc/blob/v0.5.1/src/OpenDsc.Lcm/Program.cs
[30]: https://github.com/Gijsreyn/opendsc/blob/beb35b352d4a7350de6745e5d1d09699ecdf2d3a/src/OpenDsc.Server/Services/RegistrationKeyService.cs
[31]: https://github.com/opendsc/opendsc/blob/v0.5.1/docs/pull-server/parameter-merging.md
[32]: https://github.com/opendsc/opendsc/blob/v0.5.1/docs/pull-server/architecture.md
[33]: https://learn.microsoft.com/azure/container-apps/ingress-overview
[34]: https://github.com/PowerShell/DSC/releases/tag/v3.3.0
[36]: https://learn.microsoft.com/azure/container-apps/client-certificate-authorization
[37]: https://github.com/Gijsreyn/opendsc/blob/beb35b352d4a7350de6745e5d1d09699ecdf2d3a/src/OpenDsc.Server/Authentication/ForwardedClientCertificateExtensions.cs
[38]: https://github.com/Gijsreyn/opendsc/blob/beb35b352d4a7350de6745e5d1d09699ecdf2d3a/src/OpenDsc.Server/Dockerfile
[39]: https://github.com/opendsc/opendsc/releases
[40]: https://learn.microsoft.com/azure/container-apps/managed-identity-image-pull
[41]: https://learn.microsoft.com/azure/container-apps/ip-restrictions
[42]: https://www.sqlite.org/useovernet.html
[43]: https://learn.microsoft.com/azure/virtual-network/ip-services/default-outbound-access
[44]: https://github.com/Gijsreyn/opendsc/blob/beb35b352d4a7350de6745e5d1d09699ecdf2d3a/src/OpenDsc.Server/Data/DatabaseSeeder.cs
[45]: https://learn.microsoft.com/powershell/dsc/reference/resources/microsoft/windows/registry/?view=dsc-3.0
[46]: #moving-the-pull-server-to-azure-container-apps
[47]: images/opendsc-ingress-mtls.png
