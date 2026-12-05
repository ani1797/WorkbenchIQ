// workbenchiq (run): the app's own resources, deployed as a deployment stack into rg-workbenchiq-run.
// Two Container Apps (web = public, api = internal only), one storage account, one managed identity.
// Registry, Container Apps environment and the Foundry hub are shared platform resources passed as parameters.
targetScope = 'resourceGroup'

param appName string = 'workbenchiq'

@allowed(['run', 'demo', 'proof'])
param appClass string = 'run'

param location string = resourceGroup().location

@description('Owner (tag).')
param owner string

@description('run: next review date. demo/proof: expiry date. YYYY-MM-DD.')
param lifecycleDate string

@description('Full API image reference built by scripts/deploy.sh.')
param apiImage string

@description('Full web image reference built by scripts/deploy.sh.')
param webImage string

param acrName string
param acrResourceGroup string
param containerAppEnvironmentId string

@description('Shared Foundry hub account name and its resource group.')
param hubAccountName string = 'aif-hub-eastus2-35a54'
param hubResourceGroup string = 'rg-hub-eastus2'

@description('Azure OpenAI style endpoint of the hub.')
param openAiEndpoint string = 'https://aif-hub-eastus2-35a54.openai.azure.com/'

@description('Content Understanding endpoint of the hub.')
param contentUnderstandingEndpoint string = 'https://aif-hub-eastus2-35a54.services.ai.azure.com/'

param analysisDeployment string = 'gpt-4.1'
param chatDeployment string = 'gpt-4.1-mini'

@description('Azure OpenAI data-plane API version.')
param openAiApiVersion string = '2024-10-21'

@description('Shared secret between web and api (>= 32 chars). Generated once by deploy.sh and reused.')
@secure()
param apiKey string

@description('Signs web session cookies. Generated once by deploy.sh and reused.')
@secure()
param authSecret string

@description('Demo login as user:password. Generated once by deploy.sh and reused.')
@secure()
param authUser1 string

param budgetAmount int = 40
param budgetContactEmail string
param budgetStartDate string = utcNow('yyyy-MM-01')

var lifecycleTagName = appClass == 'run' ? 'reviewOn' : 'expiresOn'
var tags = union({
  app: appName
  class: appClass
  owner: owner
  managedBy: 'bicep'
  '${lifecycleTagName}': lifecycleDate
}, {})

var containerName = 'workbenchiq-data'
var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${appName}-${appClass}'
  location: location
  tags: tags
}

module acrPull 'modules/acr-pull.bicep' = {
  name: 'acr-pull-${appName}-${appClass}'
  scope: resourceGroup(acrResourceGroup)
  params: {
    acrName: acrName
    principalId: identity.properties.principalId
  }
}

module hubAccess 'modules/hub-access.bicep' = {
  name: 'hub-access-${appName}-${appClass}'
  scope: resourceGroup(hubResourceGroup)
  params: {
    hubAccountName: hubAccountName
    principalId: identity.properties.principalId
  }
}

// SecurityControl=Ignore: the tenant policy otherwise forces publicNetworkAccess to Disabled on storage, which
// would block the Container App (no VNet / private endpoint by design). Access stays Entra-only (no shared key).
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'stwbiq${uniqueString(resourceGroup().id)}'
  location: location
  tags: union(tags, { SecurityControl: 'Ignore' })
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    allowSharedKeyAccess: false
    allowBlobPublicAccess: false
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    publicNetworkAccess: 'Enabled'
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

// The app runs with AZURE_STORAGE_ALLOW_CREATE_CONTAINER=false, so the container is created here.
resource container 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: containerName
}

resource blobRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: storage
  name: guid(storage.id, identity.id, storageBlobDataContributorRoleId)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

var registries = [
  {
    server: '${acrName}.azurecr.io'
    identity: identity.id
  }
]

var appIdentity = {
  type: 'UserAssigned'
  userAssignedIdentities: {
    '${identity.id}': {}
  }
}

// Settings shared by the api and the one-shot seed job.
var apiEnv = [
      { name: 'APP_NAME', value: appName }
      { name: 'AZURE_CLIENT_ID', value: identity.properties.clientId }
      { name: 'API_KEY', secretRef: 'api-key' }
      { name: 'AZURE_CONTENT_UNDERSTANDING_ENDPOINT', value: contentUnderstandingEndpoint }
      { name: 'AZURE_CONTENT_UNDERSTANDING_USE_AZURE_AD', value: 'true' }
      { name: 'AZURE_CONTENT_UNDERSTANDING_API_VERSION', value: '2025-11-01' }
      { name: 'AZURE_OPENAI_ENDPOINT', value: openAiEndpoint }
      { name: 'AZURE_OPENAI_USE_AZURE_AD', value: 'true' }
      { name: 'AZURE_OPENAI_DEPLOYMENT_NAME', value: analysisDeployment }
      { name: 'AZURE_OPENAI_MODEL_NAME', value: analysisDeployment }
      { name: 'AZURE_OPENAI_CHAT_DEPLOYMENT_NAME', value: chatDeployment }
      { name: 'AZURE_OPENAI_CHAT_MODEL_NAME', value: chatDeployment }
      { name: 'AZURE_OPENAI_API_VERSION', value: openAiApiVersion }
      { name: 'STORAGE_BACKEND', value: 'azure_blob' }
      { name: 'AZURE_STORAGE_AUTH_MODE', value: 'default' }
      { name: 'AZURE_STORAGE_ACCOUNT_NAME', value: storage.name }
      { name: 'AZURE_STORAGE_CONTAINER_NAME', value: containerName }
      { name: 'AZURE_STORAGE_ALLOW_CREATE_CONTAINER', value: 'false' }
      { name: 'DATABASE_BACKEND', value: 'json' }
      { name: 'RAG_ENABLED', value: 'false' }
]

// Backend: internal ingress only, single replica, single gunicorn worker.
resource api 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'ca-${appName}-api-${appClass}'
  location: location
  tags: tags
  identity: appIdentity
  properties: {
    managedEnvironmentId: containerAppEnvironmentId
    configuration: {
      ingress: {
        external: false
        targetPort: 8000
        transport: 'auto'
      }
      registries: registries
      secrets: [
        { name: 'api-key', value: apiKey }
      ]
    }
    template: {
      containers: [
        {
          name: 'api'
          image: apiImage
          resources: {
            cpu: json('1.0')
            memory: '2Gi'
          }
          env: apiEnv
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 1
      }
    }
  }
  dependsOn: [acrPull, hubAccess, blobRole, container]
}

// One-shot job that loads the demo data (3 customer profiles with 9 applications, and the commercial brokerage demo set)
// into blob storage. deploy.sh starts it on the first deploy; start it again with `SEED=1 scripts/deploy.sh`. The seed
// scripts use fixed ids, so running it twice overwrites the seeded records and leaves other records alone.
resource seedJob 'Microsoft.App/jobs@2024-03-01' = {
  name: 'job-${appName}-seed'
  location: location
  tags: tags
  identity: appIdentity
  properties: {
    environmentId: containerAppEnvironmentId
    configuration: {
      triggerType: 'Manual'
      replicaTimeout: 900
      replicaRetryLimit: 0
      manualTriggerConfig: {
        parallelism: 1
        replicaCompletionCount: 1
      }
      registries: registries
      secrets: [
        { name: 'api-key', value: apiKey }
      ]
    }
    template: {
      containers: [
        {
          name: 'seed'
          image: apiImage
          command: [ 'sh', '-c' ]
          args: [ 'python scripts/seed_customer360.py && python scripts/seed_broker_data.py' ]
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: apiEnv
        }
      ]
    }
  }
  dependsOn: [acrPull, hubAccess, blobRole, container]
}

// Front end: public ingress, proxies /api/* to the internal api with the shared API key.
resource web 'Microsoft.App/containerApps@2024-03-01' = {
  name: 'ca-${appName}-web-${appClass}'
  location: location
  tags: tags
  identity: appIdentity
  properties: {
    managedEnvironmentId: containerAppEnvironmentId
    configuration: {
      ingress: {
        external: true
        targetPort: 3000
        transport: 'auto'
      }
      registries: registries
      secrets: [
        { name: 'api-key', value: apiKey }
        { name: 'auth-secret', value: authSecret }
        { name: 'auth-user-1', value: authUser1 }
      ]
    }
    template: {
      containers: [
        {
          name: 'web'
          image: webImage
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
          env: [
            { name: 'API_URL', value: 'https://${api.properties.configuration.ingress.fqdn}' }
            { name: 'API_KEY', secretRef: 'api-key' }
            { name: 'AUTH_SECRET', secretRef: 'auth-secret' }
            { name: 'AUTH_USER_1', secretRef: 'auth-user-1' }
          ]
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 2
      }
    }
  }
  dependsOn: [acrPull]
}

resource budget 'Microsoft.Consumption/budgets@2023-05-01' = {
  name: 'budget-${appName}-${appClass}'
  properties: {
    category: 'Cost'
    amount: budgetAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      actual80: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 80
        thresholdType: 'Actual'
        contactEmails: [budgetContactEmail]
      }
      forecast100: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: [budgetContactEmail]
      }
    }
  }
}

output appUrl string = 'https://${web.properties.configuration.ingress.fqdn}'
output apiFqdn string = api.properties.configuration.ingress.fqdn
output storageAccountName string = storage.name
output identityPrincipalId string = identity.properties.principalId
