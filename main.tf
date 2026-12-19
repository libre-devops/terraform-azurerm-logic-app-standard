locals {
  rg = provider::azurerm::parse_resource_id(var.resource_group_id)

  # Apps that reference no plan get their own dedicated WS1 (workflow standard) plan.
  auto_plan_apps = { for k, a in var.logic_apps : k => a if a.service_plan_key == null && a.service_plan_id == null }

  storage_create_apps = { for k, a in var.logic_apps : k => a if a.create_storage_account }

  # Apps whose module-created storage is reachable only through private endpoints.
  private_storage_apps = { for k, a in var.logic_apps : k => a if a.private_storage }

  # Apps whose created storage account's connection string goes into Key Vault, the default: the
  # app reads AzureWebJobsStorage and WEBSITE_CONTENTAZUREFILECONNECTIONSTRING by Key Vault
  # reference, so no key sits in its app settings. storage_connection_string_in_key_vault = false
  # puts the connection string in app settings, as 5.1.x did.
  key_vault_storage_apps = { for k, a in local.storage_create_apps : k => a if a.storage_connection_string_in_key_vault }

  # Of those, the apps that read the secret with an identity the module creates. An app that brings
  # key_vault_reference_identity_id uses that identity and grants it access itself.
  key_vault_reference_identity_apps = { for k, a in local.key_vault_storage_apps : k => a if a.key_vault_reference_identity_id == null }

  # The secret's ARM id, under the vault: also the scope of the Key Vault Secrets User grant. Secret
  # names take letters, digits and hyphens only.
  storage_secret_resource_ids = {
    for k, a in local.key_vault_storage_apps : k => "${a.storage_key_vault_id}/secrets/${replace(k, "/[^0-9A-Za-z-]/", "-")}-storage-connection-string"
  }

  # Apps that get their content share from the module: the platform creates the share only on an
  # account it can reach (private storage), and does not create it at all when the connection
  # string is a Key Vault reference, as the share validation is skipped (Key Vault storage).
  share_apps = { for k, a in local.storage_create_apps : k => a if a.private_storage || a.storage_connection_string_in_key_vault }

  # Apps on an App Service Environment v3: their plan comes from service_plans with an Isolated v2
  # SKU, which the plan validations allow only with app_service_environment_id, and the reverse.
  # Read from the SKU, which is known at plan time; the environment id usually is not. A plan
  # brought by service_plan_id cannot be inspected, so its apps are never counted here. The private
  # storage network path validation in variables.tf tests the environment id itself, as a variable
  # validation cannot read a local built from that variable. Three defaults follow:
  # - Always On. An Isolated plan is a dedicated App Service plan, where the Functions host goes
  #   idle after a few minutes without HTTP traffic unless Always On is set, so Recurrence and other
  #   non-HTTP triggers stop firing. Workflow Standard plans are woken by the platform and take no
  #   Always On.
  # - vnet_content_share_enabled = true and the app setting WEBSITE_VNET_ROUTE_ALL = 1. Azure
  #   reports both for an app on an ASE whether or not they are sent. Left out, every plan after the
  #   create shows an in-place update removing them, which restarts the app and changes nothing.
  on_ase = {
    for k, a in var.logic_apps : k => a.service_plan_key != null && can(regex("^I[1-6]m?v2$", try(var.service_plans[a.service_plan_key].sku_name, "")))
  }

  # Private storage turns on content share routing and route-all only for an app with regional VNet
  # integration, the only thing those two settings route through. An app on an App Service
  # Environment v3 has none: the ASE already puts all its traffic, the content share included, in
  # the VNet, and on_ase sets content share routing there to what Azure reports.
  private_storage_routing = { for k, a in var.logic_apps : k => a.private_storage && a.virtual_network_subnet_id != null }

  # st<flattened app key>. A name that fits the 24-character limit is used as it is. A longer one
  # is trimmed in the middle, keeping the trailing instance number (up to 8 digits), so -001 and
  # -002 apps do not derive the same name. storage_account_name pins any name you like.
  storage_name_bases = { for k, a in local.storage_create_apps : k => "st${replace(replace(lower(k), "-", ""), "_", "")}" }

  storage_account_names = {
    for k, a in local.storage_create_apps : k => coalesce(
      a.storage_account_name,
      length(local.storage_name_bases[k]) <= 24 ? local.storage_name_bases[k] : join("", [
        substr(local.storage_name_bases[k], 0, 24 - length(regex("[0-9]{0,8}$", local.storage_name_bases[k]))),
        regex("[0-9]{0,8}$", local.storage_name_bases[k]),
      ]),
    )
  }

  # The content share (WEBSITE_CONTENTSHARE). Unset, the provider names it <app name>-content and
  # the platform creates it. For the apps in share_apps the module creates the share itself, under
  # that same name unless storage_account_share_name says otherwise.
  share_names = {
    for k, a in var.logic_apps : k => (
      a.storage_account_share_name != null ? a.storage_account_share_name :
      contains(keys(local.share_apps), k) ? "${lower(k)}-content" : null
    )
  }

  # Logic App Standard needs a storage account name and access key (the created account's, or the
  # caller's brought pair), or a Key Vault secret holding the whole connection string (the
  # module's own secret for a created account, by default, or the caller's).
  host_storage = {
    for k, a in var.logic_apps : k => (
      a.storage_key_vault_secret_id != null || contains(keys(local.key_vault_storage_apps), k) ? { name = null, key = null } :
      a.create_storage_account ? {
        name = azurerm_storage_account.this[k].name
        key  = azurerm_storage_account.this[k].primary_access_key
        } : {
        name = a.storage_account_name
        key  = a.storage_account_access_key
      }
    )
  }

  # System-assigned unless the caller says otherwise: identity = { type = "None" } opts out. The
  # system identity is what the workflows module's ManagedServiceIdentity connections and Entra ID
  # ingestion use by default. An app whose storage secret the module reads with an identity of its
  # own also gets that user-assigned identity added: the app resolves the reference the moment it
  # is created, before a system-assigned identity exists to be granted anything.
  identity_blocks = {
    for k, a in var.logic_apps : k => (
      contains(keys(local.key_vault_reference_identity_apps), k) ? {
        type         = a.identity == null || strcontains(try(a.identity.type, ""), "SystemAssigned") ? "SystemAssigned, UserAssigned" : "UserAssigned"
        identity_ids = concat(coalesce(try(a.identity.identity_ids, null), []), [azurerm_user_assigned_identity.key_vault_reference[k].id])
      } :
      a.identity == null ? { type = "SystemAssigned", identity_ids = tolist(null) } :
      a.identity.type == "None" ? null : a.identity
    )
  }

  has_system_identity = { for k, a in var.logic_apps : k => try(strcontains(local.identity_blocks[k].type, "SystemAssigned"), false) }

  # The created storage account's own identity, on the same convention as the app's: unset means
  # SystemAssigned, storage_account_identity = { type = "None" } means none. A network security
  # perimeter needs a managed identity on the resources in it (see the storage account below).
  storage_identity_blocks = {
    for k, a in local.storage_create_apps : k => (
      a.storage_account_identity == null ? { type = "SystemAssigned", identity_ids = tolist(null) } :
      a.storage_account_identity.type == "None" ? null : a.storage_account_identity
    )
  }

  # The connection string the app ends up with: a caller's app setting of that name (in any case)
  # wins, then app_insights_connection_string.
  app_insights_connection_strings = {
    for k, a in var.logic_apps : k => try(coalesce(concat(
      [for s, v in a.app_settings : v if lower(s) == "applicationinsights_connection_string"],
      [a.app_insights_connection_string],
    )...), null)
  }

  # Settings the module writes. Entra ID ingestion needs Monitoring Metrics Publisher on the App
  # Insights resource, or every upload is refused with 403, so the auth string is only set when the
  # module makes that grant or the caller says they made it. A Key Vault storage connection string
  # cannot be resolved while the platform validates the content share (Learn, "Considerations for
  # Azure Files mounting"), so that validation is skipped and the share must exist beforehand: the
  # module creates it for its own Key Vault secret, and a variable validation asks for its name
  # when the caller brings the secret.
  #
  # FUNCTIONS_WORKER_RUNTIME is required, and Learn gives dotnet as the value for every new and
  # existing Standard app (it used to be node). The provider does not set it. Without it the host
  # on an App Service Environment v3 fails to load the workflow extension (proven live on
  # 18 Dec 2026: "Could not load type 'System.Runtime.InteropServices.OSPlatform'"), and nothing
  # runs. set_functions_worker_runtime = false leaves it out.
  #
  # WEBSITE_VNET_ROUTE_ALL = 1 for an app on an App Service Environment v3, as Azure reports it
  # there (see on_ase).
  module_app_settings = {
    for k, a in var.logic_apps : k => merge(
      a.set_functions_worker_runtime ? { FUNCTIONS_WORKER_RUNTIME = "dotnet" } : {},
      a.app_insights_connection_string != null ? { APPLICATIONINSIGHTS_CONNECTION_STRING = a.app_insights_connection_string } : {},
      local.app_insights_connection_strings[k] != null && local.has_system_identity[k] && (a.grant_app_insights_metrics_publisher || a.app_insights_metrics_publisher_granted) ? {
        APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD"
      } : {},
      a.storage_key_vault_secret_id != null || contains(keys(local.key_vault_storage_apps), k) ? { WEBSITE_SKIP_CONTENTSHARE_VALIDATION = "1" } : {},
      local.on_ase[k] ? { WEBSITE_VNET_ROUTE_ALL = "1" } : {},
    )
  }

  # A caller's setting replaces the module's of the same name in any case, as Azure matches names
  # without regard to case: with both, which one Azure got would be down to map order.
  effective_app_settings = {
    for k, a in var.logic_apps : k => merge(
      { for s, v in local.module_app_settings[k] : s => v if !contains([for c in keys(a.app_settings) : lower(c)], lower(s)) },
      a.app_settings,
    )
  }
}

resource "azurerm_service_plan" "this" {
  for_each = var.service_plans

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name                         = each.key
  os_type                      = each.value.os_type
  sku_name                     = each.value.sku_name
  app_service_environment_id   = each.value.app_service_environment_id
  maximum_elastic_worker_count = each.value.maximum_elastic_worker_count
  zone_balancing_enabled       = each.value.zone_balancing_enabled
}

# Dedicated WS1 plans for apps that reference no plan.
resource "azurerm_service_plan" "auto" {
  for_each = local.auto_plan_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name     = "asp-${each.key}"
  os_type  = "Windows"
  sku_name = "WS1"
}

# The runtime storage account. Shared keys stay ON, and this is why. Learn allows a Standard app on
# an App Service Environment v3 to reach its host storage with a managed identity (the
# AzureWebJobsStorage__* settings) and then to disable key access ("Set up managed identity access
# to your storage account"; not on Workflow Standard plans), and on a dedicated plan the Azure Files
# content share is not needed at all. But azurerm_logic_app_standard (azurerm 5.16.0) cannot
# express it: it takes exactly one of storage_account_name with storage_account_access_key, or
# storage_key_vault_secret_id, and always writes AzureWebJobsStorage,
# WEBSITE_CONTENTAZUREFILECONNECTIONSTRING and WEBSITE_CONTENTSHARE itself, from that key or as a
# Key Vault reference to a connection string. The Functions host reads a connection string in
# AzureWebJobsStorage ahead of any AzureWebJobsStorage__* identity settings, so adding those would
# change nothing, and with keys off the key-based settings the provider writes would stop the app.
# Keyless runtime storage needs the site built with azapi instead (see the README).
#
# What the module does instead: by default the connection string goes into the caller's Key Vault
# (azapi_resource_action.storage_connection_string below) and the app reads it by reference, so no
# key sits in its app settings; and every hardening setting that does not need keys off is on:
# Microsoft Entra ID as the portal's default, no local (SFTP) users, copies only within the tenant,
# no cross-tenant replication, TLS 1.2, HTTPS only, no anonymous access, infrastructure encryption.
resource "azurerm_storage_account" "this" {
  for_each = local.storage_create_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name                              = local.storage_account_names[each.key]
  account_tier                      = "Standard"
  account_replication_type          = each.value.storage_account_replication_type
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  allow_nested_items_to_be_public   = false
  infrastructure_encryption_enabled = each.value.storage_infrastructure_encryption_enabled
  shared_access_key_enabled         = true
  default_to_oauth_authentication   = true
  local_user_enabled                = false
  allowed_copy_scope                = "AAD"
  cross_tenant_replication_enabled  = false

  # Private storage: public network access off, the steady state Microsoft's private storage
  # troubleshooting guide expects, and deny by default with the AzureServices bypass, as Microsoft's
  # template for a Standard app on private storage sets. The app reaches blob, queue, table and file
  # through private endpoints the caller creates (storage_private_endpoint_connections). Unset
  # otherwise, so an account created by 5.0.x keeps whatever it has.
  public_network_access = each.value.private_storage ? "Disabled" : null

  dynamic "network_rules" {
    for_each = each.value.private_storage ? ["private"] : []

    content {
      default_action = "Deny"
      bypass         = ["AzureServices"]
    }
  }

  # An identity on the account itself (not the app's), system-assigned by default, so the account
  # can sit in a network security perimeter: Learn's "Transition to a network security perimeter"
  # says "Managed identity needs to be assigned on resources for perimeter access", and the portal
  # warns that only managed identity authenticated requests are allowed between resources in a
  # perimeter. The workflows module's private-ase example puts the runtime accounts in one.
  # storage_account_identity = { type = "None" } leaves it out.
  dynamic "identity" {
    for_each = local.storage_identity_blocks[each.key] != null ? [local.storage_identity_blocks[each.key]] : []

    content {
      type         = identity.value.type
      identity_ids = identity.value.identity_ids
    }
  }

  lifecycle {
    # Storage account names are global, so two apps in one call must not land on the same one.
    precondition {
      condition     = length([for k, n in local.storage_account_names : k if n == local.storage_account_names[each.key]]) == 1
      error_message = "The storage account name ${local.storage_account_names[each.key]} would be used by more than one app (${join(", ", [for k, n in local.storage_account_names : k if n == local.storage_account_names[each.key]])}): set storage_account_name on all but one of them."
    }
  }
}

# The content share for private storage and for Key Vault storage. The platform creates it when it
# can reach the account and validates the connection string; behind private endpoints it cannot,
# and with a Key Vault reference the validation (and with it the creation) is skipped, so the share
# has to exist before the app does. Created through the management plane (storage_account_id), so
# whatever runs Terraform needs no network path to the account.
resource "azurerm_storage_share" "this" {
  for_each = local.share_apps

  name               = local.share_names[each.key]
  storage_account_id = azurerm_storage_account.this[each.key].id
  quota              = each.value.storage_share_quota_gb
}

# The created account's connection string, written to the caller's vault through Azure Resource
# Manager (PUT Microsoft.KeyVault/vaults/secrets), not the vault's data plane. Learn's Key Vault
# network security page: "Control plane operations are not subject to the restrictions specified
# in firewall rules. This includes deployment of secrets or keys through ARM templates". So the
# vault can have public network access off, or sit in a network security perimeter, and whatever
# runs Terraform needs no network path to it and no data role (Key Vault Secrets Officer): the
# Microsoft.KeyVault/vaults/secrets/write action, which Contributor and Key Vault Contributor hold,
# is enough. A key rotation changes the connection string, which writes a new version on the next
# apply; the app reads the versionless reference, so it picks the new version up (App Service
# refetches references within 24 hours, and at once on any configuration change).
#
# An action, not an azapi_resource: the ARM secrets API has no DELETE, so a resource could never be
# destroyed. Destroying the app therefore leaves the secret in the vault, holding the key of an
# account that is gone; delete it by hand, or with the vault.
resource "azapi_resource_action" "storage_connection_string" {
  for_each = local.key_vault_storage_apps

  type        = "Microsoft.KeyVault/vaults/secrets@${var.key_vault_api_version}"
  resource_id = local.storage_secret_resource_ids[each.key]
  method      = "PUT"

  body = {
    properties = {
      contentType = "Azure Storage connection string"
    }
  }

  # The value goes in the write-only sensitive_body, so this resource keeps no copy of the
  # connection string in state. It is sent again whenever the connection string changes (a key
  # rotation), tracked by its hash.
  sensitive_body = {
    properties = {
      value = azurerm_storage_account.this[each.key].primary_connection_string
    }
  }
  sensitive_body_version = {
    "properties.value" = sha256(azurerm_storage_account.this[each.key].primary_connection_string)
  }

  response_export_values = ["properties.secretUri"]
}

# The identity the app reads its storage secret with. Learn ("Access vaults with a user-assigned
# identity"): "Some apps need to refer to secrets at creation time, when a system-assigned identity
# isn't available yet. In these cases, create a user-assigned identity, and give it access to the
# vault in advance." azurerm writes the reference into the app's settings on create, so this is
# such an app.
resource "azurerm_user_assigned_identity" "key_vault_reference" {
  for_each = local.key_vault_reference_identity_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name = "id-${each.key}-kv-reference"
}

# Key Vault Secrets User on the one secret (RBAC, never an access policy), the role Learn names for
# Key Vault references.
resource "azurerm_role_assignment" "key_vault_reference" {
  for_each = local.key_vault_reference_identity_apps

  scope                = local.storage_secret_resource_ids[each.key]
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.key_vault_reference[each.key].principal_id
  principal_type       = "ServicePrincipal"

  # The scope is the secret, so it has to exist first.
  depends_on = [azapi_resource_action.storage_connection_string]
}

# A role assignment takes minutes to reach Key Vault, and the app resolves its storage reference as
# soon as it is created. A replaced assignment waits again.
resource "time_sleep" "key_vault_reference" {
  for_each = local.key_vault_reference_identity_apps

  create_duration = "180s"

  triggers = {
    role_assignment_id = azurerm_role_assignment.key_vault_reference[each.key].id
  }
}

# Entra ID ingestion for Application Insights, granted to the app's system-assigned identity. The
# identity only exists once the app does, so telemetry can be refused for the few minutes the role
# takes to land after the first apply.
resource "azurerm_role_assignment" "app_insights" {
  # Gated on the plan-known flag, never on the id itself: the id is usually a same-plan module
  # output, and unknown values in for_each keys fail the plan.
  for_each = { for k, a in var.logic_apps : k => a if a.grant_app_insights_metrics_publisher }

  scope                = each.value.app_insights_id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_logic_app_standard.this[each.key].identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_logic_app_standard" "this" {
  for_each = var.logic_apps

  resource_group_name = local.rg.resource_group_name
  location            = var.location
  tags                = merge(var.tags, coalesce(each.value.tags, {}))

  name = each.key
  app_service_plan_id = coalesce(
    each.value.service_plan_id,
    each.value.service_plan_key != null ? azurerm_service_plan.this[coalesce(each.value.service_plan_key, "-")].id : null,
    try(azurerm_service_plan.auto[each.key].id, null),
  )

  storage_account_name       = local.host_storage[each.key].name
  storage_account_access_key = local.host_storage[each.key].key
  storage_key_vault_secret_id = (
    contains(keys(local.key_vault_storage_apps), each.key) ? azapi_resource_action.storage_connection_string[each.key].output.properties.secretUri : each.value.storage_key_vault_secret_id
  )
  storage_account_share_name = local.share_names[each.key]

  version                                  = each.value.version
  use_extension_bundle                     = each.value.use_extension_bundle
  bundle_version                           = each.value.bundle_version
  https_only                               = each.value.https_only
  client_certificate_mode                  = each.value.client_certificate_mode
  public_network_access                    = each.value.public_network_access
  ftp_publish_basic_authentication_enabled = each.value.ftp_publish_basic_authentication_enabled
  scm_publish_basic_authentication_enabled = each.value.scm_publish_basic_authentication_enabled
  key_vault_reference_identity_id          = each.value.key_vault_reference_identity_id != null ? each.value.key_vault_reference_identity_id : try(azurerm_user_assigned_identity.key_vault_reference[each.key].id, null)
  virtual_network_subnet_id                = each.value.virtual_network_subnet_id
  vnet_content_share_enabled               = each.value.vnet_content_share_enabled != null ? each.value.vnet_content_share_enabled : (local.private_storage_routing[each.key] || local.on_ase[each.key] ? true : null)
  enabled                                  = each.value.enabled

  app_settings = local.effective_app_settings[each.key]

  dynamic "identity" {
    for_each = local.identity_blocks[each.key] != null ? [local.identity_blocks[each.key]] : []

    content {
      type         = identity.value.type
      identity_ids = identity.value.identity_ids
    }
  }

  dynamic "connection_string" {
    for_each = each.value.connection_strings

    content {
      name  = connection_string.value.name
      type  = connection_string.value.type
      value = connection_string.value.value
    }
  }

  site_config {
    always_on                         = each.value.site_config.always_on != null ? each.value.site_config.always_on : (local.on_ase[each.key] ? true : null)
    app_scale_limit                   = each.value.site_config.app_scale_limit
    dotnet_framework_version          = each.value.site_config.dotnet_framework_version
    elastic_instance_minimum          = each.value.site_config.elastic_instance_minimum
    ftps_state                        = each.value.site_config.ftps_state
    health_check_path                 = each.value.site_config.health_check_path
    http2_enabled                     = each.value.site_config.http2_enabled
    ip_restriction_default_action     = each.value.site_config.ip_restriction_default_action
    linux_fx_version                  = each.value.site_config.linux_fx_version
    min_tls_version                   = each.value.site_config.min_tls_version
    pre_warmed_instance_count         = each.value.site_config.pre_warmed_instance_count
    runtime_scale_monitoring_enabled  = each.value.site_config.runtime_scale_monitoring_enabled
    scm_ip_restriction_default_action = each.value.site_config.scm_ip_restriction_default_action
    scm_min_tls_version               = each.value.site_config.scm_min_tls_version
    scm_type                          = each.value.site_config.scm_type
    scm_use_main_ip_restriction       = each.value.site_config.scm_use_main_ip_restriction
    use_32_bit_worker_process         = each.value.site_config.use_32_bit_worker_process
    vnet_route_all_enabled            = each.value.site_config.vnet_route_all_enabled != null ? each.value.site_config.vnet_route_all_enabled : (local.private_storage_routing[each.key] ? true : null)
    websockets_enabled                = each.value.site_config.websockets_enabled

    dynamic "cors" {
      for_each = each.value.site_config.cors != null ? [each.value.site_config.cors] : []

      content {
        allowed_origins     = cors.value.allowed_origins
        support_credentials = cors.value.support_credentials
      }
    }

    dynamic "ip_restriction" {
      for_each = each.value.site_config.ip_restrictions

      content {
        action                    = ip_restriction.value.action
        description               = ip_restriction.value.description
        ip_address                = ip_restriction.value.ip_address
        name                      = ip_restriction.value.name
        priority                  = ip_restriction.value.priority
        service_tag               = ip_restriction.value.service_tag
        virtual_network_subnet_id = ip_restriction.value.virtual_network_subnet_id
        headers                   = ip_restriction.value.headers
      }
    }

    dynamic "scm_ip_restriction" {
      for_each = each.value.site_config.scm_ip_restrictions

      content {
        action                    = scm_ip_restriction.value.action
        description               = scm_ip_restriction.value.description
        ip_address                = scm_ip_restriction.value.ip_address
        name                      = scm_ip_restriction.value.name
        priority                  = scm_ip_restriction.value.priority
        service_tag               = scm_ip_restriction.value.service_tag
        virtual_network_subnet_id = scm_ip_restriction.value.virtual_network_subnet_id
        headers                   = scm_ip_restriction.value.headers
      }
    }
  }

  # The module-created share must exist before the app looks for it, the storage secret's reader
  # needs its role in place, and app_dependency_ids lets the caller hold the app back until its
  # storage and vault private endpoints and DNS are in place, so the first start can reach them.
  depends_on = [azurerm_storage_share.this, time_sleep.key_vault_reference, var.app_dependency_ids]
}
