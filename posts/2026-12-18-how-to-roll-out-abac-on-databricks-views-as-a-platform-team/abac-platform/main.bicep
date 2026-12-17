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
