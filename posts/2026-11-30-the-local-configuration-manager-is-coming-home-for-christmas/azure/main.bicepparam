using './main.bicep'

param location = 'westeurope'
param namePrefix = 'opendsc'

// Values from the registry deployment and the image you pushed with Docker
param registryLoginServer = readEnvironmentVariable('OPENDSC_REGISTRY')
param serverImage = '${readEnvironmentVariable('OPENDSC_REGISTRY')}/opendsc-server:lab'
param serverIdentityResourceId = readEnvironmentVariable('OPENDSC_IDENTITY_ID')

// Node virtual machine
param vmAdminUsername = 'opendscadmin'
param vmAdminPassword = readEnvironmentVariable('OPENDSC_VM_PASSWORD')
param vmSize = 'Standard_D2s_v6'
// Your public IPv4 CIDR for the lab UI and RDP, for example 203.0.113.10/32
param rdpSourceAddressPrefix = readEnvironmentVariable('OPENDSC_RDP_SOURCE')
