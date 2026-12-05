// Gives the app identity model and Content Understanding access on the shared Foundry hub account.
// Deployed into the hub's resource group.
param hubAccountName string
param principalId string

resource hub 'Microsoft.CognitiveServices/accounts@2024-10-01' existing = {
  name: hubAccountName
}

// Cognitive Services User: call models and Content Understanding.
var cognitiveServicesUserRoleId = 'a97b65f3-24c7-4388-baec-2e87135dc908'
// Cognitive Services Contributor: Content Understanding analyzer admin.
var cognitiveServicesContributorRoleId = '25fbc0a9-bd7c-42a3-aa1a-3b75d497ee68'

resource userAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: hub
  name: guid(hub.id, principalId, cognitiveServicesUserRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesUserRoleId)
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}

resource contributorAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: hub
  name: guid(hub.id, principalId, cognitiveServicesContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', cognitiveServicesContributorRoleId)
    principalId: principalId
    principalType: 'ServicePrincipal'
  }
}
