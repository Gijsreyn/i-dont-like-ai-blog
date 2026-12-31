---
title: "How to replace your Databricks Git proxy cluster with Serverless Private Git"
status: published
tags: ["Databricks", "Azure"]
custom_excerpt: "Connect Git folders to a private Git server over Private Link and switch off the proxy cluster."
featured: true
feature_image: images/cover.jpg
feature_image_alt: ''
---

It is common to have a Git server which is not accessible from the internet in an enterprise. Databricks Git folders also cannot access such servers unless configured. Previously this configuration was done using [Git server proxy][02] which is a single node cluster called **Repos Git Proxy** that proxies all Git operations from the workspace to the Git server. This cluster is not auto terminated since it needs to be running for Git pull to work.

So this is a cluster which you need to maintain and pay for just to do a simple `git pull`.

On December 11, 2026 [Serverless Private Git became generally available][01] in Azure Databricks. This provides similar functionality but without the need for a cluster. With serverless compute and Azure Private Link the Git request will be handled by serverless compute when required and proxied to your Git server through Azure Private Link.

![Figure 1: Before and after Serverless Private Git][13]

This article covers end-to-end setup of Serverless Private Git including Azure part via Bicep, Databricks part via CLI/PowerShell, enabling it in the workspace and removing the previous Git server proxy cluster. These instructions are based on [documentation of Serverless Private Git][03] as of December 13, 2026.

> [!NOTE]
> Azure Databricks has staged rollouts of new features. So the feature may be available in your account a week or more later than mentioned in the release notes. Also Serverless Private Git is disabled by default so there will be no effect on your workspace till it is enabled by an admin.

## What is Serverless Private Git?

Serverless Private Git is a solution to connect Azure Databricks workspace to a private Git server using serverless compute and Azure Private Link. A Git server is considered private if it is not accessible from the internet by users.

The flow for a Git operation in a Git folder would be:

1. Workspace receives the Git request and passes it to serverless compute.
2. Serverless compute forwards the request to a private endpoint managed by Databricks for your account.
3. The private endpoint is connected to a Private Link service in your virtual network.
4. The Private Link service is hosted on a Standard Load Balancer which forwards the request to the Git server.

None of these components are exposed to the public internet or are clusters owned by you.

![Figure 2: The path of a Git request][16]

## Serverless Private Git vs. the Git server proxy

Both solutions allow accessing private Git servers from Git folders. But they are very different otherwise.

| | Git server proxy | Serverless Private Git |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| Compute | Single node cluster **Repos Git Proxy** which is not auto terminated | Serverless compute which is provisioned on demand when there is a git request |
| How to reach the Git server | Via the workspace virtual network using a static ip address which is whitelisted in the Git server | Using Azure Private Link from a private endpoint to a Private Link service in your network |
| Provisioning | Enablement notebook in the workspace | Workspace toggle and an account level networking configuration |
| Configuration for certificates, proxy etc | Cluster environment variables | File in the workspace `/Workspace/.git_settings/config.json` |
| Logging | `/databricks/git-proxy/git-proxy.log` on the cluster | No logging |
| Regions | All regions where you have a virtual network | Azure regions supporting serverless compute |

First row is motivation to migrate. The proxy cluster needs to be running when there is a user Git request. In contrast Serverless Private Git can be down when there is no usage.

Fifth row is motivation to consider. If cloning through proxy fails you get access to logs. There are no logs with Serverless Private Git.

## Prerequisites

In order to reproduce this tutorial you will need:

- Azure Databricks account and workspace on Premium plan and you should be the account admin.
- A workspace with serverless compute enabled in one of the [regions supporting serverless compute][11]
- A Git server with signed certificate and valid HTTPS fully qualified domain name (FQDN) e.g. `git.idontlikeai.dev`
- An Azure virtual network containing the Git server which also has space for a Standard Load Balancer and a Private Link service. Note that the Git server needs to reside within the same virtual network as the load balancer.
- Ability to accept a private endpoint connection on the Private Link service.
- Azure PowerShell (the Az module), the Bicep CLI and the Databricks CLI.

![Figure 3: The six steps of the setup][17]

## Step 1 - Put the Git server behind a Private Link service

Serverless compute has no access to your virtual network. In order to give access you need a Private Link service which requires a Standard Load Balancer.

For creating these there are two articles in the portal: [one for the load balancer][09] and [one for the Private Link service][10]. The requirements are five items: load balancer, frontend ip configuration, backend pool containing the git server address, health probe and load balancing rule. And then the Private Link service in the same region as the load balancer.

That is a short Bicep file. Save it as `private-git.bicep`:

```bicep
@description('The region of the virtual network. The Private Link service has to be in the same region as the load balancer.')
param location string = resourceGroup().location

@description('The name of the virtual network that the Git server is in.')
param virtualNetworkName string

@description('The subnet for the frontend of the load balancer.')
param loadBalancerSubnetName string

@description('The subnet for the Private Link service. Its privateLinkServiceNetworkPolicies has to be Disabled.')
param privateLinkSubnetName string

@description('The private IP address of the Git server.')
param gitServerIpAddress string

@description('The HTTPS port of the Git server.')
param gitServerPort int = 443

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: virtualNetworkName

  resource loadBalancerSubnet 'subnets' existing = {
    name: loadBalancerSubnetName
  }

  resource privateLinkSubnet 'subnets' existing = {
    name: privateLinkSubnetName
  }
}

var loadBalancerName = 'lb-private-git'
var frontendName = 'frontend'

module loadBalancer 'br/public:avm/res/network/load-balancer:0.8.0' = {
  name: 'load-balancer'
  params: {
    name: loadBalancerName
    location: location
    skuName: 'Standard'
    frontendIPConfigurations: [
      {
        name: frontendName
        subnetResourceId: virtualNetwork::loadBalancerSubnet.id
      }
    ]
    backendAddressPools: [
      {
        name: 'git-server'
        backendMembershipMode: 'BackendAddress'
        virtualNetworkResourceId: virtualNetwork.id
        loadBalancerBackendAddresses: [
          {
            name: 'git-server'
            properties: {
              ipAddress: gitServerIpAddress
            }
          }
        ]
      }
    ]
    probes: [
      {
        name: 'https'
        protocol: 'Tcp'
        port: gitServerPort
        intervalInSeconds: 15
        numberOfProbes: 2
      }
    ]
    loadBalancingRules: [
      {
        name: 'https'
        protocol: 'Tcp'
        frontendPort: gitServerPort
        backendPort: gitServerPort
        frontendIPConfigurationName: frontendName
        backendAddressPoolName: 'git-server'
        probeName: 'https'
      }
    ]
  }
}

module privateLinkService 'br/public:avm/res/network/private-link-service:0.4.0' = {
  name: 'private-link-service'
  params: {
    name: 'pls-private-git'
    location: location
    loadBalancerFrontendIpConfigurationResourceIds: [
      '${loadBalancer.outputs.resourceId}/frontendIPConfigurations/${frontendName}'
    ]
    ipConfigurations: [
      {
        name: 'nat'
        primary: true
        privateIPAllocationMethod: 'Dynamic'
        privateIPAddressVersion: 'IPv4'
        subnetResourceId: virtualNetwork::privateLinkSubnet.id
      }
    ]
  }
}

@description('The value for resource_id in the private endpoint rule of the network connectivity configuration.')
output privateLinkServiceId string = privateLinkService.outputs.resourceId
```

[The Bicep file for the Private Link service](private-git.bicep)

The template takes a virtual network and two subnets that are there already. The subnet of the Private Link service needs its [network policies for Private Link services disabled][12], or the deployment is refused.

Deploy it to the resource group of the virtual network, and keep the output:

```powershell
$deployment = @{
    ResourceGroupName       = 'rg-git'
    TemplateFile            = 'private-git.bicep'
    TemplateParameterObject = @{
        virtualNetworkName     = 'vnet-git'
        loadBalancerSubnetName = 'snet-lb'
        privateLinkSubnetName  = 'snet-pls'
        gitServerIpAddress     = '10.0.1.4'
    }
}
$privateLinkServiceId = (New-AzResourceGroupDeployment @deployment).Outputs.privateLinkServiceId.Value
```

`$privateLinkServiceId` now holds the resource ID of the Private Link service. Step 3 asks for it.

## Step 2 - Create the network connectivity configuration (NCC)

[Network connectivity configuration][05] (NCC) is an entity in your Databricks account which defines external connectivity from the serverless compute of a workspace. The private endpoint for your Git server will be defined here. How to do this via the account UI is described in [Configure private connectivity to resources in your VNet][04].

There is a special constraint on private Git that there should be only one NCC per workspace. If there are multiple private Git servers, then they will all be added to the same NCC.

If you already have an NCC for the workspace, then follow step 3. Otherwise you need to create an NCC in the same region as the workspace. This would be done from the account UI under **Security** > **Network connectivity configurations** > **Add network configuration**. Using Databricks CLI (account logged in), it is just a single command:

```powershell
databricks account network-connectivity create-network-connectivity-configuration ncc-private-git westeurope
```

The answer has the ID of the NCC in `network_connectivity_config_id`. Attach the NCC to the workspace next. In the account console, open the workspace under **Workspaces** and pick the NCC under **Network connectivity configuration**. With the CLI:

```powershell
databricks account workspaces update <workspace-id> --network-connectivity-config-id <ncc-id>
```

An NCC has limits worth knowing before you design around it:

- An account can have 20 NCCs per region.
- A region can have 100 private endpoints, spread over those NCCs.
- An NCC can be attached to 50 workspaces, all in its own region.
- A private endpoint rule can name 100 domain names.

## Step 3 - Create the private endpoint rule

This is how the two parts are linked together. This creates the rule in the NCC to link to the Private Link service and sets the domain names that serverless compute should use for this.

According to the documentation, this can be done using the account API. To do so, you will need a token. For an account admin logged in via `Connect-AzAccount` the easiest way to get the token is:

```powershell
$accountId = '<account-id>'
$nccId     = '<ncc-id>'

# The ID is that of the Azure Databricks resource. It is the same for everyone.
$token = (Get-AzAccessToken -ResourceUrl '2ff814a6-3304-4ab8-85cb-cd0e6f879c1d').Token
```

You can also use a [service principal with access to the account][06] and its OAuth token, which would be preferred if used in a script/pipeline.

Now create the rule by specifying the id from step 1 and the Git server name:

```powershell
$rule = @{
    resource_id  = $privateLinkServiceId
    domain_names = @('git.idontlikeai.dev')
} | ConvertTo-Json

$request = @{
    Method         = 'Post'
    Uri            = "https://accounts.azuredatabricks.net/api/2.0/accounts/$accountId/network-connectivity-configs/$nccId/private-endpoint-rules"
    Authentication = 'Bearer'
    Token          = $token
    ContentType    = 'application/json'
    Body           = $rule
}
Invoke-RestMethod @request
```

Or use the Databricks CLI which abstracts away getting the token:

```powershell
$body = @{ resource_id = $privateLinkServiceId; domain_names = @('git.idontlikeai.dev') } | ConvertTo-Json -Compress
databricks account network-connectivity create-private-endpoint-rule $nccId --json $body
```

In either case, you receive information about the created rule:

```json
{
  "rule_id": "843ba2e5-bbbb-bbbb-bbbb-7f0d55555215",
  "network_connectivity_config_id": "5a9bdc5f-c43d-41cd-9a6d-1b653e20c7d2",
  "endpoint_name": "databricks-5a9bdc5f-c43d-41cd-9a6d-1b653e20c7d2-pe-99cbbac3",
  "connection_state": "PENDING",
  "domain_names": ["git.idontlikeai.dev"]
}
```

Note that the `connection_state` is currently `PENDING`. Databricks has requested a connection from your Private Link service but needs approval.

Also note something important about the domain name:

- Should be the actual domain name used by clients i.e. what is in the certificate. Wildcards or service level domains don't work.
- Must point directly at the backend. No dns chase or dns redirect.
- Names under a private-use top-level domain, such as `.internal`, `.localhost` or `.test`, are not supported.

## Step 4 - Approve the private endpoint connection

Wait a couple of minutes and then go into your Private Link service and approve the connection. Using the portal this means navigating to **Private Link Center** > **Private Link services** > your service > **Private endpoint connections** > **Approve**.

Using Azure PowerShell find and approve the pending connection:

```powershell
$connection = Get-AzPrivateEndpointConnection -PrivateLinkResourceId $privateLinkServiceId
$connection | Select-Object -Property Name, @{ Name = 'Status'; Expression = { $_.PrivateLinkServiceConnectionState.Status } }

Approve-AzPrivateEndpointConnection -ResourceId $connection.Id
```

It will take ten minutes for the connection to be up. The status will be `ESTABLISHED` in the account console under **Private endpoint rules** tab of the NCC or using the CLI:

```powershell
databricks account network-connectivity list-private-endpoint-rules $nccId
```

![Figure 4: The states of the connection][18]

## Step 5 - Enable Serverless Private Git in the workspace

Now that the network is setup, the workspace is not yet using it. By default Serverless Private Git is disabled and needs to be enabled by a workspace admin.

As per the documentation the switch is done on the [Previews page][07] of the workspace (even two days after the feature was made generally available). If the feature was enabled during the preview it will remain enabled.

## Step 6 - Clone a Git folder

Clone a Git folder from a repository on the private server or an existing one to test it as a user would.

There is an indicator in the UI to show that Serverless Private Git is enabled. This may take a few seconds to show up as serverless compute needs to be started.

## A custom certificate authority, proxy or port

The default configuration is for a Git server with a public certificate on port 443. If you need something different then you can specify it using a config file in the following location: `/Workspace/.git_settings/config.json`.

This file consists of two sections. `default` contains general options for all Git operations while `remotes` contains a list of options specific to one git server overriding the values from `default` for urls starting with the given `urlPrefix`:

| Setting          | Type    | Default | What it does                                                                      |
|------------------|---------|---------|-----------------------------------------------------------------------------------|
| `sslVerify`      | boolean | `true`  | Verify the certificate of the Git server                                          |
| `caCertPath`     | string  | empty   | The workspace path to the certificate of your own certificate authority           |
| `httpProxy`      | string  | empty   | An HTTP proxy to send the Git traffic through                                     |
| `customHttpPort` | integer | not set | The HTTP port of the Git server if it differs from the default                    |
| `urlPrefix`      | string  | none    | This is only present in `remotes` section and is mandatory. Start of remote urls. |

Example configuration for a Git server with a private certificate authority and another one on a different port:

```json
{
  "default": {
    "sslVerify": true,
    "caCertPath": "/Workspace/certificates/idontlikeai-root-ca.pem"
  },
  "remotes": [
    {
      "urlPrefix": "https://git-legacy.idontlikeai.dev/",
      "customHttpPort": 8443
    }
  ]
}
```

Things to note about this file:

- All Git users have to have View permissions to this file and also to all referenced certificates.
- Changes might take up to a minute before they become effective.
- At minimum the `default` section is needed. `remotes` is optional.
- Any option unknown to the system will simply be ignored so misspelling an option won't cause errors.

In case you used environment variables to run the Git server proxy on the cluster these are mapped into this file:

| On the proxy cluster                | In `config.json` |
|-------------------------------------|------------------|
| `GIT_PROXY_ENABLE_SSL_VERIFICATION` | `sslVerify`      |
| `GIT_PROXY_CA_CERT_PATH`            | `caCertPath`     |
| `GIT_PROXY_HTTP_PROXY`              | `httpProxy`      |
| `GIT_PROXY_CUSTOM_HTTP_PORT`        | `customHttpPort` |

## Retire the Git proxy cluster

When Serverless Private Git is enabled it will override all other types of private Git access including the Git server proxy. At this time the Git server proxy cluster is up and billing but there is no traffic going through it.

Therefore complete the following steps:

1. Verify that a Git action has the marker of Serverless Private Git.
2. Stop the cluster **Repos Git Proxy**.
3. Delete the scheduled job which creates the cluster if created. There is a recommendation in the proxy configuration to create such a job which would recreate the cluster.
4. If there is no other usage remove the static ip address of the proxy from the allowlist of the Git server.

## Troubleshooting

As there are no logs for the serverless proxy you need to follow the steps from 1 to 6 to troubleshoot. Here are the things to check:

- **Rule is still `PENDING`.** The connection has not been approved on the Private Link service. See step 4.
- **Connection is approved but rule is not `ESTABLISHED`.** Wait ten minutes and then verify that the Private Link service is in the same region as the load balancer.
- **Marker is not present.** Step 5 switch is not on, serverless compute is not enabled for the workspace or the NCC is bound to a different workspace than the current one.
- **Git server not found.** Verify that the name in `domain_names` matches the url of the repository. It should be the same name and should resolve directly to the backend of the load balancer.
- **Certificate issue.** The Git server requires a signed certificate for the name used. In case of internal certificate authority set `caCertPath` and verify the View permission on the certificate file and wait a minute.
- **Load balancer not forwarding traffic.** Check the health probe. The Git server should respond on the port of the health probe from the ip address in the backend pool.

## Limitations and cost

- Logs of the serverless proxy are not available.
- Serverless Private Git is only available in Azure regions with serverless compute.
- One NCC per workspace for private Git.
- Git server requires a signed certificate and a valid HTTPS FQDN.

Costs: there is no charge for the always on cluster. There is a charge for the serverless compute which processes the Git requests and also for networking if you are using serverless compute to access your own resources. See [Understand Databricks networking costs][08] for more information. The load balancer and the Private Link service will also show up on your Azure bill.

## Frequently asked questions

### What Git servers are supported by Serverless Private Git ?

The Serverless Private Git documentation does not mention any providers. It just requires a private Git server with a signed certificate and a valid HTTPS FQDN. The Git folders of Databricks support GitHub Enterprise, Bitbucket Server, Azure DevOps Server and GitLab self-managed.

### Is the Git server proxy still required?

No, Serverless Private Git overrides the proxy if it is available and the proxy cluster can be shut down. The proxy is needed if you are in a region without serverless compute or if you need the log file.

### Is it possible to connect to multiple private Git servers from a workspace?

Yes, they all will use the same NCC of the workspace and the private endpoint rule allows up to 100 domain names.

### Is Serverless Private Git required for Azure DevOps Services?

No, Azure DevOps Services is the cloud service of `dev.azure.com` and the Git folders can connect to it via the internet without any of the following procedures. The [documentation of the Git server proxy][02] also states that for all cloud hosted git services like GitHub.com, GitLab.com, Bitbucket Cloud and Azure DevOps Services no private Git connectivity is required.

Serverless Private Git is meant for a Git server in your own network. In case of Azure DevOps this would be Azure DevOps Server which is the self hosted product.

There is one situation where cloning from Azure DevOps Services will fail regardless of Private Link. If your Azure DevOps organization and Microsoft Entra ID have a conditional access policy enabled then Databricks will receive a "denied access" error. The [solution described by Microsoft][14] is to exclude the Azure Databricks IP addresses or users in the conditional access policy. Similarly for a Git provider with its own IP allowlist you can [add the Azure Databricks address for your region][15] to the allowlist.

## Conclusion

Git server proxy was a easy and good way to solve this issue (always available cluster for pulling).

Serverless Private Git does the same thing in a better way (more efficient (on demand) compute and still using Azure Private Link).

Most of the work is done in networking part (Private Link service and load balancer in front of the Git server, private endpoint rule in the NCC, one approval and one switch) after which the proxy cluster could be taken away.

Only reasons where migration would be impossible would be missing log file or if there is no serverless compute in the region. There is really nothing else keeping a cluster for Git.

In case of an enterprise advantage will increase depending on how many workspaces they have. With Git server proxy you need a separate cluster per workspace which is a cost and potential point of failure on a Monday morning. Network connectivity configuration can be used for 50 workspaces and thus just one Private Link service and one approval. It also gives you a private endpoint which is only accessible from your account which is simpler to sell to security department then having some IP address on their allowlist.

The thing is an individual developer sees less. There is no need for someone to have maintained a proxy cluster and there is no need to go to the platform team when cloning fails. The tradeoff is some seconds delay on initial Git command for starting serverless compute.

So what was the benefit for you? Are you using a Git proxy cluster now and how much does it cost you?

<!-- Link reference definitions -->
[01]: https://learn.microsoft.com/azure/databricks/release-notes/product/2026/december#serverless-private-git-is-now-generally-available
[02]: https://learn.microsoft.com/azure/databricks/repos/git-proxy
[03]: https://learn.microsoft.com/azure/databricks/repos/serverless-private-git
[04]: https://learn.microsoft.com/azure/databricks/security/network/serverless-network-security/pl-to-internal-network
[05]: https://learn.microsoft.com/azure/databricks/security/network/serverless-network-security/#ncc
[06]: https://learn.microsoft.com/azure/databricks/dev-tools/auth/oauth-m2m
[07]: https://learn.microsoft.com/azure/databricks/admin/workspace-settings/manage-previews#workspace
[08]: https://learn.microsoft.com/azure/databricks/security/network/serverless-network-security/cost-management
[09]: https://learn.microsoft.com/azure/load-balancer/quickstart-load-balancer-standard-internal-portal
[10]: https://learn.microsoft.com/azure/private-link/create-private-link-service-portal
[11]: https://learn.microsoft.com/azure/databricks/resources/feature-region-support#serverless-availability
[12]: https://learn.microsoft.com/azure/private-link/disable-private-link-service-network-policy
[13]: images/serverless-private-git.png
[14]: https://learn.microsoft.com/azure/databricks/repos/limits
[15]: https://learn.microsoft.com/azure/databricks/repos/repos-setup#configure-network-connectivity
[16]: images/request-path.png
[17]: images/six-steps.png
[18]: images/connection-states.png
