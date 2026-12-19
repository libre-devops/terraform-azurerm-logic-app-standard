<!--
  Header for the private example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>

# Private example

A Logic App Standard whose storage takes no public traffic: blob, file, queue and table private endpoints, the content share created up front, the storage connection string in a private key vault (RBAC, purge protection, public network access off) that the app reads by Key Vault reference through the vault's private endpoint, VNet integration with the content share and all outbound traffic routed through it, and an inbound private endpoint with public access off. WS1 and LRS, no App Service Environment. Not part of the CI self-test, which applies only the minimal and complete examples.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)

<!-- BEGIN_TF_DOCS -->
## Example configuration

```hcl
# Logic App Standard on private storage, in the shape of Microsoft's template for private storage,
# so no temporary public access is needed. The storage account takes no public traffic and serves
# the app through blob, file, queue and table private endpoints; the app is integrated with the
# VNet (content share and all outbound traffic through it) and takes inbound traffic only through
# its own private endpoint. The storage connection string lives in a private key vault, which the
# app reads by Key Vault reference through the vault's private endpoint, so no key sits in its app
# settings. WS1 and LRS keep it the cheapest shape that is still private; the App Service
# Environment v3 variant is in the module README. Not part of the CI self-test.
locals {
  location   = lookup(var.regions, var.loc, "uksouth")
  rg_name    = "rg-${var.short}-${var.loc}-${terraform.workspace}-003"
  vnet_name  = "vnet-${var.short}-${var.loc}-${terraform.workspace}-003"
  snet_logic = "snet-logic-${var.short}-${var.loc}-${terraform.workspace}-003"
  snet_pep   = "snet-pep-${var.short}-${var.loc}-${terraform.workspace}-003"
  logic_name = "logic-${var.short}-${var.loc}-${terraform.workspace}-003"
  kv_name    = "kv-${var.short}-${var.loc}-${terraform.workspace}-003"

  # One zone per storage service, the key vault zone, and the web apps zone for the app's inbound
  # endpoint. In an estate these live in the hub: give the private-endpoint module the hub resource
  # group (private_dns_zone_resource_group_id) rather than creating zones here.
  private_dns_zones = [
    "privatelink.azurewebsites.net",
    "privatelink.blob.core.windows.net",
    "privatelink.file.core.windows.net",
    "privatelink.queue.core.windows.net",
    "privatelink.table.core.windows.net",
    "privatelink.vaultcore.azure.net",
  ]
}

module "tags" {
  source  = "libre-devops/tags/azurerm"
  version = "~> 4.0"

  cost_centre     = "1888/67"
  owner           = "platform@example.com"
  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo
  additional_tags = { Application = "terraform-azurerm-logic-app-standard" }
}

module "rg" {
  source  = "libre-devops/rg/azurerm"
  version = "~> 5.0"

  resource_groups = [{ name = local.rg_name, location = local.location, tags = module.tags.tags }]
}

module "network" {
  source  = "libre-devops/network/azurerm"
  version = "~> 5.0"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  vnet_name     = local.vnet_name
  address_space = ["10.30.0.0/24"]

  subnets = {
    # Regional VNet integration, delegated to Microsoft.Web/serverFarms. With route-all on, the
    # app's internet traffic (managed connectors, outside APIs) leaves through this subnet, so it
    # needs an egress. Default outbound access keeps the example free of a NAT gateway bill; give
    # a real deployment a NAT gateway or a route to a firewall instead.
    (local.snet_logic) = {
      address_prefixes                = ["10.30.0.0/26"]
      delegations                     = ["Microsoft.Web/serverFarms"]
      default_outbound_access_enabled = true
    }

    # The storage and app private endpoints.
    (local.snet_pep) = {
      address_prefixes = ["10.30.0.64/27"]
    }
  }
}

module "private_dns_zone" {
  source  = "libre-devops/private-dns-zone/azurerm"
  version = "~> 5.0"

  resource_group_id = module.rg.ids[local.rg_name]
  tags              = module.tags.tags

  private_dns_zones = { for z in local.private_dns_zones : z => {} }

  default_vnet_links = {
    (local.vnet_name) = { virtual_network_id = module.network.vnet_id }
  }
}

# The vault for the storage connection string: RBAC (no access policies) and purge protection, the
# keyvault module's defaults, and no public network access at all. The logic app module writes the
# secret through Azure Resource Manager, which the vault's network rules do not cover, so whatever
# runs Terraform needs no network path to it and no Key Vault data role.
module "key_vault" {
  source  = "libre-devops/keyvault/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  key_vaults = {
    (local.kv_name) = {
      public_network_access_enabled = false
      network_acls                  = { bypass = "None" }
    }
  }
}

# The app resolves its Key Vault references through this endpoint, over its VNet integration.
module "key_vault_private_endpoint" {
  source  = "libre-devops/private-endpoint/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  private_dns_zone_ids_by_name = module.private_dns_zone.private_dns_zone_ids

  private_endpoints = {
    "vault" = {
      subnet_id           = module.network.subnet_ids[local.snet_pep]
      auto_dns_zone_group = true
      private_service_connection = {
        private_connection_resource_id = module.key_vault.ids[local.kv_name]
        subresource_names              = ["vault"]
      }
    }
  }
}

module "logic_app_standard" {
  source = "../../"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  logic_apps = {
    (local.logic_name) = {
      # No public endpoint on the storage account, the content share created up front, and the
      # content share and all outbound traffic routed through the integration subnet.
      private_storage           = true
      virtual_network_subnet_id = module.network.subnet_ids[local.snet_logic]

      # Inbound only through the app's private endpoint below.
      public_network_access = "Disabled"

      # The vault the module writes the storage connection string to (the default for created
      # storage). The app reads it with a user-assigned identity the module creates and grants Key
      # Vault Secrets User on the one secret.
      storage_key_vault_id = module.key_vault.ids[local.kv_name]
    }
  }

  # The app waits for its storage and vault endpoints and the zone links, so its first start can
  # reach storage and resolve its Key Vault references.
  app_dependency_ids = concat(
    values(module.storage_private_endpoints.ids),
    values(module.key_vault_private_endpoint.ids),
    values(module.private_dns_zone.vnet_link_ids),
  )
}

# Blob, file, queue and table endpoints on the app's storage account. The module's zone table
# picks privatelink.<service>.core.windows.net for each from the storage type and subresource.
module "storage_private_endpoints" {
  source  = "libre-devops/private-endpoint/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  private_dns_zone_ids_by_name = module.private_dns_zone.private_dns_zone_ids

  private_endpoints = {
    for k, connection in module.logic_app_standard.storage_private_endpoint_connections : k => {
      subnet_id                  = module.network.subnet_ids[local.snet_pep]
      auto_dns_zone_group        = true
      private_service_connection = connection
    }
  }
}

# The app's inbound endpoint. Its zone group also registers the scm (Kudu) name.
module "logic_app_private_endpoint" {
  source  = "libre-devops/private-endpoint/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids[local.rg_name]
  location          = local.location
  tags              = module.tags.tags

  private_dns_zone_ids_by_name = module.private_dns_zone.private_dns_zone_ids

  private_endpoints = {
    "sites" = {
      subnet_id           = module.network.subnet_ids[local.snet_pep]
      auto_dns_zone_group = true
      private_service_connection = {
        private_connection_resource_id = module.logic_app_standard.logic_app_ids[local.logic_name]
        subresource_names              = ["sites"]
      }
    }
  }
}

output "logic_app_id" {
  value = module.logic_app_standard.logic_app_ids[local.logic_name]
}

output "resource_group_name" {
  value = local.rg_name
}

output "storage_private_endpoint_ids" {
  value = module.storage_private_endpoints.ids
}
```

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0, < 2.0.0 |
| <a name="requirement_azapi"></a> [azapi](#requirement\_azapi) | >= 2.11.0, < 3.0.0 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | >= 5.0.0, < 6.0.0 |
| <a name="requirement_time"></a> [time](#requirement\_time) | >= 0.11.0, < 1.0.0 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_key_vault"></a> [key\_vault](#module\_key\_vault) | libre-devops/keyvault/azurerm | ~> 5.1 |
| <a name="module_key_vault_private_endpoint"></a> [key\_vault\_private\_endpoint](#module\_key\_vault\_private\_endpoint) | libre-devops/private-endpoint/azurerm | ~> 5.1 |
| <a name="module_logic_app_private_endpoint"></a> [logic\_app\_private\_endpoint](#module\_logic\_app\_private\_endpoint) | libre-devops/private-endpoint/azurerm | ~> 5.1 |
| <a name="module_logic_app_standard"></a> [logic\_app\_standard](#module\_logic\_app\_standard) | ../../ | n/a |
| <a name="module_network"></a> [network](#module\_network) | libre-devops/network/azurerm | ~> 5.0 |
| <a name="module_private_dns_zone"></a> [private\_dns\_zone](#module\_private\_dns\_zone) | libre-devops/private-dns-zone/azurerm | ~> 5.0 |
| <a name="module_rg"></a> [rg](#module\_rg) | libre-devops/rg/azurerm | ~> 5.0 |
| <a name="module_storage_private_endpoints"></a> [storage\_private\_endpoints](#module\_storage\_private\_endpoints) | libre-devops/private-endpoint/azurerm | ~> 5.1 |
| <a name="module_tags"></a> [tags](#module\_tags) | libre-devops/tags/azurerm | ~> 4.0 |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_deployed_branch"></a> [deployed\_branch](#input\_deployed\_branch) | Git branch the deployment came from. Auto-filled in CI from TF\_VAR\_deployed\_branch. | `string` | `""` | no |
| <a name="input_deployed_repo"></a> [deployed\_repo](#input\_deployed\_repo) | Repository URL the deployment came from. Auto-filled in CI from TF\_VAR\_deployed\_repo. | `string` | `""` | no |
| <a name="input_loc"></a> [loc](#input\_loc) | Outfix: short Azure region code used in resource names (for example uks). | `string` | `"uks"` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | Map of short region codes to Azure region slugs. | `map(string)` | <pre>{<br/>  "eus": "eastus",<br/>  "euw": "westeurope",<br/>  "uks": "uksouth",<br/>  "ukw": "ukwest"<br/>}</pre> | no |
| <a name="input_short"></a> [short](#input\_short) | Infix: short product code used in resource names. | `string` | `"ldo"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_logic_app_id"></a> [logic\_app\_id](#output\_logic\_app\_id) | n/a |
| <a name="output_resource_group_name"></a> [resource\_group\_name](#output\_resource\_group\_name) | n/a |
| <a name="output_storage_private_endpoint_ids"></a> [storage\_private\_endpoint\_ids](#output\_storage\_private\_endpoint\_ids) | n/a |
<!-- END_TF_DOCS -->
