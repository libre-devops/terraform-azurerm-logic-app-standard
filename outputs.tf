output "default_hostnames" {
  description = "Map of app name to default hostname."
  value       = { for k, a in azurerm_logic_app_standard.this : k => a.default_hostname }
}

output "identity_principal_ids" {
  description = "Map of app name to { system_assigned } principal id (null where absent)."
  value = {
    for k, a in azurerm_logic_app_standard.this : k => {
      system_assigned = try(a.identity[0].principal_id, null)
    }
  }
}

output "key_vault_reference_identities" {
  description = "Map of app name to { id, principal_id, client_id } of the user-assigned identity the module created for the app to read its storage secret with (only apps whose storage connection string the module writes to Key Vault and that bring no key_vault_reference_identity_id)."
  value = {
    for k, i in azurerm_user_assigned_identity.key_vault_reference : k => {
      id           = i.id
      principal_id = i.principal_id
      client_id    = i.client_id
    }
  }
}

output "kind" {
  description = "Map of app name to the app kind."
  value       = { for k, a in azurerm_logic_app_standard.this : k => a.kind }
}

output "logic_app_ids" {
  description = "Map of app name to id."
  value       = { for k, a in azurerm_logic_app_standard.this : k => a.id }
}

output "logic_app_ids_zipmap" {
  description = "Map of app name to { name, id } for easy composition."
  value       = { for k, a in azurerm_logic_app_standard.this : k => { name = a.name, id = a.id } }
}

output "logic_apps" {
  description = "Map of app name to a curated logic app object (name, id, kind, hostname, outbound IPs, custom domain verification id, and the SCM site_credential). Sensitive because it carries site_credential. The full resource object is deliberately not exported: under azurerm 4 it surfaced the deprecated site_config.public_network_access_enabled attribute. The ids, hostnames, and identity maps alongside stay plain for composition."
  value = {
    for k, a in azurerm_logic_app_standard.this : k => {
      name                           = a.name
      id                             = a.id
      kind                           = a.kind
      default_hostname               = a.default_hostname
      custom_domain_verification_id  = a.custom_domain_verification_id
      outbound_ip_addresses          = a.outbound_ip_addresses
      possible_outbound_ip_addresses = a.possible_outbound_ip_addresses
      site_credential                = a.site_credential
    }
  }
  sensitive = true
}

output "service_plan_ids" {
  description = "Map of plan name (or app name for auto-created plans) to plan id."
  value = merge(
    { for k, p in azurerm_service_plan.this : k => p.id },
    { for k, p in azurerm_service_plan.auto : "asp-${k}" => p.id },
  )
}

output "storage_account_ids" {
  description = "Map of app name to the module-created storage account id (only apps with create_storage_account)."
  value       = { for k, s in azurerm_storage_account.this : k => s.id }
}

output "storage_account_names" {
  description = "Map of app name to the module-created storage account name (only apps with create_storage_account)."
  value       = { for k, s in azurerm_storage_account.this : k => s.name }
}

output "storage_key_vault_secret_ids" {
  description = "Map of app name to the versionless URI of the Key Vault secret holding its created storage account's connection string, which the app reads by reference (only apps with storage_connection_string_in_key_vault)."
  value       = { for k, s in azapi_resource_action.storage_connection_string : k => s.output.properties.secretUri }
}

output "storage_private_endpoint_connections" {
  description = "For private_storage apps, map of \"<app name>-<subresource>\" to the private_service_connection the private-endpoint module needs for each of the four storage services a Logic App Standard uses (blob, file, queue, table). Feed it into that module's private_endpoints with your subnet and auto_dns_zone_group = true; its zone table resolves the privatelink.<service>.core.windows.net zones by type and subresource. The keys are known at plan time."
  value = merge([
    for k, a in local.private_storage_apps : {
      for sub in ["blob", "file", "queue", "table"] : "${k}-${sub}" => {
        private_connection_resource_id = azurerm_storage_account.this[k].id
        subresource_names              = [sub]
      }
    }
  ]...)
}

output "storage_share_names" {
  description = "Map of app name to the content share the module created for it (private_storage apps, and apps whose storage connection string is in Key Vault)."
  value       = { for k, s in azurerm_storage_share.this : k => s.name }
}
