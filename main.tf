locals {
  rg = provider::azurerm::parse_resource_id(var.resource_group_id)

  # Apps that reference no plan get their own dedicated WS1 (workflow standard) plan.
  auto_plan_apps = { for k, a in var.logic_apps : k => a if a.service_plan_key == null && a.service_plan_id == null }

  storage_create_apps = { for k, a in var.logic_apps : k => a if a.create_storage_account }

  # Apps whose module-created storage is reachable only through private endpoints.
  private_storage_apps = { for k, a in var.logic_apps : k => a if a.private_storage }

  # Apps on an Isolated v2 plan from service_plans, which the plan validations tie to an App Service
  # Environment v3. Read from the SKU, which is known at plan time; the environment id usually is not.
  # An Isolated plan is a dedicated App Service plan, where the Functions host goes idle after a few
  # minutes without HTTP traffic unless Always On is set, so Recurrence and other non-HTTP triggers
  # stop firing. Workflow Standard plans are woken by the platform and take no Always On.
  isolated_plan_apps = {
    for k, a in var.logic_apps : k => a.service_plan_key != null && can(regex("^I[1-6]m?v2$", try(var.service_plans[a.service_plan_key].sku_name, "")))
  }

  # Private storage turns on content share routing and route-all only for an app with regional VNet
  # integration, the only thing those two settings route through. An app on an App Service
  # Environment v3 has none: the ASE already puts all its traffic, the content share included, in
  # the VNet.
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
  # the platform creates it. Private storage creates the share itself, under that same name unless
  # storage_account_share_name says otherwise, because the platform does not create a share on an
  # account it cannot reach.
  share_names = {
    for k, a in var.logic_apps : k => (
      a.storage_account_share_name != null ? a.storage_account_share_name :
      a.private_storage ? "${lower(k)}-content" : null
    )
  }

  # Logic App Standard needs a storage account name and access key (the created account's, or the
  # caller's brought pair), or a Key Vault secret holding the whole connection string.
  host_storage = {
    for k, a in var.logic_apps : k => (
      a.storage_key_vault_secret_id != null ? { name = null, key = null } :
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
  # system identity is what the workflows module's ManagedServiceIdentity connections, Key Vault
  # references and Entra ID ingestion use by default.
  identity_blocks = {
    for k, a in var.logic_apps : k => (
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
  # cannot be resolved while the platform validates the content share, so that validation is
  # skipped and the share must exist beforehand (a variable validation asks for its name).
  #
  # FUNCTIONS_WORKER_RUNTIME is required, and Learn gives dotnet as the value for every new and
  # existing Standard app (it used to be node). The provider does not set it. Without it the host
  # on an App Service Environment v3 fails to load the workflow extension (proven live on
  # 18 Dec 2026: "Could not load type 'System.Runtime.InteropServices.OSPlatform'"), and nothing
  # runs. set_functions_worker_runtime = false leaves it out.
  module_app_settings = {
    for k, a in var.logic_apps : k => merge(
      a.set_functions_worker_runtime ? { FUNCTIONS_WORKER_RUNTIME = "dotnet" } : {},
      a.app_insights_connection_string != null ? { APPLICATIONINSIGHTS_CONNECTION_STRING = a.app_insights_connection_string } : {},
      local.app_insights_connection_strings[k] != null && local.has_system_identity[k] && (a.grant_app_insights_metrics_publisher || a.app_insights_metrics_publisher_granted) ? {
        APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD"
      } : {},
      a.storage_key_vault_secret_id != null ? { WEBSITE_SKIP_CONTENTSHARE_VALIDATION = "1" } : {},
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

# Keys-on storage: Logic App Standard requires the account key, so shared keys stay enabled.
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

# The content share for private storage. The platform creates it when it can reach the account;
# behind private endpoints it cannot, so it has to exist before the app does. Created through the
# management plane (storage_account_id), so whatever runs Terraform needs no network path to the
# account.
resource "azurerm_storage_share" "this" {
  for_each = local.private_storage_apps

  name               = local.share_names[each.key]
  storage_account_id = azurerm_storage_account.this[each.key].id
  quota              = each.value.storage_share_quota_gb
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

  storage_account_name        = local.host_storage[each.key].name
  storage_account_access_key  = local.host_storage[each.key].key
  storage_key_vault_secret_id = each.value.storage_key_vault_secret_id
  storage_account_share_name  = local.share_names[each.key]

  version                                  = each.value.version
  use_extension_bundle                     = each.value.use_extension_bundle
  bundle_version                           = each.value.bundle_version
  https_only                               = each.value.https_only
  client_certificate_mode                  = each.value.client_certificate_mode
  public_network_access                    = each.value.public_network_access
  ftp_publish_basic_authentication_enabled = each.value.ftp_publish_basic_authentication_enabled
  scm_publish_basic_authentication_enabled = each.value.scm_publish_basic_authentication_enabled
  key_vault_reference_identity_id          = each.value.key_vault_reference_identity_id
  virtual_network_subnet_id                = each.value.virtual_network_subnet_id
  vnet_content_share_enabled               = each.value.vnet_content_share_enabled != null ? each.value.vnet_content_share_enabled : (local.private_storage_routing[each.key] ? true : null)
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
    always_on                         = each.value.site_config.always_on != null ? each.value.site_config.always_on : (local.isolated_plan_apps[each.key] ? true : null)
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

  # The private storage share must exist before the app looks for it, and app_dependency_ids lets
  # the caller hold the app back until its storage private endpoints and DNS are in place, so the
  # first start can reach its storage.
  depends_on = [azurerm_storage_share.this, var.app_dependency_ids]
}
