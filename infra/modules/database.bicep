@description('Nombre SQL MI globalmente unico.')
param name string
@description('Region.')
param location string
@description('Subred dedicada /24 con delegacion, NSG y route table.')
param subnetId string
@description('Object ID del grupo administrador Entra.')
param adminGroupObjectId string
@description('Nombre del grupo administrador Entra.')
param adminGroupName string
@description('Etiquetas.')
param tags object

resource instance 'Microsoft.Sql/managedInstances@2023-08-01' = {
  name: name
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  sku: { name: 'GP_Gen5', tier: 'GeneralPurpose', family: 'Gen5', capacity: 4 }
  properties: {
    subnetId: subnetId
    vCores: 4
    storageSizeInGB: 32
    licenseType: 'LicenseIncluded'
    zoneRedundant: false
    requestedBackupStorageRedundancy: 'Local'
    publicDataEndpointEnabled: false
    minimalTlsVersion: '1.2'
    proxyOverride: 'Proxy'
    timezoneId: 'UTC'
    collation: 'SQL_Latin1_General_CP1_CI_AS'
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: true
      login: adminGroupName
      principalType: 'Group'
      sid: adminGroupObjectId
      tenantId: tenant().tenantId
    }
  }
}

resource database 'Microsoft.Sql/managedInstances/databases@2023-08-01' = {
  parent: instance
  name: 'autos'
  location: location
  tags: tags
  properties: {
    createMode: 'Default'
  }
}

resource retention 'Microsoft.Sql/managedInstances/databases/backupShortTermRetentionPolicies@2023-08-01' = {
  parent: database
  name: 'default'
  properties: { retentionDays: 7 }
}

output name string = instance.name
output fqdn string = instance.properties.fullyQualifiedDomainName
output principalId string = instance.identity.principalId
