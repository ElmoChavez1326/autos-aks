using './main.bicep'

param location = readEnvironmentVariable('AUTOS_LOCATION', 'westus3')
param workload = 'autos'
param adminGroupObjectId = readEnvironmentVariable('AUTOS_ADMIN_GROUP_ID')
param adminGroupName = readEnvironmentVariable('AUTOS_ADMIN_GROUP_NAME')
param kubernetesVersion = readEnvironmentVariable('AUTOS_KUBERNETES_VERSION')
param nodeVmSize = readEnvironmentVariable('AUTOS_NODE_VM_SIZE', 'Standard_D4s_v4')
var zonesCsv = readEnvironmentVariable('AUTOS_ZONES', '')
param availabilityZones = empty(zonesCsv) ? [] : split(zonesCsv, ',')
param bootstrapCidr = readEnvironmentVariable('AUTOS_BOOTSTRAP_CIDR', '10.70.19.0/24')
param reuseSqlNsg = bool(readEnvironmentVariable('AUTOS_REUSE_SQL_NSG'))
param reuseSqlRoutes = bool(readEnvironmentVariable('AUTOS_REUSE_SQL_ROUTES'))
