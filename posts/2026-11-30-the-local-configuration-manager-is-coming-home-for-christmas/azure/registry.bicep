// Stage 1: the container registry that receives the OpenDSC server image and
// the identity the container app later uses to pull it.
targetScope = 'resourceGroup'

@description('Azure region for all resources. Defaults to the resource group location.')
param location string = resourceGroup().location

@description('Short prefix used to derive resource names. Use the same value for both stages.')
@minLength(3)
@maxLength(9)
param namePrefix string = 'opendsc'

var suffix = uniqueString(resourceGroup().id)

module serverIdentity 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: 'server-identity'
  params: {
    name: 'id-${namePrefix}-server'
    location: location
  }
}

module registry 'br/public:avm/res/container-registry/registry:0.13.0' = {
  name: 'container-registry'
  params: {
    // Registry names allow letters and digits only
    name: 'cr${namePrefix}${suffix}'
    location: location
    acrSku: 'Basic'
    acrAdminUserEnabled: false
    // The module rejects Microsoft Entra tokens issued for the Azure Resource
    // Manager audience by default. Connect-AzContainerRegistry and the
    // Container Apps managed-identity pull both present exactly that kind of
    // token, so the lab keeps the service default of accepting them.
    azureADAuthenticationAsArmPolicyStatus: 'enabled'
    // Keep the classic AcrPull role meaningful. A registry in ABAC mode
    // ignores it in favour of the Container Registry Repository roles.
    roleAssignmentMode: 'LegacyRegistryPermissions'
    roleAssignments: [
      {
        principalId: serverIdentity.outputs.principalId
        principalType: 'ServicePrincipal'
        roleDefinitionIdOrName: 'AcrPull'
      }
    ]
  }
}

@description('Login server of the registry, for example cropendscabc123.azurecr.io.')
output registryLoginServer string = registry.outputs.loginServer

@description('Name of the registry, used to sign Docker in with Connect-AzContainerRegistry.')
output registryName string = registry.outputs.name

@description('Resource ID of the identity that is allowed to pull from the registry.')
output serverIdentityResourceId string = serverIdentity.outputs.resourceId
