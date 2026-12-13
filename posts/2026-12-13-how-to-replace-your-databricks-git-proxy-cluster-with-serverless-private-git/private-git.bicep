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
