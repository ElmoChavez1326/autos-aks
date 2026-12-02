targetScope = 'resourceGroup'

@description('Region aprobada para desarrollo.')
param location string = 'westus3'

@description('Prefijo corto: letras minusculas y numeros.')
@minLength(3)
@maxLength(10)
param workload string = 'autos'

@description('Object ID del grupo Entra administrador de AKS y SQL. No es el client ID.')
param adminGroupObjectId string

@description('Nombre visible del grupo administrador Entra.')
param adminGroupName string

@description('CIDR privado desde el que se ejecuta bootstrap SQL; debe tener conectividad y DNS hacia la VNet.')
param bootstrapCidr string = '10.70.19.0/24'

@description('Obligatorio: true si el NSG SQL ya existe. deploy-infra lo detecta automaticamente.')
param reuseSqlNsg bool

@description('Obligatorio: true si la tabla de rutas SQL ya existe. deploy-infra lo detecta automaticamente.')
param reuseSqlRoutes bool

@description('Version Kubernetes GA disponible en la region elegida, obtenida con preflight.ps1.')
param kubernetesVersion string

@description('Tamano VM validado en las zonas seleccionadas.')
param nodeVmSize string = 'Standard_D4s_v4'

@description('Vacio para modo regional sin zonas explicitas; opcional 1-3 zonas sin duplicados.')
@minLength(0)
@maxLength(3)
@allowed(['1', '2', '3'])
param availabilityZones array = []

var suffix = take(uniqueString(resourceGroup().id), 8)
var name = '${workload}-dev'
var tags = {
  workload: workload
  environment: 'development'
  managedBy: 'bicep'
}

module network './modules/network.bicep' = {
  name: 'network'
  params: {
    name: name
    location: location
    bootstrapCidr: bootstrapCidr
    reuseSqlNsg: reuseSqlNsg
    reuseSqlRoutes: reuseSqlRoutes
    tags: tags
  }
}

module identities './modules/identities.bicep' = {
  name: 'identities'
  params: {
    name: name
    location: location
    vnetId: network.outputs.vnetId
    tags: tags
  }
}

module registry './modules/registry.bicep' = {
  name: 'registry'
  params: {
    name: '${workload}${suffix}'
    location: location
    vnetId: network.outputs.vnetId
    subnetId: network.outputs.endpointSubnetId
    kubeletPrincipalId: identities.outputs.kubeletPrincipalId
    tags: tags
  }
}

module observability './modules/observability.bicep' = {
  name: 'observability'
  params: {
    name: name
    location: location
    tags: tags
  }
}

module compute './modules/compute.bicep' = {
  name: 'compute'
  params: {
    name: name
    location: location
    subnetId: network.outputs.aksSubnetId
    controlPlaneIdentityId: identities.outputs.controlPlaneId
    kubeletIdentityId: identities.outputs.kubeletId
    kubeletClientId: identities.outputs.kubeletClientId
    kubeletPrincipalId: identities.outputs.kubeletPrincipalId
    adminGroupObjectId: adminGroupObjectId
    kubernetesVersion: kubernetesVersion
    nodeVmSize: nodeVmSize
    availabilityZones: availabilityZones
    workspaceId: observability.outputs.workspaceId
    tags: tags
  }
  dependsOn: [registry]
}

module federation './modules/federation.bicep' = {
  name: 'federation'
  params: {
    identityName: identities.outputs.appName
    issuer: compute.outputs.oidcIssuer
  }
}

module database './modules/database.bicep' = {
  name: 'database'
  params: {
    name: 'sqlmi-${name}-${suffix}'
    location: location
    subnetId: network.outputs.sqlSubnetId
    adminGroupObjectId: adminGroupObjectId
    adminGroupName: adminGroupName
    tags: tags
  }
}

module gateway './modules/gateway.bicep' = {
  name: 'gateway'
  params: {
    name: name
    location: location
    subnetId: network.outputs.gatewaySubnetId
    workspaceId: observability.outputs.workspaceId
    availabilityZones: availabilityZones
    tags: tags
  }
}

output aksName string = compute.outputs.name
output availabilityZones array = availabilityZones
output location string = location
output acrName string = registry.outputs.name
output acrLoginServer string = registry.outputs.loginServer
output sqlName string = database.outputs.name
output sqlServer string = database.outputs.fqdn
output sqlIdentityObjectId string = database.outputs.principalId
output appIdentityClientId string = identities.outputs.appClientId
output appIdentityObjectId string = identities.outputs.appPrincipalId
output appIdentityName string = identities.outputs.appName
output publicUrl string = 'http://${gateway.outputs.publicIp}'
output gatewayName string = gateway.outputs.name
output workspaceName string = observability.outputs.name
