@description('Nombre base.')
param name string
@description('Region.')
param location string
@description('VNet que administra la identidad de AKS.')
param vnetId string
@description('Etiquetas.')
param tags object

resource identities 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = [for kind in ['control', 'kubelet', 'app']: {
  name: 'id-${name}-${kind}'
  location: location
  tags: tags
}]

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: last(split(vnetId, '/'))
}

resource networkRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vnet.id, identities[0].id, 'network')
  scope: vnet
  properties: {
    principalId: identities[0].properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '4d97b98b-1d4f-4787-a291-c67834d212e7')
  }
}

resource identityRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(identities[1].id, identities[0].id, 'operator')
  scope: identities[1]
  properties: {
    principalId: identities[0].properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'f1a07417-d97a-45cb-824c-7a7467783830')
  }
}

output controlPlaneId string = identities[0].id
output kubeletId string = identities[1].id
output kubeletClientId string = identities[1].properties.clientId
output kubeletPrincipalId string = identities[1].properties.principalId
output appClientId string = identities[2].properties.clientId
output appPrincipalId string = identities[2].properties.principalId
output appName string = identities[2].name
