// Stage 2: the OpenDSC pull server on Azure Container Apps and a Windows
// virtual machine that will run the LCM as a managed node.
targetScope = 'resourceGroup'

@description('Azure region for all resources. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Short prefix used to derive resource names. Kept short so the storage account name fits in 24 characters.')
@minLength(3)
@maxLength(9)
param namePrefix string = 'opendsc'

@description('Fully qualified reference of the server image, for example cropendscabc123.azurecr.io/opendsc-server:lab.')
param serverImage string

@description('Login server of the registry that holds the server image.')
param registryLoginServer string

@description('Resource ID of the user-assigned identity that has AcrPull on the registry.')
param serverIdentityResourceId string

@description('Local administrator account for the node virtual machine.')
param vmAdminUsername string = 'opendscadmin'

@description('Password for the local administrator account.')
@secure()
param vmAdminPassword string

@description('Size of the node virtual machine. Pick one that is available in your region and subscription.')
param vmSize string = 'Standard_D2s_v6'

@description('Public IPv4 CIDR allowed to reach the lab UI and the node over RDP, for example 203.0.113.10/32.')
param rdpSourceAddressPrefix string

var suffix = uniqueString(resourceGroup().id)

// One name is used for the file share and for its registration in the
// Container Apps environment, so the container app can refer to it by name
var dataShareName = 'opendsc-data'

// Owner and permissions for the mounted share. 1654 is the non-root 'app'
// user in the official .NET images. nobrl keeps SQLite happy on SMB.
var dataMountOptions = 'uid=1654,gid=1654,dir_mode=0700,file_mode=0600,nobrl'

// ---------------------------------------------------------------------------
// Observability
// ---------------------------------------------------------------------------

module logAnalytics 'br/public:avm/res/operational-insights/workspace:0.16.1' = {
  name: 'log-analytics'
  params: {
    name: 'log-${namePrefix}-${suffix}'
    location: location
  }
}

// ---------------------------------------------------------------------------
// Persistent storage for the server (SQLite database, uploaded
// configurations, data protection keys)
// ---------------------------------------------------------------------------

module storage 'br/public:avm/res/storage/storage-account:0.33.0' = {
  name: 'storage-account'
  params: {
    // Storage account names allow lowercase letters and digits only
    name: 'st${namePrefix}${suffix}'
    location: location
    kind: 'StorageV2'
    skuName: 'Standard_LRS'
    // Container Apps mounts SMB shares with the account key
    allowSharedKeyAccess: true
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: 'Allow'
    }
    fileServices: {
      shares: [
        {
          name: dataShareName
          shareQuota: 5
        }
      ]
    }
  }
}

// ---------------------------------------------------------------------------
// Container Apps environment and the pull server
// ---------------------------------------------------------------------------

module environment 'br/public:avm/res/app/managed-environment:0.16.0' = {
  name: 'container-apps-environment'
  params: {
    name: 'cae-${namePrefix}'
    location: location
    // Zone redundancy requires a virtual network; not needed for the lab
    zoneRedundant: false
    publicNetworkAccess: 'Enabled'
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsWorkspaceResourceId: logAnalytics.outputs.resourceId
    }
    storages: [
      {
        name: dataShareName
        kind: 'SMB'
        accessMode: 'ReadWrite'
        storageAccountName: storage.outputs.name
      }
    ]
  }
}

module server 'br/public:avm/res/app/container-app:0.23.0' = {
  name: 'container-app-server'
  params: {
    name: 'ca-${namePrefix}-server'
    location: location
    environmentResourceId: environment.outputs.resourceId
    managedIdentities: {
      userAssignedResourceIds: [
        serverIdentityResourceId
      ]
    }
    registries: [
      {
        server: registryLoginServer
        identity: serverIdentityResourceId
      }
    ]
    // The ingress terminates TLS with a managed certificate and talks plain
    // HTTP to the container on port 8080
    ingressExternal: true
    ingressTargetPort: 8080
    ingressAllowInsecure: false
    // Restrict access from first boot, before the seeded admin password is changed.
    ipSecurityRestrictions: [
      {
        name: 'lab-admin'
        ipAddressRange: rdpSourceAddressPrefix
        action: 'Allow'
      }
      {
        name: 'lab-node'
        ipAddressRange: '${nodePublicIp.outputs.ipAddress}/32'
        action: 'Allow'
      }
    ]
    // Ask clients for a certificate and forward it in X-Forwarded-Client-Cert.
    // Browsers do not send one, so the value is 'accept' rather than 'require'.
    clientCertificateMode: 'accept'
    activeRevisionsMode: 'Single'
    // SQLite on a file share supports a single writer
    scaleSettings: {
      minReplicas: 1
      maxReplicas: 1
    }
    containers: [
      {
        name: 'opendsc-server'
        image: serverImage
        resources: {
          cpu: json('0.5')
          memory: '1Gi'
        }
        env: [
          {
            name: 'ASPNETCORE_ENVIRONMENT'
            value: 'Production'
          }
          {
            // Trust X-Forwarded-Proto and X-Forwarded-For from the ingress
            name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED'
            value: 'true'
          }
          {
            // Read the node certificate the ingress forwards
            name: 'Server__ClientCertificateHeader'
            value: 'X-Forwarded-Client-Cert'
          }
        ]
        volumeMounts: [
          {
            volumeName: 'data'
            mountPath: '/app/data'
          }
        ]
      }
    ]
    volumes: [
      {
        name: 'data'
        storageType: 'AzureFile'
        storageName: dataShareName
        mountOptions: dataMountOptions
      }
    ]
  }
}

// ---------------------------------------------------------------------------
// Network and node virtual machine
// ---------------------------------------------------------------------------

// New virtual networks no longer get default outbound internet access, so the
// node needs an explicit way out to reach GitHub, the server, and Azure.
// A public IP address on the NIC is the cheapest option for a single lab
// machine; a NAT gateway on the subnet is the recommended choice for a fleet.
// The security group allows RDP from one address so you can sign in and look
// around; the built-in rules deny every other inbound connection.
module nodeSecurityGroup 'br/public:avm/res/network/network-security-group:0.5.3' = {
  name: 'node-security-group'
  params: {
    name: 'nsg-${namePrefix}-nodes'
    location: location
    securityRules: [
      {
        name: 'allow-rdp-from-admin'
        properties: {
          description: 'RDP to the node from the administrator address only'
          access: 'Allow'
          direction: 'Inbound'
          priority: 1000
          protocol: 'Tcp'
          sourceAddressPrefix: rdpSourceAddressPrefix
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '3389'
        }
      }
    ]
  }
}

module network 'br/public:avm/res/network/virtual-network:0.10.2' = {
  name: 'virtual-network'
  params: {
    name: 'vnet-${namePrefix}'
    location: location
    addressPrefixes: [
      '10.10.0.0/16'
    ]
    subnets: [
      {
        name: 'snet-nodes'
        addressPrefix: '10.10.1.0/24'
        networkSecurityGroupResourceId: nodeSecurityGroup.outputs.resourceId
        defaultOutboundAccess: false
      }
    ]
  }
}

module nodePublicIp 'br/public:avm/res/network/public-ip-address:0.12.0' = {
  name: 'node-public-ip'
  params: {
    name: 'vm-${namePrefix}-node01-pip01'
    location: location
  }
}

// Bootstrap and registration use the VM agent, not the optional RDP access.
module node 'br/public:avm/res/compute/virtual-machine:0.22.3' = {
  name: 'virtual-machine-node01'
  params: {
    name: 'vm-${namePrefix}-node01'
    computerName: 'opendsc-node01'
    location: location
    availabilityZone: -1
    osType: 'Windows'
    vmSize: vmSize
    adminUsername: vmAdminUsername
    adminPassword: vmAdminPassword
    imageReference: {
      publisher: 'MicrosoftWindowsServer'
      offer: 'WindowsServer'
      sku: '2025-datacenter-azure-edition'
      version: 'latest'
    }
    osDisk: {
      caching: 'ReadWrite'
      diskSizeGB: 128
      deleteOption: 'Delete'
      managedDisk: {
        storageAccountType: 'StandardSSD_LRS'
      }
    }
    nicConfigurations: [
      {
        nicSuffix: '-nic01'
        deleteOption: 'Delete'
        ipConfigurations: [
          {
            name: 'ipconfig01'
            subnetResourceId: network.outputs.subnetResourceIds[0]
            pipConfiguration: {
              publicIPAddressResourceId: nodePublicIp.outputs.resourceId
            }
          }
        ]
      }
    ]
    securityType: 'TrustedLaunch'
    secureBootEnabled: true
    vTpmEnabled: true
    encryptionAtHost: false
  }
}

@description('HTTPS address of the pull server.')
output serverUrl string = 'https://${server.outputs.fqdn}'

@description('Name of the node virtual machine, used by Invoke-AzVMRunCommand.')
output nodeVmName string = node.outputs.name

@description('Log Analytics workspace ID for querying container logs.')
output logAnalyticsWorkspaceId string = logAnalytics.outputs.logAnalyticsWorkspaceId
