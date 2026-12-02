@description('Nombre base.')
param name string
@description('Region.')
param location string
@description('Subred dedicada de Application Gateway.')
param subnetId string
@description('Workspace para access y WAF logs.')
param workspaceId string
@description('Etiquetas.')
param tags object
@description('Vacio omite seleccion zonal; si se eligen zonas, las mismas que AKS.')
param availabilityZones array

var gatewayName = 'agw-${name}'
var gatewayId = resourceId('Microsoft.Network/applicationGateways', gatewayName)

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-07-01' = {
  name: 'pip-${name}-web'
  location: location
  tags: tags
  zones: empty(availabilityZones) ? null : availabilityZones
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource waf 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2024-07-01' = {
  name: 'waf-${name}'
  location: location
  tags: tags
  properties: {
    policySettings: {
      state: 'Enabled'
      mode: 'Detection'
      requestBodyCheck: true
      maxRequestBodySizeInKb: 128
      fileUploadLimitInMb: 10
    }
    managedRules: {
      managedRuleSets: [
        { ruleSetType: 'OWASP', ruleSetVersion: '3.2' }
      ]
    }
  }
}

resource gateway 'Microsoft.Network/applicationGateways@2024-07-01' = {
  name: gatewayName
  location: location
  tags: tags
  zones: empty(availabilityZones) ? null : availabilityZones
  properties: {
    sku: { name: 'WAF_v2', tier: 'WAF_v2' }
    autoscaleConfiguration: { minCapacity: 2, maxCapacity: 3 }
    enableHttp2: false
    firewallPolicy: { id: waf.id }
    sslPolicy: { policyType: 'Predefined', policyName: 'AppGwSslPolicy20220101S' }
    gatewayIPConfigurations: [
      { name: 'gateway', properties: { subnet: { id: subnetId } } }
    ]
    frontendIPConfigurations: [
      { name: 'public', properties: { publicIPAddress: { id: publicIp.id } } }
    ]
    frontendPorts: [
      { name: 'http', properties: { port: 80 } }
    ]
    backendAddressPools: [
      {
        name: 'aks-internal'
        properties: { backendAddresses: [{ ipAddress: '10.70.17.10' }] }
      }
    ]
    probes: [
      {
        name: 'ready'
        properties: {
          protocol: 'Http'
          host: '127.0.0.1'
          path: '/health/ready'
          interval: 30
          timeout: 10
          unhealthyThreshold: 3
          match: { statusCodes: ['200'] }
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: 'http'
        properties: {
          port: 80
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          requestTimeout: 60
          probe: { id: '${gatewayId}/probes/ready' }
        }
      }
    ]
    httpListeners: [
      {
        name: 'http-listener'
        properties: {
          frontendIPConfiguration: { id: '${gatewayId}/frontendIPConfigurations/public' }
          frontendPort: { id: '${gatewayId}/frontendPorts/http' }
          protocol: 'Http'
          firewallPolicy: { id: waf.id }
        }
      }
    ]
    requestRoutingRules: [
      {
        name: 'autos'
        properties: {
          priority: 100
          ruleType: 'Basic'
          httpListener: { id: '${gatewayId}/httpListeners/http-listener' }
          backendAddressPool: { id: '${gatewayId}/backendAddressPools/aks-internal' }
          backendHttpSettings: { id: '${gatewayId}/backendHttpSettingsCollection/http' }
        }
      }
    ]
  }
}

resource diagnostics 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'access-and-waf'
  scope: gateway
  properties: {
    workspaceId: workspaceId
    logs: [
      { category: 'ApplicationGatewayAccessLog', enabled: true }
      { category: 'ApplicationGatewayFirewallLog', enabled: true }
    ]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

output name string = gateway.name
output publicIp string = publicIp.properties.ipAddress
