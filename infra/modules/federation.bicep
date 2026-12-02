@description('Identidad de aplicacion existente del modulo identities.')
param identityName string
@description('Emisor OIDC de AKS.')
param issuer string

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' existing = {
  name: identityName
}
resource credential 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2024-11-30' = {
  parent: identity
  name: 'autos-service-account'
  properties: {
    issuer: issuer
    subject: 'system:serviceaccount:autos:autos-app'
    audiences: ['api://AzureADTokenExchange']
  }
}
