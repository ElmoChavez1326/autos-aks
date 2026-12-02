@description('Nombre base.')
param name string
@description('Region.')
param location string
@description('CIDR de administracion privada SQL.')
param bootstrapCidr string
@description('Etiquetas.')
param tags object
@description('Reutilizar el NSG SQL existente sin reemplazar reglas administradas por SQL MI.')
param reuseSqlNsg bool
@description('Reutilizar la tabla SQL existente sin reemplazar rutas administradas por SQL MI.')
param reuseSqlRoutes bool

var vnetPrefix = '10.70.0.0/16'
var aksPrefix = '10.70.0.0/20'
var gatewayPrefix = '10.70.16.0/24'
var ingressPrefix = '10.70.17.0/24'
var sqlPrefix = '10.70.18.0/24'
var endpointPrefix = '10.70.19.0/24'

resource aksNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: 'nsg-${name}-aks'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-private-ingress'
        properties: {
          priority: 200
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '8080'
          sourceAddressPrefix: gatewayPrefix
          destinationAddressPrefix: '*'
        }
      }
    ]
  }
}

resource gatewayNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: 'nsg-${name}-appgw'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'allow-http'
        properties: {
          priority: 200
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '80'
          sourceAddressPrefix: 'Internet'
          destinationAddressPrefix: '*'
        }
      }
      {
        name: 'allow-gateway-manager'
        properties: {
          priority: 210
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '65200-65535'
          sourceAddressPrefix: 'GatewayManager'
          destinationAddressPrefix: '*'
        }
      }
    ]
  }
}

resource sqlNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = if (!reuseSqlNsg) {
  name: 'nsg-${name}-sqlmi'
  location: location
  tags: tags
}

resource sqlNsgRef 'Microsoft.Network/networkSecurityGroups@2024-07-01' existing = {
  name: 'nsg-${name}-sqlmi'
}

resource sqlClients 'Microsoft.Network/networkSecurityGroups/securityRules@2024-07-01' = {
  parent: sqlNsgRef
  name: 'allow-sql-private-clients'
  properties: {
    priority: 200
    direction: 'Inbound'
    access: 'Allow'
    protocol: 'Tcp'
    sourcePortRange: '*'
    destinationPortRange: '1433'
    sourceAddressPrefixes: union([aksPrefix, sqlPrefix], [bootstrapCidr])
    destinationAddressPrefix: sqlPrefix
  }
  dependsOn: [sqlNsg]
}

resource sqlDeny 'Microsoft.Network/networkSecurityGroups/securityRules@2024-07-01' = {
  parent: sqlNsgRef
  name: 'deny-other-sql-clients'
  properties: {
    priority: 300
    direction: 'Inbound'
    access: 'Deny'
    protocol: 'Tcp'
    sourcePortRange: '*'
    destinationPortRange: '1433'
    sourceAddressPrefix: '*'
    destinationAddressPrefix: sqlPrefix
  }
  dependsOn: [sqlNsg]
}

resource privateNsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = [for component in ['ingress', 'pe']: {
  name: 'nsg-${name}-${component}'
  location: location
  tags: tags
  properties: {
    securityRules: []
  }
}]

resource sqlRoutes 'Microsoft.Network/routeTables@2024-07-01' = if (!reuseSqlRoutes) {
  name: 'rt-${name}-sqlmi'
  location: location
  tags: tags
  properties: {
    disableBgpRoutePropagation: false
  }
}

resource sqlRoutesRef 'Microsoft.Network/routeTables@2024-07-01' existing = {
  name: 'rt-${name}-sqlmi'
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' = {
  name: 'vnet-${name}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [vnetPrefix]
    }
    subnets: [
      {
        name: 'snet-aks'
        properties: {
          addressPrefix: aksPrefix
          networkSecurityGroup: { id: aksNsg.id }
          defaultOutboundAccess: false
        }
      }
      {
        name: 'snet-appgw'
        properties: {
          addressPrefix: gatewayPrefix
          networkSecurityGroup: { id: gatewayNsg.id }
        }
      }
      {
        name: 'snet-ingress'
        properties: {
          addressPrefix: ingressPrefix
          networkSecurityGroup: { id: privateNsg[0].id }
          defaultOutboundAccess: false
        }
      }
      {
        name: 'snet-sqlmi'
        properties: {
          addressPrefix: sqlPrefix
          networkSecurityGroup: { id: sqlNsgRef.id }
          routeTable: { id: sqlRoutesRef.id }
          delegations: [
            {
              name: 'sqlmi'
              properties: { serviceName: 'Microsoft.Sql/managedInstances' }
            }
          ]
        }
      }
      {
        name: 'snet-private-endpoints'
        properties: {
          addressPrefix: endpointPrefix
          networkSecurityGroup: { id: privateNsg[1].id }
          privateEndpointNetworkPolicies: 'Enabled'
          defaultOutboundAccess: false
        }
      }
    ]
  }
  dependsOn: [sqlClients, sqlDeny, sqlRoutes]
}

output vnetId string = vnet.id
output aksSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'snet-aks')
output gatewaySubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'snet-appgw')
output sqlSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'snet-sqlmi')
output endpointSubnetId string = resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, 'snet-private-endpoints')
