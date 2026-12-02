@description('Nombre base.')
param name string
@description('Region.')
param location string
@description('Subred de nodos.')
param subnetId string
@description('Identidad del plano de control.')
param controlPlaneIdentityId string
@description('Identidad kubelet.')
param kubeletIdentityId string
@description('Client ID kubelet.')
param kubeletClientId string
@description('Object ID kubelet.')
param kubeletPrincipalId string
@description('Grupo Entra administrador.')
param adminGroupObjectId string
@description('Version GA validada en preflight.')
param kubernetesVersion string
@description('Tamano VM disponible por zona.')
param nodeVmSize string
@description('Vacio para un pool regional; de otro modo un pool por zona.')
param availabilityZones array
@description('Workspace para logs del control plane.')
param workspaceId string
@description('Etiquetas.')
param tags object

resource aks 'Microsoft.ContainerService/managedClusters@2025-05-01' = {
  name: 'aks-${name}'
  location: location
  tags: tags
  sku: { name: 'Base', tier: 'Standard' }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${controlPlaneIdentityId}': {} }
  }
  properties: {
    kubernetesVersion: kubernetesVersion
    dnsPrefix: 'aks-${name}'
    enableRBAC: true
    disableLocalAccounts: true
    aadProfile: {
      managed: true
      enableAzureRBAC: true
      adminGroupObjectIDs: [adminGroupObjectId]
      tenantID: tenant().tenantId
    }
    apiServerAccessProfile: {
      enablePrivateCluster: true
      enablePrivateClusterPublicFQDN: false
      privateDNSZone: 'system'
    }
    identityProfile: {
      kubeletidentity: {
        resourceId: kubeletIdentityId
        clientId: kubeletClientId
        objectId: kubeletPrincipalId
      }
    }
    agentPoolProfiles: [{
        name: empty(availabilityZones) ? 'regional' : 'zone${availabilityZones[0]}'
        mode: 'System'
        type: 'VirtualMachineScaleSets'
        osType: 'Linux'
        osSKU: 'AzureLinux'
        vmSize: nodeVmSize
        count: 1
        enableAutoScaling: true
        minCount: 1
        maxCount: 2
        maxPods: 50
        osDiskSizeGB: 128
        osDiskType: 'Managed'
        vnetSubnetID: subnetId
        availabilityZones: empty(availabilityZones) ? null : [availabilityZones[0]]
        enableNodePublicIP: false
        enableEncryptionAtHost: true
        upgradeSettings: { maxSurge: '1' }
        tags: tags
    }]
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkDataplane: 'cilium'
      networkPolicy: 'cilium'
      podCidr: '10.244.0.0/16'
      serviceCidr: '10.240.0.0/16'
      dnsServiceIP: '10.240.0.10'
      loadBalancerSku: 'standard'
      outboundType: 'loadBalancer'
      loadBalancerProfile: { managedOutboundIPs: { count: 1 } }
    }
    oidcIssuerProfile: { enabled: true }
    securityProfile: { workloadIdentity: { enabled: true } }
    autoUpgradeProfile: {
      upgradeChannel: 'patch'
      nodeOSUpgradeChannel: 'NodeImage'
    }
    addonProfiles: {
      azurepolicy: { enabled: true }
      kubeDashboard: { enabled: false }
    }
  }
}

resource additionalPools 'Microsoft.ContainerService/managedClusters/agentPools@2025-05-01' = [for zone in skip(availabilityZones, 1): {
  parent: aks
  name: 'zone${zone}'
  properties: {
    mode: 'System'
    type: 'VirtualMachineScaleSets'
    osType: 'Linux'
    osSKU: 'AzureLinux'
    orchestratorVersion: kubernetesVersion
    vmSize: nodeVmSize
    count: 1
    enableAutoScaling: true
    minCount: 1
    maxCount: 2
    maxPods: 50
    osDiskSizeGB: 128
    osDiskType: 'Managed'
    vnetSubnetID: subnetId
    availabilityZones: [zone]
    enableNodePublicIP: false
    enableEncryptionAtHost: true
    upgradeSettings: { maxSurge: '1' }
    tags: tags
  }
}]

resource admin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(aks.id, adminGroupObjectId, 'cluster-admin')
  scope: aks
  properties: {
    principalId: adminGroupObjectId
    principalType: 'Group'
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      'b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b'
    )
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'control-plane'
  scope: aks
  properties: {
    workspaceId: workspaceId
    logs: [
      { category: 'kube-apiserver', enabled: true }
      { category: 'kube-audit-admin', enabled: true }
      { category: 'guard', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

output name string = aks.name
output oidcIssuer string = aks.properties.oidcIssuerProfile.issuerURL
