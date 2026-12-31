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
